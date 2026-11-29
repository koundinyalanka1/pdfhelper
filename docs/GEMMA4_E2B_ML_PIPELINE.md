# DocHelper On-Device AI — Gemma 4 E2B ML Pipeline

Complete reference for the PyTorch + Hugging Face + LiteRT-LM training, evaluation, and mobile export pipeline in [`ml/gemma4_e2b/`](../ml/gemma4_e2b/), built to produce a multilingual on-device office agent wired 1-to-1 to DocHelper's native Rust engines (`PDF`, `Word`, `Excel`, `PowerPoint`, `Text/MD/JSON`, `Archive`) and web search tools.

---

## 1. Architecture & Target Model

- **Base checkpoint:** `google/gemma-4-E2B-it-qat-q4_0-unquantized` (Apache 2.0, ungated).
  - Pre-adapted by Google via Quantization-Aware Training for 4-bit weight quantization (`q4_0` / `dynamic_wi4_afp32`).
  - Preserves Gemma 4's native 262K SentencePiece multilingual vocabulary (140+ languages) and native tool-calling delimiters (`<|turn>model\n` … `<turn|>`, `<|tool_call>call:...<tool_call|>`).
  - Measured BF16 module breakdown (**`9.507 GiB` total**):
    - `model.language_model.embed_tokens_per_layer`: `4.375 GiB` (frozen)
    - `model.language_model.layers` (35 layers, 205 attn/MLP + 71 PLE linears): `3.471 GiB`
    - `model.language_model.embed_tokens` (tied with `lm_head`): `0.750 GiB` (frozen)
    - `model.audio_tower.layers`: `0.563 GiB` (frozen)
    - `model.vision_tower`: `0.311 GiB` (frozen; preserved untouched for optional on-demand `--export_vision_encoder`)
    - Projection/norm misc: `0.037 GiB`
- **Target mobile runtime:** Google **LiteRT-LM** (`.litertlm` bundle) running on Android (OpenCL GPU / XNNPACK CPU) and iOS (Metal).

---

## 2. Workstation Hardware & Strict Multi-GPU Memory Policy

Implemented in [`ml/gemma4_e2b/gpu_env.py`](../ml/gemma4_e2b/gpu_env.py). `configure_cuda_environment()` **must** be called before importing `torch`, `transformers`, `accelerate`, or `bitsandbytes`.

- **Deterministic PCI enumeration:** `CUDA_DEVICE_ORDER=PCI_BUS_ID`
- **Allocator & PCIe safety:** `PYTORCH_CUDA_ALLOC_CONF=expandable_segments:True`, `TOKENIZERS_PARALLELISM=false`, `NCCL_P2P_DISABLE=1`, `NCCL_IB_DISABLE=1`.
- **Dynamic `max_memory` assignment via `torch.cuda.get_device_name(i)`** (independent of PCIe slot order):

| GPU | VRAM | Role | Strict Cap |
| --- | --- | --- | --- |
| NVIDIA GeForce RTX 5060 Ti (`sm_120`, Blackwell) | 16 GB | Headless compute | `"14.5GiB"` |
| NVIDIA GeForce RTX 3080 / 3080 Ti (`sm_86`, Ampere) | 12 GB | Active display + compute (~2.5 GiB display headroom) | `"9.5GiB"` |
| NVIDIA GeForce RTX 3060 (`sm_86`, Ampere) | 12 GB | Headless compute | `"10.5GiB"` |
| **Total Capped Budget** | **40 GB** | **Zero CPU/RAM spill** | **`34.5 GiB`** |

