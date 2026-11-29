#!/usr/bin/env python3
"""Merge a trained DocHelper LoRA adapter into google/gemma-4-E2B-it and export
it to a mobile-ready .litertlm bundle for Android & iOS via litert-torch.

Note on OS support:
  - Merging runs natively on Windows, macOS (M4 Pro 24 GB), and Linux.
  - Converting to .litertlm via `litert-torch export_hf` runs natively on Linux
    and macOS (Apple Silicon). On Windows, run the merge here and run the
    export step either on your MacBook M4 Pro or inside WSL2 Linux.
"""

from __future__ import annotations

import argparse
import os
import platform
import shutil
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


def merge_lora(base_dir: Path, adapter_dir: Path, merged_dir: Path) -> None:
    import torch
    from peft import PeftModel
    from transformers import AutoModelForCausalLM, AutoProcessor, AutoTokenizer

    print(f"==> Merging {adapter_dir} into {base_dir} ...")
    try:
        from transformers import AutoModelForMultimodalLM
        base = AutoModelForMultimodalLM.from_pretrained(
            str(base_dir), dtype=torch.bfloat16, attn_implementation="eager", device_map="cpu"
        )
    except Exception:
        base = AutoModelForCausalLM.from_pretrained(
            str(base_dir), dtype=torch.bfloat16, attn_implementation="eager", device_map="cpu"
        )

    merged = PeftModel.from_pretrained(base, str(adapter_dir)).merge_and_unload()
    merged_dir.mkdir(parents=True, exist_ok=True)
    merged.save_pretrained(str(merged_dir), safe_serialization=True)

    tokenizer = AutoTokenizer.from_pretrained(str(base_dir))
    tokenizer.save_pretrained(str(merged_dir))
    try:
        processor = AutoProcessor.from_pretrained(str(base_dir))
        processor.save_pretrained(str(merged_dir))
    except Exception:
        pass
    print(f"    Merged Hugging Face model written to: {merged_dir}")


def export_litertlm(merged_dir: Path, export_dir: Path) -> int:
    export_dir.mkdir(parents=True, exist_ok=True)
    tool = shutil.which("litert-torch")
    if tool is None:
        if platform.system() == "Windows":
            print(
                "\n[INFO] `litert-torch` conversion requires Linux (WSL2) or macOS.\n"
                "Your merged checkpoint is ready at:\n"
                f"  {merged_dir}\n\n"
                "To produce the mobile .litertlm file:\n"
                "  1) On your MacBook M4 Pro (or inside WSL2 Linux), install:\n"
                "       uv tool install litert-torch-nightly\n"
                "  2) Run:\n"
                f"       litert-torch export_hf --model={merged_dir} "
                f"--output_dir={export_dir} --externalize_embedder\n"
                "  3) Import the resulting .litertlm file in DocHelper -> AI models.\n"
            )
            return 0
        print(
            "ERROR: `litert-torch` not found on PATH.\n"
            "Install it with:  uv tool install litert-torch-nightly\n"
            "Then re-run this script with --skip-merge.",
            file=sys.stderr,
        )
        return 1

    cmd = [
        tool,
        "export_hf",
        f"--model={merged_dir}",
        f"--output_dir={export_dir}",
        "--externalize_embedder",
    ]
    print("==> Running:", " ".join(cmd))
    return subprocess.call(cmd)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--work-dir", type=Path, default=default_work_dir())
    parser.add_argument("--skip-merge", action="store_true")
    parser.add_argument("--merge-only", action="store_true")
    args = parser.parse_args()

    work_dir = args.work_dir.resolve()
    base_dir = work_dir / "models" / "gemma-4-E2B-it"
    adapter_dir = work_dir / "checkpoints" / "gemma-4-E2B-dochelper-lora"
    merged_dir = work_dir / "checkpoints" / "gemma-4-E2B-dochelper-merged"
    export_dir = work_dir / "exports" / "gemma-4-E2B-dochelper-litertlm"

    if not args.skip_merge:
        if not adapter_dir.exists():
            print(f"ERROR: LoRA adapter not found at {adapter_dir}. Run train_gemma4.py first.", file=sys.stderr)
            return 1
        merge_lora(base_dir, adapter_dir, merged_dir)

    if args.merge_only:
        return 0

    return export_litertlm(merged_dir, export_dir)


if __name__ == "__main__":
    sys.exit(main())
