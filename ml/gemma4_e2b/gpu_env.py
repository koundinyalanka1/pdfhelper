#!/usr/bin/env python3
"""Shared multi-GPU memory governance, A: drive workspace layout, and BF16 model
loading utilities for the winning Gemma 4 E2B DocHelper AI pipeline.

Hardware assumptions (40 GB total VRAM across 3 unequal GPUs, no NVLink):
  - RTX 5060 Ti (16 GB, Blackwell, headless compute) -> "14.5GiB"
  - RTX 3080 / 3080 Ti (12 GB, Ampere, drives display) -> "9.5GiB" (~2.5 GiB display headroom)
  - RTX 3060 (12 GB, Ampere, headless compute) -> "10.5GiB"
Total capped VRAM budget: 34.5 GiB strictly on GPU (zero CPU RAM spill).

IMPORTANT:
  Call `configure_cuda_environment()` BEFORE importing `torch`, `transformers`,
  `accelerate`, or `bitsandbytes`.
"""

from __future__ import annotations

import inspect
import os
import platform
from dataclasses import dataclass
from pathlib import Path
from typing import Any

# Canonical E2B-only Hugging Face repositories (Apache 2.0, ungated).
BASE_MODEL_ID = "google/gemma-4-E2B-it-qat-q4_0-unquantized"
LITERT_TEMPLATE_REPO = "litert-community/gemma-4-E2B-it-litert-lm"

# Strict VRAM caps keyed by normalized GPU name substring.
# NOTE: "3080" matches both "RTX 3080" and "RTX 3080 Ti" (12 GB display cards).
GPU_VRAM_CAPS: tuple[tuple[str, str], ...] = (
    ("5060 ti", "14.5GiB"),
    ("3080", "9.5GiB"),
    ("3060", "10.5GiB"),
)


@dataclass(frozen=True)
class WorkspacePaths:
    """Standardized directory layout rooted on A:\\gemma4_e2b (or override)."""

    root: Path
    hf_cache: Path
    models_dir: Path
    base_model_dir: Path
    data_dir: Path
    train_jsonl: Path
    val_jsonl: Path
    checkpoints_dir: Path
    stage1_lora_dir: Path
    stage1_merged_dir: Path
    exports_dir: Path
    litertlm_out_dir: Path

    def ensure_dirs(self) -> None:
        for path in (
            self.root,
            self.hf_cache,
            self.models_dir,
            self.data_dir,
            self.checkpoints_dir,
            self.exports_dir,
        ):
            path.mkdir(parents=True, exist_ok=True)


def default_work_dir() -> Path:
    """Default to A:\\gemma4_e2b on Windows (or /mnt/a/gemma4_e2b on WSL2)."""
    env_override = os.environ.get("GEMMA4_E2B_DIR")
    if env_override:
        return Path(env_override)
    if platform.system() == "Windows":
        if Path("A:/").exists():
            return Path("A:/gemma4_e2b")
        return Path.home() / "gemma4_e2b"
    if Path("/mnt/a").exists():
        return Path("/mnt/a/gemma4_e2b")
    return Path.home() / "gemma4_e2b"


def resolve_workspace(work_dir: Path | str | None = None) -> WorkspacePaths:
    root = Path(work_dir).resolve() if work_dir is not None else default_work_dir().resolve()
    hf_cache = root / "hf_cache"
    models_dir = root / "models"
    data_dir = root / "data"
    checkpoints_dir = root / "checkpoints"
    exports_dir = root / "exports"
    return WorkspacePaths(
        root=root,
        hf_cache=hf_cache,
        models_dir=models_dir,
        base_model_dir=models_dir / "gemma-4-E2B-it-qat-q4_0-unquantized",
        data_dir=data_dir,
        train_jsonl=data_dir / "train.jsonl",
        val_jsonl=data_dir / "val.jsonl",
        checkpoints_dir=checkpoints_dir,
        stage1_lora_dir=checkpoints_dir / "stage1_bf16_lora",
        stage1_merged_dir=checkpoints_dir / "stage1_merged_bf16",
        exports_dir=exports_dir,
        litertlm_out_dir=exports_dir / "gemma-4-E2B-dochelper-litertlm",
    )


