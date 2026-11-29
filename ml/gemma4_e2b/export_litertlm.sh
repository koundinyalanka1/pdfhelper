#!/usr/bin/env bash
# =============================================================================
# Stage 2b & Stage 3: LiteRT-LM (.litertlm) Export, MTP Speculative Decoding
# Inspection, and CLI Verification Suite for Gemma 4 E2B.
#
# Run on Linux / WSL2 (maps Windows A:\gemma4_e2b -> /mnt/a/gemma4_e2b) or macOS.
#
# Usage:
#   # Standard text + tool-calling export (4-bit QAT weights, externalized embedder):
#   bash export_litertlm.sh
#
#   # Enable on-demand mobile vision encoder (stays unloaded until an image is passed):
#   ENABLE_VISION=1 bash export_litertlm.sh
#
#   # Export AND run full litert-lm verification (speed, RAM, multilingual, tool JSON):
#   RUN_VERIFY=1 BACKEND=gpu bash export_litertlm.sh
#
#   # Run verification only against an already-exported .litertlm bundle:
#   SKIP_EXPORT=1 RUN_VERIFY=1 BACKEND=cpu bash export_litertlm.sh
# =============================================================================

set -euo pipefail

export PATH="$HOME/.local/bin:$PATH"

# -----------------------------------------------------------------------------
# 1. Paths (defaults to A: drive via WSL2 /mnt/a/gemma4_e2b when present)
# -----------------------------------------------------------------------------
if [[ -n "${GEMMA4_E2B_DIR:-}" ]]; then
  WORK_DIR="$GEMMA4_E2B_DIR"
elif [[ -d "/mnt/a" ]]; then
  WORK_DIR="/mnt/a/gemma4_e2b"
else
  WORK_DIR="$HOME/gemma4_e2b"
fi

# Point directly at the winning 1-epoch merged BF16 checkpoint (started from
# google/gemma-4-E2B-it-qat-q4_0-unquantized, 25/25 verified).
MODEL_DIR="${MODEL_DIR:-$WORK_DIR/checkpoints/stage1_merged_bf16}"

EXPORT_DIR="${EXPORT_DIR:-$WORK_DIR/exports/gemma-4-E2B-dochelper-litertlm}"
OUTPUT_NAME="${OUTPUT_NAME:-dochelper-gemma4-e2b-v1.litertlm}"
MODEL_VERSION="${MODEL_VERSION:-1.0.0}"

# Quantization recipe:
#   - dynamic_wi4b32_afp32 : Blockwise (group size 32) 4-bit weights + dynamic
#                            FP32 activations. Exact match for Google's Gemma 4
#                            E2B q4_0 QAT checkpoint and litert-torch's built-in
#                            gemma4 default. (Avoid channelwise dynamic_wi4_afp32,
#                            which litert-torch warns can degrade small LLMs.)
#   - dynamic_wi8_afp32    : 8-bit weights (~2x larger bundle).
QUANT_RECIPE="${QUANT_RECIPE:-dynamic_wi4b32_afp32}"

# Official LiteRT-LM-compatible Jinja template override.
# CRITICAL CAVEAT: Gemma 4's stock HF chat_template.jinja uses Python `.get()` map
# calls that fail in LiteRT-LM's minja template engine (`map has no method named get`).
JINJA_OVERRIDE="${JINJA_OVERRIDE:-litert-community/gemma-4-E2B-it-litert-lm}"

# Optional on-demand mobile vision encoder (requires LiteRT-LM mobile SDK >= 0.11.0).
ENABLE_VISION="${ENABLE_VISION:-0}"

# Optional Converter V2 + meta-device weight streaming (requires tf-nightly).
USE_V2="${USE_V2:-0}"

# Optional MTP drafter bundling from official litert-community Gemma 4 E2B artifact.
BUNDLE_OFFICIAL_MTP="${BUNDLE_OFFICIAL_MTP:-0}"

SKIP_EXPORT="${SKIP_EXPORT:-0}"
RUN_VERIFY="${RUN_VERIFY:-1}"
BACKEND="${BACKEND:-gpu}" # gpu (OpenCL/Metal/WebGPU) or cpu (XNNPACK)

