<#
.SYNOPSIS
  Set up the Python ML environment for Gemma 4 E2B fine-tuning on Windows
  (defaults to A:\dochelper_ai with CUDA 12.8 PyTorch for RTX 5060 Ti).
#>
param(
  [string]$WorkDir = 'A:\dochelper_ai'
)

$ErrorActionPreference = 'Stop'
$uvBin = Join-Path $HOME '.local\bin\uv.exe'
if (-not (Get-Command uv -ErrorAction SilentlyContinue) -and -not (Test-Path $uvBin)) {
  Write-Host '==> Installing uv...' -ForegroundColor Cyan
  irm https://astral.sh/uv/install.ps1 | iex
}
$uv = if (Get-Command uv -ErrorAction SilentlyContinue) { 'uv' } else { $uvBin }

New-Item -ItemType Directory -Force $WorkDir, "$WorkDir\models", "$WorkDir\data", "$WorkDir\checkpoints", "$WorkDir\exports", "$WorkDir\hf_cache", "$WorkDir\uv_cache" | Out-Null

$env:UV_CACHE_DIR = "$WorkDir\uv_cache"
$env:UV_LINK_MODE = 'copy'
$venvPy = "$WorkDir\.venv\Scripts\python.exe"

if (-not (Test-Path $venvPy)) {
  Write-Host "==> Creating Python 3.12 venv at $WorkDir\.venv..." -ForegroundColor Cyan
  & $uv venv "$WorkDir\.venv" --python 3.12 --seed
}

Write-Host '==> Installing CUDA 12.8 PyTorch (Blackwell RTX 5060 Ti + Ampere support)...' -ForegroundColor Cyan
& $uv pip install --python $venvPy --index-url https://download.pytorch.org/whl/cu128 torch torchvision

Write-Host '==> Installing Hugging Face fine-tuning stack...' -ForegroundColor Cyan
& $uv pip install --python $venvPy transformers peft trl datasets accelerate huggingface_hub bitsandbytes safetensors sentencepiece protobuf pillow

Write-Host '==> Verifying CUDA...' -ForegroundColor Cyan
& $venvPy -c "import torch; print('PyTorch:', torch.__version__, 'CUDA:', torch.version.cuda, 'Available:', torch.cuda.is_available(), 'GPUs:', [torch.cuda.get_device_name(i) for i in range(torch.cuda.device_count())])"
Write-Host "Done. Use: $venvPy scripts\ai\download_gemma4.py" -ForegroundColor Green
