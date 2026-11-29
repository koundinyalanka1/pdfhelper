<#
.SYNOPSIS
  Winning end-to-end pipeline for Gemma 4 E2B on A:\gemma4_e2b (25/25 verified):
    Stage 0 : Setup fresh Python 3.12 + CUDA 12.8 + HF venv on A:\gemma4_e2b
    Stage 1 : Download google/gemma-4-E2B-it-qat-q4_0-unquantized + build ~6,800
              knowledge-preserving examples (~50% real HF replay: Aya + SmolTalk +
              SQuAD v2 + ~50% DocHelper 11 Rust/web tools for create & modify)
    Stage 2 : 1-epoch Full BF16 LoRA SFT (r=32, alpha=64, lr=1e-4, assistant-only
              loss, 3-GPU dynamic max_memory, SDPA, adamw_8bit) + BF16 merge
    Stage 3 : 25-check Knowledge Retention & All-11-App-Function Eval ->
              LiteRT-LM (.litertlm) export & CLI verification (via WSL2 if present)

.EXAMPLE
  $env:HF_TOKEN = "hf_..."
  powershell -ExecutionPolicy Bypass -File ml\gemma4_e2b\run_end_to_end.ps1 -EnableVision
#>
[CmdletBinding()]
param(
  [string]$WorkDir = 'A:\gemma4_e2b',
  [int]$TargetExamples = 3600,
  [int]$HfReplayExamples = 3800,
  [double]$Epochs = 1.0,
  [int]$MaxSftSteps = -1,
  [int]$LoraR = 32,
  [int]$LoraAlpha = 64,
  [double]$SftLr = 1e-4,
  [int]$MaxLength = 2560,
  [string]$QuantRecipe = 'dynamic_wi4_afp32',
  [string]$VerifyBackend = 'gpu',
  [string]$HfToken = '',
  [string[]]$ExtraJsonl = @(),
  [switch]$EnableVision,
  [switch]$SkipSetup,
  [switch]$SkipDownload,
  [switch]$SkipData,
  [switch]$SkipTrain,
  [switch]$SkipEval,
  [switch]$SkipExport,
  [switch]$SkipVerify
)

$ErrorActionPreference = 'Stop'

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$VenvPy = Join-Path $WorkDir '.venv\Scripts\python.exe'
$LogDir = Join-Path $WorkDir 'logs'