export HF_HOME="${HF_HOME:-$WORK_DIR/hf_cache}"
export HF_HUB_CACHE="${HF_HUB_CACHE:-$WORK_DIR/hf_cache/hub}"

echo "============================================================================="
echo " Gemma 4 E2B -> LiteRT-LM (.litertlm) Export & Verification"
echo "============================================================================="
echo " WORK_DIR        : $WORK_DIR"
echo " MODEL_DIR       : $MODEL_DIR"
echo " EXPORT_DIR      : $EXPORT_DIR"
echo " QUANT_RECIPE    : $QUANT_RECIPE"
echo " JINJA_OVERRIDE  : $JINJA_OVERRIDE"
echo " ENABLE_VISION   : $ENABLE_VISION"
echo " BACKEND         : $BACKEND"
echo "============================================================================="

# -----------------------------------------------------------------------------
# 2. Stage 2b — Export clean QAT-recovered BF16 HF model to .litertlm
# -----------------------------------------------------------------------------
if [[ "$SKIP_EXPORT" != "1" ]]; then
  if ! command -v litert-torch >/dev/null 2>&1; then
    echo "ERROR: 'litert-torch' not found on PATH." >&2
    echo "Install on Linux/WSL2/macOS via:" >&2
    echo "  uv tool install litert-torch-nightly" >&2
    echo "  uv tool install litert-lm" >&2
    exit 1
  fi

  if [[ ! -d "$MODEL_DIR" ]]; then
    echo "ERROR: Input HF checkpoint directory does not exist: $MODEL_DIR" >&2
    exit 1
  fi

  mkdir -p "$EXPORT_DIR"

  EXPORT_CMD=(
    litert-torch export_hf
    "$MODEL_DIR"
    "--output_dir=$EXPORT_DIR"
    "--quantization_recipe=$QUANT_RECIPE"
    "--externalize_embedder=True"
    "--jinja_chat_template_override=$JINJA_OVERRIDE"
    "--sampler_temperature=1.0"
    "--sampler_top_k=64"
    "--sampler_top_p=0.95"
  )

  if [[ "$ENABLE_VISION" == "1" ]]; then
    if [[ ! -f "$MODEL_DIR/preprocessor_config.json" && ! -f "$MODEL_DIR/processor_config.json" ]]; then
      echo "ERROR: ENABLE_VISION=1 requires preprocessor_config.json or processor_config.json in $MODEL_DIR." >&2
      echo "Ensure AutoProcessor.save_pretrained(...) ran during merge." >&2
      exit 1
    fi
    # Bundles the vision projection + image encoder as a separate on-demand section
    # (remains unloaded on mobile until an image input is passed).
    # NOTE: Multi-signature vision encoder requires LiteRT-LM SDK >= 0.11.0 on Android/iOS
    # (DocHelper ships flutter_edge_ai_litertlm 1.22.1 / native LiteRT-LM v0.20.0).
    EXPORT_CMD+=(
      "--task=image_text_to_text"
      "--export_vision_encoder=True"
    )
  else
    # Explicit text_generation keeps audio + vision encoders out of the mobile bundle
    # (otherwise litert-torch's gemma4 extension defaults to task=multimodal_lm).
    EXPORT_CMD+=(
      "--task=text_generation"
    )
  fi

  if [[ "$USE_V2" == "1" ]]; then
    EXPORT_CMD+=(
      "--use_v2=True"
      "--delete_in_memory_params=True"
    )
  fi

  echo "==> Running Stage 2b export:"
  printf '    %q ' "${EXPORT_CMD[@]}"
  echo ""
  "${EXPORT_CMD[@]}"
fi

# Locate exported .litertlm bundle and standardize its release filename
RAW_LITERTLM_FILE="$(find "$EXPORT_DIR" -maxdepth 2 -name '*.litertlm' | head -n 1 || true)"
if [[ -z "$RAW_LITERTLM_FILE" || ! -f "$RAW_LITERTLM_FILE" ]]; then
  echo "ERROR: No .litertlm bundle found under $EXPORT_DIR." >&2
  exit 1