def configure_cuda_environment(work_dir: Path | str | None = None) -> WorkspacePaths:
    """Set mandatory CUDA, allocator, and HF cache env vars BEFORE importing torch."""
    paths = resolve_workspace(work_dir)
    paths.ensure_dirs()

    os.environ["CUDA_DEVICE_ORDER"] = "PCI_BUS_ID"
    os.environ["PYTORCH_CUDA_ALLOC_CONF"] = "expandable_segments:True"
    os.environ["HF_HOME"] = str(paths.hf_cache)
    os.environ["HF_HUB_CACHE"] = str(paths.hf_cache / "hub")
    os.environ.setdefault("TOKENIZERS_PARALLELISM", "false")
    os.environ.setdefault("NCCL_P2P_DISABLE", "1")
    os.environ.setdefault("NCCL_IB_DISABLE", "1")
    return paths


def resolve_cap_for_gpu_name(device_name: str, total_vram_gib: float | None = None) -> str:
    """Return the strict GiB cap string for a detected GPU name."""
    normalized = " ".join(device_name.lower().split())
    for needle, cap in GPU_VRAM_CAPS:
        if needle in normalized:
            return cap
    if total_vram_gib is not None and total_vram_gib > 2.0:
        fallback = max(1.0, round(total_vram_gib * 0.85, 1))
        return f"{fallback:.1f}GiB"
    raise ValueError(
        f"Unrecognized GPU '{device_name}' without total_vram_gib fallback; "
        "refusing to run without an explicit VRAM cap."
    )


def build_max_memory_map(
    device_names: list[tuple[int, str, float]] | None = None,
) -> dict[int, str]:
    """Dynamically build `max_memory` by querying `torch.cuda.get_device_name(i)`."""
    if device_names is None:
        import torch

        if not torch.cuda.is_available():
            raise RuntimeError(
                "CUDA is not available. This pipeline requires NVIDIA GPUs with BF16 support."
            )
        count = torch.cuda.device_count()
        if count == 0:
            raise RuntimeError("No CUDA devices detected.")
        device_names = [
            (
                i,
                torch.cuda.get_device_name(i),
                torch.cuda.get_device_properties(i).total_memory / (1024**3),
            )
            for i in range(count)
        ]

    max_memory: dict[int, str] = {}
    for idx, name, total_gib in device_names:
        max_memory[idx] = resolve_cap_for_gpu_name(name, total_vram_gib=total_gib)

    assert "cpu" not in max_memory and "disk" not in max_memory, (
        "max_memory must strictly contain GPU integer indices only (no CPU spill)."
    )
    return max_memory


def print_gpu_topology(max_memory: dict[int, str]) -> None:
    """Log the resolved PCI_BUS_ID GPU topology and strict VRAM caps."""
    import torch

    total_cap_gib = sum(float(v.replace("GiB", "")) for v in max_memory.values())
    print("==> Multi-GPU Topology (CUDA_DEVICE_ORDER=PCI_BUS_ID, zero CPU spill):")
    for idx, cap in sorted(max_memory.items()):
        name = torch.cuda.get_device_name(idx)
        props = torch.cuda.get_device_properties(idx)
        total_gib = props.total_memory / (1024**3)
        bf16_ok = props.major >= 8
        role = "display + compute (headroom reserved)" if "3080" in name.lower() else "headless compute"
        print(
            f"    cuda:{idx} | {name:<28} | {total_gib:5.2f} GiB total "
            f"| cap={cap:<7} | sm_{props.major}{props.minor} | bf16={bf16_ok} | {role}"
        )
    print(f"    Total capped VRAM budget: {total_cap_gib:.1f} GiB (cpu offload: DISABLED)")


def assert_no_cpu_offload(model: Any) -> None:
    """Verify `hf_device_map` placed 100% of sharded modules on CUDA GPUs."""
    device_map = getattr(model, "hf_device_map", None)
    if not device_map:
        return
    offloaded = {
        name: dev
        for name, dev in device_map.items()
        if str(dev).lower() in ("cpu", "disk", "meta")
    }
    if offloaded:
        sample = list(offloaded.items())[:8]
        raise RuntimeError(
            f"Strict no-CPU-spill policy violated! {len(offloaded)} module(s) were "
            f"offloaded off GPU: {sample}. Free VRAM before retrying."
        )


