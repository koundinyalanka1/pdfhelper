# DocHelper Gemma 4 E2B Training & Export Pipeline

Cross-platform scripts to download **Gemma 4 E2B** (`google/gemma-4-E2B-it` and `litert-community/gemma-4-E2B-it-litert-lm`), generate multilingual + Rust-tool SFT datasets, fine-tune with LoRA/QLoRA, and export a `.litertlm` model for Android and iOS.

Both repositories are **Apache 2.0 and ungated** (no Hugging Face token required).

## Storage Locations
- **Windows:** defaults to `A:\dochelper_ai\` (`models/`, `data/`, `checkpoints/`, `exports/`, `hf_cache/`, `.venv/`).
- **macOS / Linux:** defaults to `~/dochelper_ai/`.
- Override anywhere via `--work-dir <path>` or `DOCHELPER_AI_DIR=<path>`.

## Windows Quickstart (RTX 5060 Ti 16 GB)

```powershell
# 1. Set up Python 3.12 + CUDA 12.8 PyTorch + HF stack on A:\dochelper_ai
powershell -ExecutionPolicy Bypass -File scripts\ai\setup_env.ps1

# 2. Download Gemma 4 E2B (.litertlm mobile bundle + HF base weights)
A:\dochelper_ai\.venv\Scripts\python.exe scripts\ai\download_gemma4.py

# 3. Generate DocHelper multilingual + Rust-tool SFT dataset
A:\dochelper_ai\.venv\Scripts\python.exe scripts\ai\generate_training_data.py

# 4. Fine-tune on the highest-VRAM single GPU (RTX 5060 Ti 16 GB, GPU 2) and merge
#    Pass --gpu all to expose all GPUs, or --gpu <index> to choose one manually.
A:\dochelper_ai\.venv\Scripts\python.exe scripts\ai\train_gemma4.py --gpu best --epochs 3 --merge

# 5. Export merged weights to .litertlm (run the litert-torch step on Mac M4 Pro or WSL2)
A:\dochelper_ai\.venv\Scripts\python.exe scripts\ai\export_litertlm.py --skip-merge
```

## macOS Quickstart (MacBook M4 Pro 24 GB)

```bash
# 1. Set up Python 3.12 + MPS PyTorch + HF stack
bash scripts/ai/setup_env.sh

# 2. Download Gemma 4 E2B
~/dochelper_ai/.venv/bin/python scripts/ai/download_gemma4.py

# 3. Generate dataset
~/dochelper_ai/.venv/bin/python scripts/ai/generate_training_data.py

# 4. Fine-tune on Apple Silicon MPS and merge
~/dochelper_ai/.venv/bin/python scripts/ai/train_gemma4.py --epochs 3 --merge

# 5. Convert merged checkpoint to mobile .litertlm
uv tool install litert-torch-nightly
~/dochelper_ai/.venv/bin/python scripts/ai/export_litertlm.py --skip-merge
```

## Using the Model in DocHelper
- **Out of the box:** Open **PDF Tools → AI models** in DocHelper and tap **Download Gemma 4 E2B** (downloads the official `gemma-4-E2B-it.litertlm` directly to app-private storage on Android or iOS).
- **Custom fine-tuned model:** Copy your exported `.litertlm` file to the phone and import it via **AI models → Import a model file**.