fi
LITERTLM_FILE="$EXPORT_DIR/$OUTPUT_NAME"
if [[ "$RAW_LITERTLM_FILE" != "$LITERTLM_FILE" ]]; then
  mv -f "$RAW_LITERTLM_FILE" "$LITERTLM_FILE"
fi

# Ensure LlmMetadata explicitly sets supports_function_calling=true,
# supports_thinking=true, sampler_params, and fallback prompt_templates
# (litert-torch-nightly's gemma4 metadata_builder omits these flags by default,
# causing LiteRT-LM >= 0.19 to report "Supports Function Call: NO").
if command -v litert-lm >/dev/null 2>&1; then
  if litert-lm describe "$LITERTLM_FILE" 2>&1 | grep -qi "Supports Function Call:.*NO"; then
    echo "==> Patching LlmMetadataProto (supports_function_calling=true, supports_thinking=true, sampler_params)..."
    PATCH_DIR="$EXPORT_DIR/_meta_patch"
    rm -rf "$PATCH_DIR"
    litert-lm unpack "$LITERTLM_FILE" --output-dir "$PATCH_DIR" --allow-overwrite
    LITERT_PY="$(dirname "$(readlink -f "$(command -v litert-torch)")")/python"
    if [[ ! -x "$LITERT_PY" ]]; then
      LITERT_PY="python3"
    fi
    "$LITERT_PY" - "$PATCH_DIR/LlmMetadataProto.pbtext" <<'PY'
import sys
from google.protobuf import text_format
from litert_lm_builder.runtime.proto import llm_metadata_pb2, sampler_params_pb2

p = sys.argv[1]
meta = llm_metadata_pb2.LlmMetadata()
with open(p, "r", encoding="utf-8") as f:
    text_format.Parse(f.read(), meta)
meta.supports_function_calling = True
meta.supports_thinking = True
meta.sampler_params.type = sampler_params_pb2.SamplerParameters.TOP_P
meta.sampler_params.k = 64
meta.sampler_params.p = 0.95
meta.sampler_params.temperature = 1.0
meta.prompt_templates.user.prefix = "<|turn>user\n"
meta.prompt_templates.user.suffix = "<turn|>\n"
meta.prompt_templates.model.prefix = "<|turn>model\n"
meta.prompt_templates.model.suffix = "<turn|>\n"
with open(p, "w", encoding="utf-8") as f:
    f.write(text_format.MessageToString(meta))
PY
    litert-lm pack "$PATCH_DIR/model.toml" --output "$LITERTLM_FILE" --allow-overwrite
    rm -rf "$PATCH_DIR"
  fi
fi

BUNDLE_BYTES="$(wc -c < "$LITERTLM_FILE" | tr -d '[:space:]')"
if command -v sha256sum >/dev/null 2>&1; then
  BUNDLE_SHA256="$(sha256sum "$LITERTLM_FILE" | awk '{print $1}')"
elif command -v shasum >/dev/null 2>&1; then
  BUNDLE_SHA256="$(shasum -a 256 "$LITERTLM_FILE" | awk '{print $1}')"
else
  BUNDLE_SHA256=""
fi
MANIFEST_FILE="$EXPORT_DIR/model_manifest.json"
VISION_BOOL="false"
if [[ "$ENABLE_VISION" == "1" ]]; then
  VISION_BOOL="true"
fi
cat > "$MANIFEST_FILE" <<EOF
{
  "schema": "dochelper.ai.manifest.v1",
  "model_id": "litertlm.dochelper-gemma-4-e2b",
  "name": "DocHelper Gemma 4 E2B",
  "version": "$MODEL_VERSION",
  "filename": "$OUTPUT_NAME",
  "quantization": "INT4 QAT ($QUANT_RECIPE)",
  "context_tokens": 4096,
  "vision_enabled": $VISION_BOOL,
  "size_bytes": $BUNDLE_BYTES,
  "sha256": "$BUNDLE_SHA256",
  "download_url": ""
}
EOF
echo "==> Exported bundle : $LITERTLM_FILE ($(du -h "$LITERTLM_FILE" | awk '{print $1}'), $BUNDLE_BYTES bytes)"
echo "==> SHA-256         : ${BUNDLE_SHA256:-unavailable}"
echo "==> Firebase manifest template written to: $MANIFEST_FILE"

