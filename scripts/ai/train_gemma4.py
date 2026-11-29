#!/usr/bin/env python3
"""Cross-platform LoRA / QLoRA fine-tuning for google/gemma-4-E2B-it on DocHelper's
multilingual + Rust-tool dataset.

Hardware selection:
  - Windows / Linux with NVIDIA GPUs:
      --gpu best (default): automatically picks the single GPU with the highest VRAM
                            (e.g. RTX 5060 Ti 16 GB on this system) and pins
                            CUDA_VISIBLE_DEVICES before importing torch, which is
                            faster and avoids heterogeneous multi-GPU bottlenecks.
      --gpu <index>       : pin a specific CUDA GPU index (e.g. --gpu 2).
      --gpu all           : expose all CUDA GPUs (uses accelerate / device_map='auto').
  - macOS Apple Silicon (e.g. MacBook M4 Pro 24 GB):
      Automatically uses MPS with BF16/FP16 LoRA and gradient checkpointing.

Storage:
  - Windows defaults to A:\\dochelper_ai (override with --work-dir or DOCHELPER_AI_DIR).
  - macOS / Linux defaults to ~/dochelper_ai.
"""

from __future__ import annotations

import argparse
import json
import os
import platform
import subprocess
import sys
from pathlib import Path


def default_work_dir() -> Path:
    env_dir = os.environ.get("DOCHELPER_AI_DIR")
    if env_dir:
        return Path(env_dir)
    if platform.system() == "Windows" and Path("A:/").exists():
        return Path("A:/dochelper_ai")
    return Path.home() / "dochelper_ai"


def detect_nvidia_gpus() -> list[tuple[int, str, int]]:
    """Return [(index, name, vram_mib), ...] via nvidia-smi, or []."""
    try:
        out = subprocess.check_output(
            [
                "nvidia-smi",
                "--query-gpu=index,name,memory.total",
                "--format=csv,noheader,nounits",
            ],
            text=True,
            stderr=subprocess.DEVNULL,
        )
    except Exception:
        return []
    gpus: list[tuple[int, str, int]] = []
    for line in out.strip().splitlines():
        parts = [p.strip() for p in line.split(",")]
        if len(parts) >= 3:
            try:
                gpus.append((int(parts[0]), parts[1], int(float(parts[2]))))
            except ValueError:
                pass
    return gpus


def configure_gpu_env(gpu_arg: str) -> str:
    """Pin CUDA_VISIBLE_DEVICES BEFORE importing torch. Returns a short description."""
    gpus = detect_nvidia_gpus()
    if not gpus:
        if platform.system() == "Darwin" and platform.machine() == "arm64":
            os.environ.setdefault("PYTORCH_ENABLE_MPS_FALLBACK", "1")
            return "Apple Silicon MPS"
        return "CPU"

    if gpu_arg == "all":
        desc = ", ".join(f"[{i}] {name} ({mem} MiB)" for i, name, mem in gpus)
        return f"All CUDA GPUs: {desc}"

    if gpu_arg == "best":
        # Match nvidia-smi PCI ordering so CUDA_VISIBLE_DEVICES always picks the exact GPU.
        os.environ["CUDA_DEVICE_ORDER"] = "PCI_BUS_ID"
        # Highest VRAM first, tie-break by newest/highest index (e.g. RTX 5060 Ti 16 GB).
        best = max(gpus, key=lambda g: (g[2], g[0]))
        os.environ["CUDA_VISIBLE_DEVICES"] = str(best[0])
        return f"Single CUDA GPU [{best[0]}] {best[1]} ({best[2]} MiB)"

    os.environ["CUDA_DEVICE_ORDER"] = "PCI_BUS_ID"
    os.environ["CUDA_VISIBLE_DEVICES"] = gpu_arg
    chosen = next((g for g in gpus if str(g[0]) == gpu_arg), None)
    if chosen:
        return f"Single CUDA GPU [{chosen[0]}] {chosen[1]} ({chosen[2]} MiB)"
    return f"CUDA_VISIBLE_DEVICES={gpu_arg}"


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--work-dir", type=Path, default=default_work_dir())
    parser.add_argument(
        "--model-path",
        type=Path,
        default=None,
        help="Path to local google/gemma-4-E2B-it directory (defaults to <work-dir>/models/gemma-4-E2B-it).",
    )
    parser.add_argument(
        "--gpu",
        default="best",
        help="'best' (highest VRAM single GPU, e.g. RTX 5060 Ti), a GPU index like '2', or 'all'.",
    )
    parser.add_argument("--epochs", type=int, default=3)
    parser.add_argument("--batch-size", type=int, default=1)
    parser.add_argument("--grad-accum", type=int, default=8)
    parser.add_argument("--lr", type=float, default=2e-4)
    parser.add_argument("--max-seq-len", type=int, default=2048)
    parser.add_argument("--lora-r", type=int, default=16)
    parser.add_argument("--lora-alpha", type=int, default=32)
    parser.add_argument(
        "--qlora",
        action="store_true",
        default=None,
        help="Use 4-bit QLoRA (auto-enabled on CUDA if bitsandbytes works; disabled on MPS).",
    )
    parser.add_argument(
        "--no-qlora",
        action="store_true",
        help="Force full BF16/FP16 LoRA instead of 4-bit QLoRA.",
    )
    parser.add_argument("--max-steps", type=int, default=-1, help="Optional cap for quick smoke tests.")
    parser.add_argument(
        "--merge",
        action="store_true",
        help="Also merge LoRA weights into <work-dir>/checkpoints/gemma-4-E2B-dochelper-merged after training.",
    )
    return parser.parse_args()