- **Zero CPU spill enforcement:** `"cpu"` and `"disk"` are omitted from `max_memory`, `llm_int8_enable_fp32_cpu_offload` is never enabled, and `assert_no_cpu_offload(model)` raises immediately if `hf_device_map` places any module off CUDA.
- **Precision & efficiency:** Full **BF16** weights + LoRA (`r=32`, `lora_alpha=64`, `lora_dropout=0.05`) on the **205** language-model attention & MLP linear projections (`q_proj, k_proj, v_proj, o_proj, gate_proj, up_proj, down_proj`), `device_map="auto"`, `gradient_checkpointing=True` (`use_reentrant=False`), `optim="adamw_8bit"`, and PyTorch native `sdpa` on `text_config` & `vision_config` (while keeping the frozen `audio_config` on `eager` because `Gemma4AudioModel._supports_sdpa == False` in `transformers 5.x`).

---

## 3. Storage Layout (`A:\gemma4_e2b`)

All large artifacts stay on the `A:\` drive (Windows default `A:\gemma4_e2b`, WSL2 default `/mnt/a/gemma4_e2b`, overridable via `--work-dir` or `GEMMA4_E2B_DIR`):

```text
A:\gemma4_e2b\
├── .venv\                                    # Python 3.12 + CUDA 12.8 PyTorch + HF stack
├── hf_cache\                                 # HF_HOME & HF_HUB_CACHE
├── uv_cache\                                 # uv download cache
├── models\
│   └── gemma-4-E2B-it-qat-q4_0-unquantized\  # Base BF16 QAT checkpoint
├── data\
│   ├── train.jsonl                           # Knowledge-preserving 4-pillar training set
│   └── val.jsonl                             # Stratified validation set
├── checkpoints\
│   ├── stage1_bf16_lora\                     # Trained BF16 LoRA adapter (48.3M params, 0.94%)
│   └── stage1_merged_bf16\                   # Winning standalone merged BF16 safetensors
├── exports\
│   └── gemma-4-E2B-dochelper-litertlm\       # Exported .litertlm mobile bundle
└── logs\                                     # Timestamped PowerShell transcripts
```

---

## 4. Dataset Design (Knowledge-Preserving 50/50 Mix)

Built by [`ml/gemma4_e2b/prepare_e2b_assets.py`](../ml/gemma4_e2b/prepare_e2b_assets.py). Every tool name, parameter, enum, and `SYSTEM_PROMPT` mirrors [`lib/ai/doc_tools.dart`](../lib/ai/doc_tools.dart) **1-to-1** (enforced by [`test_pipeline_unit.py`](../ml/gemma4_e2b/test_pipeline_unit.py)).

### Part A — Real Hugging Face Replay (~50%, prevents catastrophic forgetting)
Streamed via Parquet using `HF_TOKEN` (set in shell environment, never committed):
- **`CohereLabs/aya_dataset`** (~1,444 samples): Human-written multilingual conversations across Telugu, Hindi, Tamil, Kannada, Marathi, Spanish, French, German, Arabic, Japanese, Portuguese, English, etc. (25% carry all 11 tool definitions with zero tool calls so tools don't misfire on normal chat).
- **`HuggingFaceTB/smoltalk`** (~1,216 samples): Natural English chat, reasoning, and real document summarization (`everyday-conversations` + `smol-summarize`).
- **`rajpurkar/squad_v2`** (~608 samples): 50% grounded answers + 50% unanswerable abstentions to curb hallucinations over retrieved document chunks.
- **`Salesforce/xlam-function-calling-60k`** (optional, skipped cleanly if gated terms aren't accepted): Out-of-distribution JSON function calling.

### Part B — DocHelper 4-Pillar Native Rust & Web Tools (3,600 samples)
1. **Internet Search (20%):** `web_search`, `fetch_webpage`, `web_search → fetch_webpage`, `web_search → word_edit(create)` / `export_pdf`, and graceful refusal when the Web Search toggle is off.
2. **Rust Document Summarization & Grounded Q&A (22%):** `list_files → read_document` (PDF, Word, Excel/ODS/CSV, PowerPoint/ODP, Text/MD/JSON, ZIP/TAR), `search_document` Q&A, chunk summaries, and missing-fact abstention.
3. **Create & Modify ALL File Types via Rust (54% — all 6 edit engines & all 39 action enums):**
   - `word_edit`: `create`, `replace_all`, `read_document → set_paragraph`, `append_paragraph`, `delete_block`, `insert_table`, `export_pdf`
   - `sheet_edit`: `create` (with `=SUM`, `=AVERAGE`, GST/tax formulas), `set_cells`, `insert_rows`, `delete_rows`, `insert_cols`, `delete_cols`, `add_sheet`, `rename_sheet`, `export_pdf`
   - `slide_edit`: `create` (multi-slide decks + notes), `read_document → set_shape_text`, `add_text_box`, `add_slide`, `delete_slide`, `move_slide`, `set_notes`, `export_pdf`
   - `text_edit`: `create` (`.txt`, `.md`, `.json`, `.csv`, `.yaml`, `.html`), `replace_all`, `set_text`, `append`, `format_json`
   - `pdf_edit`: `merge`, `extract_pages`, `delete_pages`, `rotate_pages`, `reorder_pages`, `compress`, `set_metadata`, `protect`, plus **2-step brand-new PDF creation** (`word_edit`/`sheet_edit`/`slide_edit` `create → export_pdf`)
   - `archive_edit`: `extract_all`, `create_zip`, and `list_files → create_zip`
4. **Multilingual DocHelper Chat Seeds (4%):** 12-language greeting/capability turns complementing Aya + SmolTalk.

### Assistant-Only Loss Masking
Because the 11 tool JSON schemas occupy ~1,200 static tokens per prompt, [`train_bf16_lora.py`](../ml/gemma4_e2b/train_bf16_lora.py) auto-detects Gemma 4's turn markers (`<|turn>model\n` = `[105, 4368, 107]`, `<turn|>` = `[106]`) and sets `labels = -100` on all system, tool-declaration, user, and tool-output tokens (~11% active assistant tokens receive 100% of gradient signal).

---

## 5. Winning Pipeline Scripts & End-to-End Commands

| Script | Purpose |
| --- | --- |
| [`ml/gemma4_e2b/run_end_to_end.ps1`](../ml/gemma4_e2b/run_end_to_end.ps1) | Single resumable orchestrator with Windows sleep guard (`SetThreadExecutionState`), transcript logging, preflight unit tests, Stages 0–3a, and automatic WSL2 handoff for Stage 3b. |
| [`ml/gemma4_e2b/setup_env.ps1`](../ml/gemma4_e2b/setup_env.ps1) | Creates `A:\gemma4_e2b\.venv` (Python 3.12, CUDA 12.8 PyTorch + HF stack, verifies `+cu` wheel & 3-GPU topology). |
| [`ml/gemma4_e2b/gpu_env.py`](../ml/gemma4_e2b/gpu_env.py) | Shared pre-torch CUDA setup, dynamic 3-GPU `max_memory`, no-CPU-spill assertion, and BF16 SDPA loader. |
| [`ml/gemma4_e2b/prepare_e2b_assets.py`](../ml/gemma4_e2b/prepare_e2b_assets.py) | Downloads base E2B QAT checkpoint & builds the 50/50 HF-replay + DocHelper dataset on `A:\gemma4_e2b`. |
| [`ml/gemma4_e2b/train_bf16_lora.py`](../ml/gemma4_e2b/train_bf16_lora.py) | 1-epoch full BF16 LoRA SFT (`r=32, α=64`, `lr=1e-4`, `eff_batch=8`, `max_length=2560`) + `merge_and_unload()` → `stage1_merged_bf16`. |
| [`ml/gemma4_e2b/eval_checkpoints.py`](../ml/gemma4_e2b/eval_checkpoints.py) | 25-check live evaluation covering general knowledge, multilingual chat, and all 11 app functions + multi-turn flows. |
| [`ml/gemma4_e2b/export_litertlm.sh`](../ml/gemma4_e2b/export_litertlm.sh) | Exports `stage1_merged_bf16` to `.litertlm` via `litert-torch export_hf` and runs `litert-lm` CLI verification. |
| [`ml/gemma4_e2b/test_pipeline_unit.py`](../ml/gemma4_e2b/test_pipeline_unit.py) | Fast offline unit tests (GPU mapping, 1-to-1 `doc_tools.dart` parity, all 39 actions, HF normalizers, assistant masking). |

### Full Run Command (Windows PowerShell)
```powershell
$env:HF_TOKEN = "<your_hf_token>"
powershell -ExecutionPolicy Bypass -File ml\gemma4_e2b\run_end_to_end.ps1 -WorkDir A:\gemma4_e2b -EnableVision
```

### LiteRT-LM Export & Verification Command (WSL2 Linux or macOS)
```bash
uv tool install litert-torch-nightly
uv tool install litert-lm