# -----------------------------------------------------------------------------
# 3. Stage 3a — Optional MTP Drafter Inspection / Bundling Note
# -----------------------------------------------------------------------------
# Public Hugging Face Gemma 4 E2B safetensors checkpoints may omit the separate
# 4-layer MTP drafter head. If you inspect the bundle with `litert-lm-builder unpack`
# and need the MTP drafter section (`model_type = "mtp_drafter"` in `model.toml`),
# verify that the drafter weights match your quantized E2B target distribution before
# repacking via `litert-lm-builder toml --path model.toml output --path <out>.litertlm`.
if [[ "$BUNDLE_OFFICIAL_MTP" == "1" ]]; then
  if command -v litert-lm-builder >/dev/null 2>&1; then
    UNPACK_DIR="$EXPORT_DIR/_unpacked_inspect"
    rm -rf "$UNPACK_DIR"
    echo "==> Inspecting .litertlm container sections via litert-lm-builder unpack..."
    litert-lm-builder unpack --input "$LITERTLM_FILE" --output "$UNPACK_DIR"
    if grep -qi "mtp_drafter" "$UNPACK_DIR/model.toml" 2>/dev/null; then
      echo "    MTP drafter section detected inside $LITERTLM_FILE."
    else
      echo "    [WARN] No mtp_drafter section in exported model.toml."
      echo "    To pair an MTP drafter, add an [[models]] entry with model_type = \"mtp_drafter\""
      echo "    pointing to the matching E2B QAT drafter .tflite and repack with:"
      echo "      litert-lm-builder toml --path \"$UNPACK_DIR/model.toml\" output --path \"$EXPORT_DIR/gemma4_e2b_mtp.litertlm\""
    fi
  else
    echo "[INFO] litert-lm-builder not installed; skipping container section inspection."
  fi
fi

# -----------------------------------------------------------------------------
# 4. Stage 3b — Verification Suite using `litert-lm` CLI
# -----------------------------------------------------------------------------
if [[ "$RUN_VERIFY" != "1" ]]; then
  echo "==> Skipping CLI verification (RUN_VERIFY=0)."
  exit 0
fi

if ! command -v litert-lm >/dev/null 2>&1; then
  echo "[WARN] 'litert-lm' CLI not found on PATH. Install via: uv tool install litert-lm" >&2
  exit 0
fi

# Detect which speculative decoding flag spelling this litert-lm CLI version supports.
SPEC_ON_FLAG="--speculative-decoding=on"
SPEC_OFF_FLAG="--speculative-decoding=off"
if litert-lm run --help 2>&1 | grep -q -- "--enable-speculative-decoding"; then
  SPEC_ON_FLAG="--enable-speculative-decoding=true"
  SPEC_OFF_FLAG="--enable-speculative-decoding=false"
fi

# Only enable speculative decoding if the bundle actually carries an MTP drafter
# (litert-lm 0.20+ throws if --speculative-decoding=on is passed without one).
HAS_MTP=0
if litert-lm describe "$LITERTLM_FILE" 2>&1 | grep -qi "mtp"; then
  HAS_MTP=1
fi
CHAT_SPEC_FLAG="$SPEC_OFF_FLAG"
if [[ "$HAS_MTP" == "1" ]]; then
  CHAT_SPEC_FLAG="$SPEC_ON_FLAG"
fi

# Cross-platform RSS memory profiler wrapper
run_with_mem_profile() {
  local label="$1"
  shift
  echo ""
  echo "-----------------------------------------------------------------------------"
  echo " [VERIFY] $label"
  echo "-----------------------------------------------------------------------------"
  if [[ -x "/usr/bin/time" ]]; then
    if [[ "$(uname -s)" == "Darwin" ]]; then
      /usr/bin/time -l "$@" 2>&1 | grep -E "maximum resident set size|prefill|decode|tok/s|^\{" -i || true
    else
      /usr/bin/time -v "$@"
    fi
  else
    "$@"
  fi
}