def load_processor_and_tokenizer(model_source: Path | str):
    """Load Gemma 4 AutoProcessor and its underlying SentencePiece tokenizer."""
    from transformers import AutoProcessor, AutoTokenizer

    source = str(model_source)
    try:
        processor = AutoProcessor.from_pretrained(source)
        tokenizer = getattr(processor, "tokenizer", processor)
    except Exception:
        processor = None
        tokenizer = AutoTokenizer.from_pretrained(source)

    if tokenizer.pad_token is None:
        tokenizer.pad_token = tokenizer.eos_token
    tokenizer.padding_side = "right"
    return processor, tokenizer


def _resolve_gemma4_attn_impl(model_source: Path | str) -> str | dict[str, str]:
    """Use PyTorch SDPA for text & vision while keeping Gemma4AudioModel on eager."""
    try:
        from transformers.models.gemma4.modeling_gemma4 import Gemma4AudioModel

        if not getattr(Gemma4AudioModel, "_supports_sdpa", True):
            return {
                "text_config": "sdpa",
                "vision_config": "sdpa",
                "audio_config": "eager",
            }
    except Exception:
        pass
    return "sdpa"


def load_gemma4_e2b_bf16(
    model_source: Path | str,
    max_memory: dict[int, str],
    device_map: str | dict[str, Any] = "auto",
):
    """Load Gemma 4 E2B in pure BF16 sharded across GPUs with zero CPU spill."""
    import torch
    from transformers import AutoModelForCausalLM

    model_cls = None
    for cls_name in (
        "Gemma4ForConditionalGeneration",
        "AutoModelForImageTextToText",
        "AutoModelForMultimodalLM",
    ):
        try:
            import transformers

            model_cls = getattr(transformers, cls_name, None)
            if model_cls is not None:
                break
        except Exception:
            continue
    if model_cls is None:
        model_cls = AutoModelForCausalLM

    source = str(model_source)
    from_pretrained_params = inspect.signature(model_cls.from_pretrained).parameters
    dtype_kw = "dtype" if "dtype" in from_pretrained_params else "torch_dtype"

    load_kwargs: dict[str, Any] = {
        dtype_kw: torch.bfloat16,
        "device_map": device_map,
        "max_memory": max_memory,
        "low_cpu_mem_usage": True,
        "attn_implementation": _resolve_gemma4_attn_impl(source),
    }
    assert "quantization_config" not in load_kwargs
    assert "offload_folder" not in load_kwargs
    assert "cpu" not in max_memory

    try:
        model = model_cls.from_pretrained(source, **load_kwargs)
    except ValueError as exc:
        msg = str(exc).lower()
        if "sdpa" in msg or "attn_implementation" in msg:
            from transformers import AutoConfig

            cfg = AutoConfig.from_pretrained(source)
            if hasattr(cfg, "text_config") and cfg.text_config is not None:
                cfg.text_config._attn_implementation = "sdpa"
            if hasattr(cfg, "vision_config") and cfg.vision_config is not None:
                cfg.vision_config._attn_implementation = "sdpa"
            if hasattr(cfg, "audio_config") and cfg.audio_config is not None:
                cfg.audio_config._attn_implementation = "eager"
            load_kwargs.pop("attn_implementation", None)
            load_kwargs["config"] = cfg
            model = model_cls.from_pretrained(source, **load_kwargs)
        else:
            raise

    assert_no_cpu_offload(model)
    model.config.use_cache = False
    return model


def collect_lm_linear_targets(
    model: Any,
    proj_suffixes: tuple[str, ...] = (
        "q_proj",
        "k_proj",
        "v_proj",
        "o_proj",
        "gate_proj",
        "up_proj",
        "down_proj",
    ),
) -> list[str]:
    """Return full names of all 205 language-model attention & MLP projections."""
    import torch.nn as nn

    targets: list[str] = []
    for full_name, module in model.named_modules():
        lowered = full_name.lower()
        if any(skip in lowered for skip in ("vision", "audio", "embed", "lm_head")):
            continue
        if isinstance(module, nn.Linear) and full_name.endswith(proj_suffixes):
            targets.append(full_name)
    return targets