# Standard text + all 11 Rust/web tools (smaller bundle, broadest SDK compatibility):
bash ml/gemma4_e2b/export_litertlm.sh

# With on-demand mobile vision encoder (requires LiteRT-LM SDK >= 0.11.0):
ENABLE_VISION=1 bash ml/gemma4_e2b/export_litertlm.sh
```

---

## 6. Verified Run Results & Empirical Decisions (2026-11-29)

### Winning Run (`A:\gemma4_e2b\checkpoints\stage1_merged_bf16`)
- **Dataset:** `6,322` train / `546` val (`3,268` HF replay: Aya + SmolTalk + SQuAD v2; `3,600` DocHelper 4-pillar).
- **Stage 1 BF16 LoRA SFT (1.0 epoch):** `791/791` steps in **5h 07m** (`23.3 s/step`), `48,316,416` trainable params (`0.9377%`), zero OOM, zero CPU spill.
  - Loss progression: `1.525` → `0.42–0.55` (`train_loss = 0.6025`).
  - Final validation: **`eval_loss = 0.5237`**, **`eval_mean_token_accuracy = 87.58%`**.
- **Live 25-Check Evaluation (`eval_checkpoints.py`):** **25 / 25 passed** across:
  - World knowledge & math (Rayleigh scattering, `180 / 2.5 = 72 km/h`, Telugu solar eclipse),
  - Pure multilingual chat with all 11 tools declared (Hindi/Telugu, zero spurious tool calls),
  - All 11 DocHelper app functions (`web_search` from Telugu prompt, `fetch_webpage`, `list_files`, `read_document`, `search_document`, `word_edit` create + Step-2 `export_pdf`, `sheet_edit` create + `set_cells`, `slide_edit` create, `text_edit` create valid JSON + `format_json`, `pdf_edit` merge + compress, `archive_edit` create_zip + extract_all),
  - Multi-turn Telugu grounded answers after `web_search` and Rust `read_document` PDF summary.

### Why Two Earlier Experiments Were Dropped
1. **3 epochs on synthetic-only data (dropped):** Hit `eval_loss = 0.005` / `99.7%` token accuracy by Epoch 2 — pure template memorization with risk of narrowing open-domain chat. Switching to **1.0 epoch with ~50% real HF replay** eliminated memorization while keeping 25/25 function accuracy.
2. **Post-merge `torchao` `Int8DynActInt4WeightQATQuantizer` recovery (dropped):** Tested both on all 276 LM linears and strictly on the 205 attn/MLP linears (excluding all 71 sensitive PLE gates). In both cases, INT8 dynamic activation clipping mismatched Gemma 4's `q4_0` / `dynamic_wi4_afp32` (`W4 / afp32`) distribution—doubling loss (`0.52 → 0.96`), spiking `grad_norm` to `20–80`, and introducing Telugu repetition loops and broken `text_edit` JSON arguments. Because `stage1_merged_bf16` already starts from Google's `q4_0` QAT checkpoint with only a 0.94% 1-epoch LoRA delta, exporting `stage1_merged_bf16` directly produced strictly superior quality and was adopted as the winning process.

---

## 7. LiteRT-LM Export, MTP Speculative Decoding & Version Caveats

### Mobile Runtime Guardrail: MTP Speculative Decoding vs. Constrained Decoding
Gemma 4's bundled Multi-Token Prediction (MTP) drafter shares the local KV cache on the same mobile backend (GPU/CPU) for up to ~2.2× decode speedup. However:
1. Combining MTP speculative decoding with strict grammar/JSON masks (`ResponseFormat` / LLGuidance / tool schema masks) can trigger logit-mask desync crashes (`compute_mask() called after stop`) or invalid JSON in some LiteRT-LM SDK versions.
2. LiteRT-LM `ConversationConfig` treats native tool-calling constrained decoding and custom `ResponseFormat` grammars as mutually exclusive.

**Rule for Android (Kotlin) & iOS (Swift) integration:** Disable speculative decoding whenever `ResponseFormat` or tool-calling constraints are active, and never pass both a custom `ResponseFormat` and native tool constraints in the same conversation.

### Known Tooling & Version Caveats
| Area | Caveat & Required Flag/Workaround |
| --- | --- |
| **`minja` Chat Template Parser** | Gemma 4's stock HF `chat_template.jinja` uses Python `.get()` map calls that crash LiteRT-LM's `minja` engine (`map has no method named get`). Always pass `--jinja_chat_template_override=litert-community/gemma-4-E2B-it-litert-lm`. |
| **On-Demand Vision Encoder** | `--task=image_text_to_text --export_vision_encoder` requires `preprocessor_config.json` in the checkpoint (saved via `AutoProcessor.save_pretrained`) and emits a 3-signature vision graph requiring **LiteRT-LM SDK ≥ 0.11.0** (older builds fail with `The Vision Encoder model must have exactly one signature but got 3`). |
| **iOS 2 GiB mmap Limit** | Always pass `--externalize_embedder` to memory-map the 262K embedding table outside the main FlatBuffer section and lower active mobile unified RAM. |
| **`transformers 5.x` Gemma 4 Audio SDPA** | `Gemma4AudioModel` has `_supports_sdpa = False`. `gpu_env.py` configures `{"text_config": "sdpa", "vision_config": "sdpa", "audio_config": "eager"}`. |
| **`transformers 5.x` `SFTConfig`** | `warmup_ratio` is removed; `train_bf16_lora.py` computes integer `warmup_steps` explicitly and passes `dataset_kwargs={"skip_prepare_dataset": True}` for pre-tokenized assistant-masked datasets. |
| **Windows `uv` CUDA Torch Safety** | `setup_env.ps1` passes `--extra-index-url https://download.pytorch.org/whl/cu128 --index-strategy unsafe-best-match` so PyPI never overwrites `torch+cu128` with a CPU wheel. |
| **`litert-lm` CLI Speculative Flag** | `export_litertlm.sh` auto-detects `--speculative-decoding=on|off` vs. `--enable-speculative-decoding=true|false` via `litert-lm run --help`. |
| **MTP Drafter in Custom Exports** | Public HF safetensors may omit separate 4-layer MTP drafter heads; inspect exported bundles with `BUNDLE_OFFICIAL_MTP=1 bash ml/gemma4_e2b/export_litertlm.sh` (`litert-lm-builder unpack` / `model.toml`). |
| **`transformers 5.x` Processor Config** | `stage1_merged_bf16` writes `processor_config.json` (not `preprocessor_config.json`); `export_litertlm.sh` accepts either when `ENABLE_VISION=1`. |

