<#
.SYNOPSIS
  Fresh Python 3.12 + CUDA 12.8 + HF SFT environment setup on A:\gemma4_e2b
  for the 3-GPU (RTX 5060 Ti + RTX 3080/3080 Ti + RTX 3060) Gemma 4 E2B pipeline.
#>
param(
  [string]$WorkDir = 'A:\gemma4_e2b'
)

$ErrorActionPreference = 'Stop'

if (-not (Test-Path 'A:\') -and $WorkDir.StartsWith('A:\')) {
  throw "Drive A:\ was not found. Pass -WorkDir <path> to override."
}

$uvBin = Join-Path $HOME '.local\bin\uv.exe'
if (-not (Get-Command uv -ErrorAction SilentlyContinue) -and -not (Test-Path $uvBin)) {
  Write-Host '==> Installing uv...' -ForegroundColor Cyan
  irm https://astral.sh/uv/install.ps1 | iex
}
$uv = if (Get-Command uv -ErrorAction SilentlyContinue) { 'uv' } else { $uvBin }

New-Item -ItemType Directory -Force `
  $WorkDir, `
  "$WorkDir\models", `
  "$WorkDir\data", `
  "$WorkDir\checkpoints", `
  "$WorkDir\exports", `
  "$WorkDir\hf_cache", `
  "$WorkDir\uv_cache" | Out-Null

$env:UV_CACHE_DIR = "$WorkDir\uv_cache"
$env:UV_LINK_MODE = 'copy'
$venvPy = "$WorkDir\.venv\Scripts\python.exe"

if (-not (Test-Path $venvPy)) {
  Write-Host "==> Creating fresh Python 3.12 venv at $WorkDir\.venv..." -ForegroundColor Cyan
  & $uv venv "$WorkDir\.venv" --python 3.12 --seed
}

Write-Host '==> Installing CUDA 12.8 PyTorch + HF SFT stack (Blackwell RTX 5060 Ti + Ampere 3080/3060)...' -ForegroundColor Cyan
& $uv pip install --python $venvPy --index-url https://download.pytorch.org/whl/cu128 torch torchvision
if ($LASTEXITCODE -ne 0) { throw "Failed to install CUDA 12.8 PyTorch." }
& $uv pip install --python $venvPy `
  --extra-index-url https://download.pytorch.org/whl/cu128 `
  --index-strategy unsafe-best-match `
  transformers peft trl datasets accelerate bitsandbytes `
  safetensors huggingface_hub sentencepiece protobuf pillow
if ($LASTEXITCODE -ne 0) { throw "Failed to install Hugging Face stack." }

Write-Host '==> Verifying CUDA PyTorch and dynamic 3-GPU PCI_BUS_ID topology...' -ForegroundColor Cyan
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
& $venvPy -c "import sys, torch; assert torch.cuda.is_available(), 'CUDA PyTorch is NOT active!'; assert '+cu' in torch.__version__, f'Expected CUDA wheel, got {torch.__version__}'; sys.path.insert(0, r'$scriptDir'); from gpu_env import configure_cuda_environment, build_max_memory_map, print_gpu_topology; configure_cuda_environment(r'$WorkDir'); mm = build_max_memory_map(); print('PyTorch:', torch.__version__); print_gpu_topology(mm)"
if ($LASTEXITCODE -ne 0) { throw "Environment verification failed." }

Write-Host "`nFresh environment ready on $WorkDir" -ForegroundColor Green
Write-Host "Run the full winning pipeline with:"
Write-Host "  powershell -ExecutionPolicy Bypass -File ml\gemma4_e2b\run_end_to_end.ps1 -EnableVision"
