#!/usr/bin/env python3
"""Download Gemma 4 E2B weights (both the mobile .litertlm bundle and the
Hugging Face PyTorch checkpoint for fine-tuning).

Works identically on Windows (defaults to A:\\dochelper_ai) and macOS/Linux
(defaults to ~/dochelper_ai). Override with --work-dir or DOCHELPER_AI_DIR.
"""

from __future__ import annotations

import argparse
import os
import platform
import sys
from pathlib import Path


LITERT_REPO = "litert-community/gemma-4-E2B-it-litert-lm"
LITERT_FILE = "gemma-4-E2B-it.litertlm"
BASE_REPO = "google/gemma-4-E2B-it"


def default_work_dir() -> Path:
    env_dir = os.environ.get("DOCHELPER_AI_DIR")
    if env_dir:
        return Path(env_dir)
    if platform.system() == "Windows" and Path("A:/").exists():
        return Path("A:/dochelper_ai")
    return Path.home() / "dochelper_ai"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--work-dir",
        type=Path,
        default=default_work_dir(),
        help="Root folder for AI models, caches, data, and checkpoints.",
    )
    parser.add_argument(
        "--only",
        choices=["all", "litertlm", "base"],
        default="all",
        help="Which artifact(s) to download (default: all).",
    )
    parser.add_argument(
        "--token",
        default=os.environ.get("HF_TOKEN"),
        help="Optional Hugging Face token (not required; repos are ungated).",
    )
    args = parser.parse_args()

    work_dir: Path = args.work_dir.resolve()
    models_dir = work_dir / "models"
    hf_cache = work_dir / "hf_cache"
    models_dir.mkdir(parents=True, exist_ok=True)
    hf_cache.mkdir(parents=True, exist_ok=True)

    # Keep Hugging Face cache inside the chosen work_dir (e.g. A:\dochelper_ai\hf_cache).
    os.environ["HF_HOME"] = str(hf_cache)
    os.environ["HF_HUB_CACHE"] = str(hf_cache / "hub")

    from huggingface_hub import hf_hub_download, snapshot_download

    if args.only in ("all", "litertlm"):
        litert_dir = models_dir / "litertlm"
        litert_dir.mkdir(parents=True, exist_ok=True)
        print(f"==> Downloading {LITERT_REPO}/{LITERT_FILE} to {litert_dir} ...")
        litert_path = hf_hub_download(
            repo_id=LITERT_REPO,
            filename=LITERT_FILE,
            local_dir=str(litert_dir),
            token=args.token,
        )
        size_gb = Path(litert_path).stat().st_size / (1024**3)
        print(f"    Saved: {litert_path} ({size_gb:.2f} GB)")

    if args.only in ("all", "base"):
        base_dir = models_dir / "gemma-4-E2B-it"
        base_dir.mkdir(parents=True, exist_ok=True)
        print(f"==> Downloading {BASE_REPO} to {base_dir} ...")
        snapshot_download(
            repo_id=BASE_REPO,
            local_dir=str(base_dir),
            token=args.token,
        )
        print(f"    Saved: {base_dir}")

    print("Done.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