---

## 8. DocHelper Flutter Integration & Firebase Storage Hosting

DocHelper ships `flutter_edge_ai: ^2.8.0` and `flutter_edge_ai_litertlm: ^1.22.1`, which pins `litertlm_dart: 0.20.0+3` (**native LiteRT-LM `v0.20.0`** via `dart:ffi` on Android, iOS, macOS, Windows, and Linux — well above the `0.11.0` vision threshold).

### App Architecture
- [`lib/ai/ai_model_catalog.dart`](../lib/ai/ai_model_catalog.dart): Central Firebase Storage config (`DocHelperAiCatalog`) supporting both a remote `model_manifest.json` (for OTA model updates without an app release) and a direct Firebase Storage HTTPS URL, plus `--dart-define` overrides (`DOCHELPER_AI_MANIFEST_URL`, `DOCHELPER_AI_MODEL_URL`, `DOCHELPER_AI_MODEL_SIZE_BYTES`, `DOCHELPER_AI_MODEL_SHA256`).
- [`lib/ai/sha256_file.dart`](../lib/ai/sha256_file.dart): Pure-Dart streaming FIPS 180-4 SHA-256 verifier running in `Isolate.run` so multi-GB checksum checks never block the UI.
- [`lib/ai/litert_ai_model.dart`](../lib/ai/litert_ai_model.dart): `LiteRtGemmaRuntime` & `LiteRtGemmaModel` — pre-validates `.litertlm` headers natively via `readLiteRtLmBundleInfo` (`isComplete`, text section check), downloads via `flutter_edge_ai`'s resumable `fromNetwork(..., filename: ...)` with `CancelToken` + SHA-256 verification, disables MTP speculative decoding (`enableSpeculativeDecoding: false`) for deterministic tool calling, keeps uniform decoding temperature (`0.3`), and frees storage via `FlutterEdgeAi.uninstallModel` on delete.
- [`lib/ai/model_store.dart`](../lib/ai/model_store.dart): Manages downloaded Firebase/URL models, stock Hugging Face catalog fallback, and chunked async `.part` → rename local `.litertlm` imports with progress.
- [`lib/ai/ai_service.dart`](../lib/ai/ai_service.dart) & [`lib/ai/doc_tools.dart`](../lib/ai/doc_tools.dart): Context-budgeted summarization for 4K KV caches, tightened `read_document` (`4000` default / `8000` cap) and `fetch_webpage` (`3000` default / `6000` cap), and `savedPath` propagation on `AiToolRecord`.
- [`lib/screens/ai_models_screen.dart`](../lib/screens/ai_models_screen.dart) & [`lib/screens/ai_screen.dart`](../lib/screens/ai_screen.dart): Featured **DocHelper Gemma 4 E2B** card (Firebase download / update / cancel, local `.litertlm` import, and direct URL download dialog for testing), plus tappable green tool pills in chat that open newly created/edited files straight in DocHelper's native Rust viewer/editor.