def load_jsonl(path: Path) -> list[dict]:
    rows: list[dict] = []
    with path.open("r", encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if line:
                rows.append(json.loads(line))
    return rows


def render_examples(rows: list[dict], tokenizer) -> list[dict]:
    rendered = []
    for row in rows:
        text = tokenizer.apply_chat_template(
            row["messages"],
            tools=row.get("tools") or None,
            tokenize=False,
            add_generation_prompt=False,
        )
        rendered.append({"text": text})
    return rendered


def main() -> int:
    args = parse_args()

    # Configure GPU & caches BEFORE importing torch/transformers.
    work_dir = args.work_dir.resolve()
    hf_cache = work_dir / "hf_cache"
    hf_cache.mkdir(parents=True, exist_ok=True)
    os.environ["HF_HOME"] = str(hf_cache)
    os.environ["HF_HUB_CACHE"] = str(hf_cache / "hub")

    device_desc = configure_gpu_env(args.gpu)
    print(f"==> Device selection: {device_desc}")
    print(f"==> Work directory:   {work_dir}")

    import torch
    from datasets import Dataset
    from peft import LoraConfig, get_peft_model, prepare_model_for_kbit_training
    from transformers import AutoModelForCausalLM, AutoProcessor, AutoTokenizer
    from trl import SFTConfig, SFTTrainer

    has_cuda = torch.cuda.is_available()
    has_mps = hasattr(torch.backends, "mps") and torch.backends.mps.is_available()
    print(
        f"==> PyTorch {torch.__version__} | CUDA={has_cuda} "
        f"({torch.cuda.get_device_name(0) if has_cuda else 'n/a'}) | MPS={has_mps}"
    )

    model_dir = args.model_path or (work_dir / "models" / "gemma-4-E2B-it")
    if not model_dir.exists():
        print(f"ERROR: Base model not found at {model_dir}. Run download_gemma4.py first.", file=sys.stderr)
        return 1

    train_jsonl = work_dir / "data" / "dochelper_train.jsonl"
    val_jsonl = work_dir / "data" / "dochelper_val.jsonl"
    if not train_jsonl.exists():
        print(f"ERROR: Dataset not found at {train_jsonl}. Run generate_training_data.py first.", file=sys.stderr)
        return 1

    adapter_dir = work_dir / "checkpoints" / "gemma-4-E2B-dochelper-lora"
    merged_dir = work_dir / "checkpoints" / "gemma-4-E2B-dochelper-merged"
    adapter_dir.mkdir(parents=True, exist_ok=True)

    # Load tokenizer / processor
    try:
        processor = AutoProcessor.from_pretrained(str(model_dir))
        tokenizer = getattr(processor, "tokenizer", processor)
    except Exception:
        processor = None
        tokenizer = AutoTokenizer.from_pretrained(str(model_dir))

    if tokenizer.pad_token is None:
        tokenizer.pad_token = tokenizer.eos_token
    tokenizer.padding_side = "right"

    print("==> Formatting dataset with Gemma 4 native chat + tool template...")
    train_rows = render_examples(load_jsonl(train_jsonl), tokenizer)
    val_rows = render_examples(load_jsonl(val_jsonl), tokenizer) if val_jsonl.exists() else []
    train_ds = Dataset.from_list(train_rows)
    val_ds = Dataset.from_list(val_rows) if val_rows else None
    print(f"    Train samples: {len(train_ds)} | Val samples: {len(val_ds) if val_ds else 0}")

    # Decide quantization: 4-bit QLoRA on CUDA (fits 16 GB RTX 5060 Ti with plenty of headroom),
    # BF16/FP16 LoRA on Apple Silicon M4 Pro 24 GB or when --no-qlora is requested.
    use_qlora = False
    if has_cuda and not args.no_qlora:
        if args.qlora is not False:
            try:
                import bitsandbytes  # noqa: F401
                use_qlora = True
            except Exception:
                use_qlora = False

    dtype = torch.bfloat16 if (has_cuda and torch.cuda.is_bf16_supported()) else (torch.bfloat16 if has_mps else torch.float32)
    load_kwargs: dict = {
        "dtype": dtype,
        # Gemma4AudioModel in transformers 5.x requires eager attention.
        "attn_implementation": "eager",
    }

    if use_qlora:
        from transformers import BitsAndBytesConfig

        print("==> Loading Gemma 4 E2B in 4-bit NF4 QLoRA mode (CUDA)...")
        load_kwargs["quantization_config"] = BitsAndBytesConfig(
            load_in_4bit=True,
            bnb_4bit_quant_type="nf4",
            bnb_4bit_compute_dtype=dtype,
            bnb_4bit_use_double_quant=True,
        )
        load_kwargs["device_map"] = "auto" if args.gpu == "all" else {"": 0}
    elif has_cuda:
        print(f"==> Loading Gemma 4 E2B in {dtype} mode (CUDA)...")
        load_kwargs["device_map"] = "auto" if args.gpu == "all" else {"": 0}
    elif has_mps:
        print(f"==> Loading Gemma 4 E2B in {dtype} mode (Apple Silicon MPS)...")
        load_kwargs["device_map"] = {"": "mps"}
    else:
        print("==> Loading Gemma 4 E2B on CPU (slow; intended for smoke tests only)...")

    # Gemma 4 E2B is multimodal; load CausalLM / conditional generation cleanly.
    try:
        from transformers import AutoModelForMultimodalLM
        model = AutoModelForMultimodalLM.from_pretrained(str(model_dir), **load_kwargs)
    except Exception:
        model = AutoModelForCausalLM.from_pretrained(str(model_dir), **load_kwargs)

    model.config.use_cache = False
    if use_qlora:
        model = prepare_model_for_kbit_training(model, use_gradient_checkpointing=True)
    else:
        model.gradient_checkpointing_enable()

    # Target language model attention + MLP linear layers only (keeps vision/audio
    # towers and their Gemma4ClippableLinear wrappers frozen).
    lm_proj_suffixes = (
        "q_proj",
        "k_proj",
        "v_proj",
        "o_proj",
        "gate_proj",
        "up_proj",
        "down_proj",
    )
    target_modules: list[str] = []
    for full_name, module in model.named_modules():
        if "vision" in full_name or "audio" in full_name:
            continue
        if isinstance(module, torch.nn.Linear) and full_name.endswith(lm_proj_suffixes):
            target_modules.append(full_name)
    if not target_modules:
        target_modules = list(lm_proj_suffixes)
    print(f"==> Attaching LoRA to {len(target_modules)} language-model linear layers...")

    lora_config = LoraConfig(
        r=args.lora_r,
        lora_alpha=args.lora_alpha,
        lora_dropout=0.05,
        bias="none",
        task_type="CAUSAL_LM",
        target_modules=target_modules,
    )
    model = get_peft_model(model, lora_config)
    model.print_trainable_parameters()

    sft_args = SFTConfig(
        output_dir=str(adapter_dir),
        num_train_epochs=args.epochs,
        max_steps=args.max_steps,
        per_device_train_batch_size=args.batch_size,
        per_device_eval_batch_size=args.batch_size,
        gradient_accumulation_steps=args.grad_accum,
        learning_rate=args.lr,
        lr_scheduler_type="cosine",
        warmup_steps=5,
        logging_steps=1,
        save_strategy="epoch",
        eval_strategy="epoch" if val_ds is not None else "no",
        bf16=(has_cuda and dtype == torch.bfloat16),
        fp16=(has_cuda and dtype == torch.float16),
        optim="paged_adamw_8bit" if use_qlora else "adamw_torch",
        max_length=args.max_seq_len,
        dataset_text_field="text",
        packing=False,
        report_to="none",
        gradient_checkpointing=True,
        gradient_checkpointing_kwargs={"use_reentrant": False},
        dataloader_pin_memory=has_cuda,
    )

    trainer = SFTTrainer(
        model=model,
        processing_class=tokenizer,
        args=sft_args,
        train_dataset=train_ds,
        eval_dataset=val_ds,
    )

    print("==> Starting fine-tuning...")
    trainer.train()

    print(f"==> Saving LoRA adapter to {adapter_dir} ...")
    trainer.model.save_pretrained(str(adapter_dir))
    tokenizer.save_pretrained(str(adapter_dir))
    if processor is not None:
        try:
            processor.save_pretrained(str(adapter_dir))
        except Exception:
            pass

    if args.merge:
        print(f"==> Merging LoRA adapter into base weights -> {merged_dir} ...")
        del trainer, model
        if has_cuda:
            torch.cuda.empty_cache()
        from peft import PeftModel

        try:
            from transformers import AutoModelForMultimodalLM
            base = AutoModelForMultimodalLM.from_pretrained(str(model_dir), dtype=torch.bfloat16, attn_implementation="eager", device_map="cpu")
        except Exception:
            base = AutoModelForCausalLM.from_pretrained(str(model_dir), dtype=torch.bfloat16, attn_implementation="eager", device_map="cpu")
        merged = PeftModel.from_pretrained(base, str(adapter_dir)).merge_and_unload()
        merged_dir.mkdir(parents=True, exist_ok=True)
        merged.save_pretrained(str(merged_dir), safe_serialization=True)
        tokenizer.save_pretrained(str(merged_dir))
        if processor is not None:
            try:
                processor.save_pretrained(str(merged_dir))
            except Exception:
                pass
        print(f"    Merged checkpoint saved: {merged_dir}")

    print("Training complete.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