# 4.1 Prefill/Decode Speed + RAM Benchmark
if litert-lm benchmark --help >/dev/null 2>&1; then
  if [[ "$HAS_MTP" == "1" ]]; then
    run_with_mem_profile "Benchmark (backend=$BACKEND, MTP speculative decoding ON)" \
      litert-lm benchmark "$LITERTLM_FILE" \
        "--backend=$BACKEND" \
        "$SPEC_ON_FLAG"
  fi

  run_with_mem_profile "Benchmark (backend=$BACKEND, speculative decoding OFF — baseline)" \
    litert-lm benchmark "$LITERTLM_FILE" \
      "--backend=$BACKEND" \
      "$SPEC_OFF_FLAG"
else
  run_with_mem_profile "Speed + RAM smoke test (backend=$BACKEND)" \
    litert-lm run "$LITERTLM_FILE" \
      "--backend=$BACKEND" \
      "$CHAT_SPEC_FLAG" \
      --prompt="Summarize in 3 concise bullet points: Sheet Q4_Expenses shows Raw Materials 307500 INR (80.3%), Freight 53500 INR, Utilities 22000 INR, Total 383000 INR (+12.5% MoM)."
fi

# 4.2 Pillar 2 & 4 Verification: Multilingual Summarization & Pure Chatbot
run_with_mem_profile "Pillar 2: Multilingual Summarization (Telugu)" \
  litert-lm run "$LITERTLM_FILE" \
    "--backend=$BACKEND" \
    "$CHAT_SPEC_FLAG" \
    --prompt="ఈ ఎక్సెల్ విభాగాన్ని తెలుగులో 2 బుల్లెట్ పాయింట్లలో సంక్షిప్తంగా చెప్పండి: Vijayawada 545000 (+45000), Visakhapatnam 570000 (-30000), Hyderabad 980000 (+80000)."

run_with_mem_profile "Pillar 4: Pure Multilingual Chatbot (Hindi — should answer naturally without tool call)" \
  litert-lm run "$LITERTLM_FILE" \
    "--backend=$BACKEND" \
    "$CHAT_SPEC_FLAG" \
    --prompt="नमस्ते! Excel में प्रतिशत (percentage) निकालने का फ़ॉर्मूला सरल हिंदी में बताएं।"

# 4.3 Pillar 1 & 3 Verification: Strict JSON Tool Calls for Internet Search & Rust File Create/Edit
# PRODUCTION GUARDRAIL: Disable speculative decoding (`SPEC_OFF_FLAG`) during strict
# schema/grammar-constrained tool calls to avoid grammar mask desync bugs.
run_with_mem_profile "Pillar 1: Internet Search Tool Call (web_search — MTP OFF guardrail)" \
  litert-lm run "$LITERTLM_FILE" \
    "--backend=$BACKEND" \
    "$SPEC_OFF_FLAG" \
    --prompt='You have tool web_search(query: string, max_results: integer). Return ONLY a valid JSON object {"name": "...", "arguments": {...}} with English keys for: "భారతదేశంలో ప్రస్తుతం RBI రెపో రేట్ ఎంత ఉంది? వెబ్‌లో వెతకండి."'

run_with_mem_profile "Pillar 3: Rust File Create/Edit Tool Call (sheet_edit — MTP OFF guardrail)" \
  litert-lm run "$LITERTLM_FILE" \
    "--backend=$BACKEND" \
    "$SPEC_OFF_FLAG" \
    --prompt='You have tool sheet_edit(action: "create"|"set_cells"|"export_pdf", name: string, output_name: string, cells: [{"ref": string, "value": string}]). Return ONLY a valid JSON object {"name": "...", "arguments": {...}} for: "Create a new Excel file Monthly_Nov with A1=Item, B1=Cost, A2=Rent, B2=15000, A3=Total, B3==SUM(B2:B2)."'

echo ""
echo "==> Export & verification suite complete."
echo "    Bundle ready for Android (OpenCL GPU / XNNPACK CPU) & iOS (Metal): $LITERTLM_FILE"