### Exporting `.litertlm` (`litert-torch` requires Linux/WSL2 or macOS)
1. **Option A — WSL2 Ubuntu on this Windows PC** (reads `A:\gemma4_e2b` directly at `/mnt/a/gemma4_e2b`):
   ```powershell
   wsl --install -d Ubuntu   # run once in Administrator PowerShell, then reboot
   ```
   Inside Ubuntu:
   ```bash
   curl -LsSf https://astral.sh/uv/install.sh | sh
   uv tool install litert-torch-nightly
   uv tool install litert-lm
   bash /mnt/w/flutter_projects/pdfhelper/ml/gemma4_e2b/export_litertlm.sh
   # Optional on-demand vision encoder (supported by native LiteRT-LM v0.20.0):
   # ENABLE_VISION=1 bash /mnt/w/flutter_projects/pdfhelper/ml/gemma4_e2b/export_litertlm.sh
   ```
2. **Option B — MacBook M4 Pro:** Copy `A:\gemma4_e2b\checkpoints\stage1_merged_bf16` (~9.5 GiB) to `~/stage1_merged_bf16`, install `litert-torch-nightly` and `litert-lm`, then run:
   ```bash
   MODEL_DIR=~/stage1_merged_bf16 EXPORT_DIR=~/dochelper_litertlm \
     bash ml/gemma4_e2b/export_litertlm.sh
   ```

