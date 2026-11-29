#!/usr/bin/env bash
# Set up the Python ML environment for Gemma 4 E2B fine-tuning & LiteRT-LM export
# on macOS (Apple Silicon M4 Pro 24 GB) or Linux.
set -euo pipefail

WORK_DIR="${DOCHELPER_AI_DIR:-$HOME/dochelper_ai}"
mkdir -p "$WORK_DIR"/{models,data,checkpoints,exports,hf_cache,uv_cache}

if ! command -v uv >/dev/null 2>&1; then
  echo "==> Installing uv..."
  curl -LsSf https://astral.sh/uv/install.sh | sh
  export PATH="$HOME/.local/bin:$PATH"
fi

export UV_CACHE_DIR="$WORK_DIR/uv_cache"
VENV_PY="$WORK_DIR/.venv/bin/python"

if [ ! -x "$VENV_PY" ]; then
  echo "==> Creating Python 3.12 venv at $WORK_DIR/.venv..."
  uv venv "$WORK_DIR/.venv" --python 3.12 --seed
fi

if [ "$(uname -s)" = "Darwin" ]; then
  echo "==> Installing PyTorch (Apple Silicon MPS) + Hugging Face stack..."
  uv pip install --python "$VENV_PY" torch torchvision transformers peft trl datasets accelerate huggingface_hub safetensors sentencepiece protobuf pillow
else
  echo "==> Installing PyTorch (CUDA 12.8) + Hugging Face stack..."
  uv pip install --python "$VENV_PY" --index-url https://download.pytorch.org/whl/cu128 torch torchvision
  uv pip install --python "$VENV_PY" transformers peft trl datasets accelerate huggingface_hub bitsandbytes safetensors sentencepiece protobuf pillow
fi

"$VENV_PY" -c "import torch; print('PyTorch:', torch.__version__, 'CUDA:', torch.cuda.is_available(), 'MPS:', hasattr(torch.backends, 'mps') and torch.backends.mps.is_available())"
echo "Done. Next:"
echo "  $VENV_PY scripts/ai/download_gemma4.py --work-dir '$WORK_DIR'"
echo "  $VENV_PY scripts/ai/generate_training_data.py --work-dir '$WORK_DIR'"
echo "  $VENV_PY scripts/ai/train_gemma4.py --work-dir '$WORK_DIR' --merge"
echo "  $VENV_PY scripts/ai/export_litertlm.py --work-dir '$WORK_DIR' --skip-merge"