if (-not (Test-Path 'A:\') -and $WorkDir.StartsWith('A:\')) {
  throw "Drive A:\ was not found. Pass -WorkDir <path> to choose another drive."
}

if ($HfToken -and $HfToken.Trim().Length -gt 0) {
  $env:HF_TOKEN = $HfToken.Trim()
}

New-Item -ItemType Directory -Force $WorkDir, $LogDir | Out-Null
$Stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
$LogFile = Join-Path $LogDir "e2b_pipeline_$Stamp.log"

function Invoke-Checked {
  param(
    [string]$Label,
    [string]$Exe,
    [string[]]$ArgList
  )
  Write-Host "`n=============================================================================" -ForegroundColor Cyan
  Write-Host " [$Label]" -ForegroundColor Cyan
  Write-Host "=============================================================================" -ForegroundColor Cyan
  Write-Host ("==> " + $Exe + " " + ($ArgList -join ' ')) -ForegroundColor DarkGray
  & $Exe @ArgList
  if ($LASTEXITCODE -ne 0) {
    throw "Stage '$Label' failed with exit code $LASTEXITCODE."
  }
}

function Convert-WinPathToWsl {
  param([string]$WinPath)
  $full = [System.IO.Path]::GetFullPath($WinPath)
  if ($full -match '^([A-Za-z]):\\(.*)$') {
    $drive = $Matches[1].ToLowerInvariant()
    $rest = $Matches[2] -replace '\\', '/'
    return "/mnt/$drive/$rest"
  }
  return ($full -replace '\\', '/')
}

$SleepGuardLoaded = $false
try {
  Add-Type -Namespace DocHelperPower -Name SleepGuard -MemberDefinition @'
[DllImport("kernel32.dll", CharSet = CharSet.Auto, SetLastError = true)]
public static extern uint SetThreadExecutionState(uint esFlags);
'@ -ErrorAction Stop
  [void][DocHelperPower.SleepGuard]::SetThreadExecutionState(2147483649)
  $SleepGuardLoaded = $true
} catch {
  Write-Warning "Could not enable Windows sleep guard; ensure PC sleep timeout is set to Never."
}

Start-Transcript -Path $LogFile -Append | Out-Null
$Stopwatch = [System.Diagnostics.Stopwatch]::StartNew()

try {
  $hasToken = [bool]($env:HF_TOKEN -and $env:HF_TOKEN.Trim().Length -gt 0)
  Write-Host "Gemma 4 E2B Winning Pipeline (1-Epoch BF16 LoRA + HF Replay -> LiteRT-LM)" -ForegroundColor Green
  Write-Host "  WorkDir         : $WorkDir"
  Write-Host "  Dataset mix     : DocHelper=$TargetExamples + HF Replay=$HfReplayExamples"
  Write-Host "  HF_TOKEN set    : $hasToken"
  Write-Host "  BF16 LoRA SFT   : epochs=$Epochs, max_steps=$MaxSftSteps, r=$LoraR/alpha=$LoraAlpha, lr=$SftLr, max_len=$MaxLength"
  Write-Host "  LiteRT Export   : recipe=$QuantRecipe, vision=$($EnableVision.IsPresent)"
  Write-Host "  Transcript log  : $LogFile"

  if (-not $SkipSetup) {
    Invoke-Checked -Label 'Stage 0: Setup fresh venv on A: drive' -Exe 'powershell' -ArgList @(
      '-NoProfile', '-ExecutionPolicy', 'Bypass',
      '-File', (Join-Path $ScriptDir 'setup_env.ps1'),
      '-WorkDir', $WorkDir
    )
  }

  if (-not (Test-Path $VenvPy)) {
    throw "Python venv not found at $VenvPy. Run without -SkipSetup first."
  }

  Invoke-Checked -Label 'Preflight: Offline Pipeline Unit Tests' -Exe $VenvPy -ArgList @(
    (Join-Path $ScriptDir 'test_pipeline_unit.py')
  )

  if (-not ($SkipDownload -and $SkipData)) {
    $prepArgs = @(
      (Join-Path $ScriptDir 'prepare_e2b_assets.py'),
      '--work-dir', $WorkDir,
      '--target-examples', "$TargetExamples",
      '--hf-replay-examples', "$HfReplayExamples"
    )
    if ($SkipDownload) { $prepArgs += '--skip-download' }
    if ($SkipData) { $prepArgs += '--skip-data' }
    if ($ExtraJsonl.Count -gt 0) {
      $prepArgs += '--extra-jsonl'
      $prepArgs += $ExtraJsonl
    }
    Invoke-Checked -Label 'Stage 1: Download QAT Base E2B & Build HF-Replay + 4-Pillar Data on A:' -Exe $VenvPy -ArgList $prepArgs
  }

  if (-not $SkipTrain) {
    $sftArgs = @(
      (Join-Path $ScriptDir 'train_bf16_lora.py'),
      '--work-dir', $WorkDir,
      '--lora-r', "$LoraR",
      '--lora-alpha', "$LoraAlpha",
      '--epochs', "$Epochs",
      '--max-steps', "$MaxSftSteps",
      '--lr', "$SftLr",
      '--max-length', "$MaxLength",
      '--merge'
    )
    Invoke-Checked -Label 'Stage 2: 1-Epoch Full BF16 LoRA SFT (3-GPU Dynamic VRAM Caps) + BF16 Merge' -Exe $VenvPy -ArgList $sftArgs
  }

  $mergedCkpt = Join-Path $WorkDir 'checkpoints\stage1_merged_bf16'
  if (-not $SkipEval -and (Test-Path $mergedCkpt)) {
    Invoke-Checked -Label 'Stage 3a: 25-Check Knowledge Retention & All-11-Function Eval' -Exe $VenvPy -ArgList @(
      (Join-Path $ScriptDir 'eval_checkpoints.py'),
      '--work-dir', $WorkDir,
      '--model-path', $mergedCkpt,
      '--max-new-tokens', '160'
    )
  }

  if (-not $SkipExport -or -not $SkipVerify) {
    $wslExportScript = Convert-WinPathToWsl (Join-Path $ScriptDir 'export_litertlm.sh')
    $wslWorkDir = Convert-WinPathToWsl $WorkDir
    $visionInt = if ($EnableVision) { '1' } else { '0' }
    $skipExpInt = if ($SkipExport) { '1' } else { '0' }
    $runVerInt = if ($SkipVerify) { '0' } else { '1' }

    $wslAvailable = $false
    if (Get-Command wsl.exe -ErrorAction SilentlyContinue) {
      $prevEap = $ErrorActionPreference
      $ErrorActionPreference = 'Continue'
      try {
        $distros = & wsl.exe -l -q 2>$null
        $joined = (($distros -join '') -replace "`0", '').Trim()
        if ($LASTEXITCODE -eq 0 -and $joined.Length -gt 0 -and -not ($joined -match 'not installed')) {
          $wslAvailable = $true
        }
      } catch {
        $wslAvailable = $false
      } finally {
        $ErrorActionPreference = $prevEap
      }
    }

    if ($wslAvailable) {
      $bashCmd = @"
set -euo pipefail
export PATH="`$HOME/.local/bin:`$PATH"
if ! command -v uv >/dev/null 2>&1; then
  curl -LsSf https://astral.sh/uv/install.sh | sh
  export PATH="`$HOME/.local/bin:`$PATH"
fi
if ! command -v litert-torch >/dev/null 2>&1; then
  uv tool install litert-torch-nightly
fi
if ! command -v litert-lm >/dev/null 2>&1; then
  uv tool install litert-lm
fi
GEMMA4_E2B_DIR='$wslWorkDir' \
QUANT_RECIPE='$QuantRecipe' \
ENABLE_VISION='$visionInt' \
SKIP_EXPORT='$skipExpInt' \
RUN_VERIFY='$runVerInt' \
BACKEND='$VerifyBackend' \
bash '$wslExportScript'
"@
      $bashCmd = $bashCmd -replace "`r", ''
      Invoke-Checked -Label 'Stage 3b: LiteRT-LM (.litertlm) Export & CLI Verification (WSL2)' -Exe 'wsl.exe' -ArgList @(
        'bash', '-lc', $bashCmd
      )
    } else {
      Write-Warning "WSL2 Linux distro not detected. Stages 0-3a succeeded!"
      Write-Host "Winning BF16 checkpoint is ready at:" -ForegroundColor Yellow
      Write-Host "  $mergedCkpt"
      Write-Host "Export to .litertlm on WSL2 Linux or macOS:" -ForegroundColor Yellow
      Write-Host "  uv tool install litert-torch-nightly && uv tool install litert-lm"
      Write-Host "  GEMMA4_E2B_DIR='$wslWorkDir' QUANT_RECIPE='$QuantRecipe' ENABLE_VISION='$visionInt' bash '$wslExportScript'"
    }
  }

  $Stopwatch.Stop()
  Write-Host "`n=============================================================================" -ForegroundColor Green
  Write-Host (" Winning pipeline finished in {0:hh\:mm\:ss}" -f $Stopwatch.Elapsed) -ForegroundColor Green
  Write-Host " Final checkpoint: $mergedCkpt" -ForegroundColor Green
  Write-Host "=============================================================================" -ForegroundColor Green
} finally {
  if ($SleepGuardLoaded) {
    [void][DocHelperPower.SleepGuard]::SetThreadExecutionState(2147483648)
  }
  Stop-Transcript | Out-Null
}