The script outputs:
- `dochelper-gemma4-e2b-v1.litertlm` (standardized release filename)
- `model_manifest.json` (pre-filled with exact `size_bytes` and `sha256`)

### Verified Export Artifact (2026-11-29)
Exported on WSL2 Ubuntu (`litert-torch-nightly 0.11.0.dev20261128`, `litert-lm 0.20.0`, real ext4 `/var/tmp` staging to avoid Ubuntu's `/tmp` `tmpfs` RAM-disk limit and WSL2 `/mnt/a` 9p `mmap` stalling):
- **File:** `A:\gemma4_e2b\exports\gemma-4-E2B-dochelper-litertlm\dochelper-gemma4-e2b-v1.litertlm`
- **Manifest:** `A:\gemma4_e2b\exports\gemma-4-E2B-dochelper-litertlm\model_manifest.json`
- **Quantization:** `dynamic_wi4b32_afp32` (blockwise group-32 INT4 weights + FP32 activations, 7.1× smaller than FP32)
- **Size:** `2,643,034,112` bytes (`2.46 GiB`)
- **SHA-256:** `02fea60b08a3f73b8322d13f4e32a87ea0fbb2482113708d21b215bc4f2fb306`
- **Capabilities (`litert-lm describe`):** `Supports Function Call: YES`, `Supports Thinking: YES`, `Max Context Tokens: 4096`, `Is Dynamic Context: YES`, `Text Backends: CPU GPU`, `Sampler Temp: 1.00 / Top K: 64 / Top P: 0.95`, `Min Runtime Version: 0.19.0`.
- **Live Native Verification (`litert_lm.Engine` 0.20.0 CPU + Flutter `readLiteRtLmBundleInfo`):**
  - Load time: **7.15 s**; Peak RSS: **`2,051.1 MiB` (~2.0 GiB)**
  - Pure multilingual Hindi chat, Telugu world knowledge, and English math: clean answers, 0 spurious tool calls.
  - Native tool calling: Telugu → `web_search` → Telugu grounded reply, Telugu `read_document` → bulleted summary, `sheet_edit(create)`, `word_edit(create)`, and `text_edit(create)` valid JSON all executed cleanly via LiteRT-LM's native `<|tool_call>` parser.
  - DocHelper's `LiteRtGemmaRuntime.validateBundleFile` + `Sha256Digest.hashFile` verified the real 2.64 GB bundle byte-for-byte against `model_manifest.json`.

### Live Firebase Storage Distribution (`gs://pdfhelper.firebasestorage.app/ai_models`)
Both files are uploaded and verified live (`HTTP 200 OK`, `Accept-Ranges: bytes`, exact `Content-Length: 2643034112`) and wired into [`lib/ai/ai_model_catalog.dart`](../lib/ai/ai_model_catalog.dart):
- **Manifest URL (`_defaultManifestUrl`):** `https://firebasestorage.googleapis.com/v0/b/pdfhelper.firebasestorage.app/o/ai_models%2Fmodel_manifest.json?alt=media`
- **Model URL (`_defaultDirectDownloadUrl`):** `https://firebasestorage.googleapis.com/v0/b/pdfhelper.firebasestorage.app/o/ai_models%2Fdochelper-gemma4-e2b-v1.litertlm?alt=media`
- When `model_manifest.json` leaves `download_url` empty, `DocHelperAiCatalog.deriveFirebaseSiblingUrl` automatically resolves `<filename>` inside the same `ai_models/` Firebase Storage folder — so future v2 releases only need uploading the new `.litertlm` and `model_manifest.json` from `export_litertlm.sh` with zero manual edits and no app store release.

Recommended Firebase Storage rules (read-only on `ai_models/{file}`):
```text
rules_version = '2';
service firebase.storage {
  match /b/{bucket}/o {
    match /ai_models/{file} {
      allow read: if true;
      allow write: if false;
    }
    match /{allPaths=**} {
      allow read, write: if false;
    }
  }
}
```
