# Gemma 4 E2B — Winning On-Device Mobile AI Pipeline (`A:\gemma4_e2b`)

Streamlined, empirically verified (**25/25 checks passing**) PyTorch + Hugging Face + LiteRT-LM pipeline for **`google/gemma-4-E2B-it-qat-q4_0-unquantized`** targeting Android (OpenCL GPU / XNNPACK CPU) and iOS (Metal).

For complete architecture notes, verified benchmark metrics, empirical decisions (why 1-epoch + 50% HF replay won and why `Int8DynAct` QAT was dropped), and mobile runtime guardrails, see [docs/GEMMA4_E2B_ML_PIPELINE.md](../../docs/GEMMA4_E2B_ML_PIPELINE.md).

## Winning Process (No Unnecessary Steps)
1. **Base:** Start from Google's official `google/gemma-4-E2B-it-qat-q4_0-unquantized` (already QAT-adapted for `q4_0` / `dynamic_wi4_afp32`).
2. **Data (`prepare_e2b_assets.py`):** ~50% real HF replay (`CohereLabs/aya_dataset` + `HuggingFaceTB/smoltalk` + `rajpurkar/squad_v2`) + ~50% DocHelper's 11 Rust/web tools (`lib/ai/doc_tools.dart` 1-to-1, covering **create & modify** of Word, Excel, PowerPoint, brand-new PDFs, TXT/MD/JSON/CSV/YAML/HTML, and ZIP).
3. **Train & Merge (`train_bf16_lora.py`):** **1.0 clean epoch** of Full BF16 LoRA (`r=32, α=64`, `lr=1e-4`, assistant-only loss masking, `sdpa`, `adamw_8bit`, 3-GPU dynamic `max_memory` = `34.5 GiB`, zero CPU spill) → `merge_and_unload()` → `A:\gemma4_e2b\checkpoints\stage1_merged_bf16`.
4. **Verify & Export (`eval_checkpoints.py` + `export_litertlm.sh`):** 25-check knowledge + all-11-function eval → `litert-torch export_hf` (`--externalize_embedder`, `--jinja_chat_template_override=litert-community/gemma-4-E2B-it-litert-lm`, `--quantization_recipe=dynamic_wi4_afp32`, optional `--task=image_text_to_text --export_vision_encoder`) → `litert-lm` CLI verification.

## Quickstart

```powershell
# Full end-to-end winning run on A:\gemma4_e2b
$env:HF_TOKEN = "<your_hf_token>"
powershell -ExecutionPolicy Bypass -File ml\gemma4_e2b\run_end_to_end.ps1 -EnableVision
```

**Export `stage1_merged_bf16` to `.litertlm` (WSL2 Linux or macOS):**
```bash
uv tool install litert-torch-nightly
uv tool install litert-lm

ENABLE_VISION=1 bash ml/gemma4_e2b/export_litertlm.sh
```

## Mobile Runtime Guardrail (MTP Speculative Decoding vs. Constrained Decoding)
Disable MTP speculative decoding whenever strict JSON / `ResponseFormat` or tool-calling grammar masks are active (combining them can trigger `compute_mask() called after stop`), and never pass both a custom `ResponseFormat` and native tool constraints in the same `ConversationConfig`.

## Known `litert-torch` / `litert-lm` Version Caveats
1. **`minja` Chat Template:** Always pass `--jinja_chat_template_override=litert-community/gemma-4-E2B-it-litert-lm` (Gemma 4's stock HF template uses `.get()`, which fails in `minja`).
2. **Vision Encoder (`ENABLE_VISION=1`):** Emits a 3-signature vision graph requiring **LiteRT-LM SDK ≥ 0.11.0** and `preprocessor_config.json` in the checkpoint (saved automatically).
3. **iOS 2 GiB mmap Ceiling:** Always keep `--externalize_embedder`.
4. **Gemma 4 Audio Tower (`transformers 5.x`):** `gpu_env.py` applies `"sdpa"` to `text_config`/`vision_config` and `"eager"` to the frozen `audio_config`.
