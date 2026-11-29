#!/usr/bin/env python3
"""Stage 1: Full BF16 LoRA Supervised Fine-Tuning (SFT) for Gemma 4 E2B.

Key guarantees:
  - Starts from Google's unquantized QAT checkpoint:
      `google/gemma-4-E2B-it-qat-q4_0-unquantized` (stored on A:\\gemma4_e2b)
  - Sets `CUDA_DEVICE_ORDER=PCI_BUS_ID` and `PYTORCH_CUDA_ALLOC_CONF=expandable_segments:True`
    BEFORE importing `torch`.
  - Dynamically maps `max_memory` via `torch.cuda.get_device_name(i)`:
      RTX 5060 Ti -> "14.5GiB", RTX 3080 / 3080 Ti -> "9.5GiB", RTX 3060 -> "10.5GiB".
  - Strict zero CPU spill: omits `"cpu"` from `max_memory`, never enables
    `llm_int8_enable_fp32_cpu_offload`, and asserts `hf_device_map` is 100% CUDA.
  - Full BF16 weights + LoRA (`r=32`, `lora_alpha=64`) on all 7 language-model linear
    projections (`q_proj, k_proj, v_proj, o_proj, gate_proj, up_proj, down_proj`).
  - Assistant-turn-only loss masking (`labels = -100` on system prompt, 11-tool JSON
    declarations, user prompts, and tool results; active loss ONLY on Gemma 4's
    `<|turn>model\\n...<turn|>` turns) so 100% of gradient capacity burns tool calls,
    Rust file creation/editing, summaries, and multilingual replies into weights.
  - `device_map="auto"`, `gradient_checkpointing=True`, `attn_implementation="sdpa"`,
    and `optim="adamw_8bit"`.
  - Optionally merges LoRA adapters cleanly (`model.merge_and_unload()`) into standalone
    BF16 Hugging Face safetensors.
"""

from __future__ import annotations

import argparse
import gc
import json
import sys
from pathlib import Path
from typing import Any

# ---------------------------------------------------------------------------
# CRITICAL: Configure CUDA_DEVICE_ORDER & PYTORCH_CUDA_ALLOC_CONF BEFORE torch
# ---------------------------------------------------------------------------
from gpu_env import (
    BASE_MODEL_ID,
    build_max_memory_map,
    collect_lm_linear_targets,
    configure_cuda_environment,
    default_work_dir,
    load_gemma4_e2b_bf16,
    load_processor_and_tokenizer,
    print_gpu_topology,
)


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--work-dir",
        type=Path,
        default=default_work_dir(),
        help="Root directory on A: drive (default: A:\\gemma4_e2b).",
    )
    parser.add_argument(
        "--model-path",
        type=str,
        default=None,
        help=(
            "Local path or HF model ID. Defaults to "
            "<work-dir>/models/gemma-4-E2B-it-qat-q4_0-unquantized if downloaded, "
            f"else '{BASE_MODEL_ID}'."
        ),
    )
    parser.add_argument("--train-file", type=Path, default=None)
    parser.add_argument("--val-file", type=Path, default=None)
    parser.add_argument("--output-dir", type=Path, default=None)
    parser.add_argument("--merged-output-dir", type=Path, default=None)

    # LoRA & optimization hyperparameters (Stage 1 spec — 1.0 epoch default preserves base knowledge)
    parser.add_argument("--lora-r", type=int, default=32)
    parser.add_argument("--lora-alpha", type=int, default=64)
    parser.add_argument("--lora-dropout", type=float, default=0.05)
    parser.add_argument("--epochs", type=float, default=1.0)
    parser.add_argument("--max-steps", type=int, default=-1)
    parser.add_argument("--batch-size", type=int, default=1)
    parser.add_argument("--grad-accum", type=int, default=8)
    parser.add_argument("--lr", type=float, default=1e-4)
    parser.add_argument("--warmup-ratio", type=float, default=0.05)
    parser.add_argument("--max-length", type=int, default=2560)
    parser.add_argument("--seed", type=int, default=42)
    parser.add_argument(
        "--no-assistant-only-loss",
        action="store_true",
        help="Compute loss over all tokens instead of masking system/user/tool-response tokens.",
    )
    parser.add_argument(
        "--merge",
        action="store_true",
        help="Also run `model.merge_and_unload()` to export standalone BF16 safetensors.",
    )
    return parser.parse_args()


def load_jsonl_rows(path: Path) -> list[dict]:
    rows: list[dict] = []
    with path.open("r", encoding="utf-8") as fh:
        for line_no, raw in enumerate(fh, start=1):
            raw = raw.strip()
            if not raw:
                continue
            record = json.loads(raw)
            if "messages" not in record:
                raise ValueError(f"{path}:{line_no} missing required 'messages' field.")
            rows.append(record)
    if not rows:
        raise ValueError(f"Dataset file {path} is empty.")
    return rows


def render_chat_dataset(rows: list[dict], tokenizer) -> list[dict]:
    """Render conversational + tool-calling records with Gemma 4's native chat template."""
    rendered: list[dict] = []
    for row in rows:
        text = tokenizer.apply_chat_template(
            row["messages"],
            tools=row.get("tools") or None,
            tokenize=False,
            add_generation_prompt=False,
        )
        rendered.append({"text": text})
    return rendered


def find_assistant_token_spans(
    token_ids: list[int],
    model_start_ids: list[int],
    turn_end_ids: list[int],
) -> list[tuple[int, int]]:
    """Find inclusive-start / exclusive-end token spans of every assistant (`model`) turn.

    The returned spans cover the assistant payload PLUS its closing `<turn|>` stop
    token(s), while excluding the `<|turn>model\\n` header prefix so loss is
    computed purely on what the model must generate (tool calls & final replies).
    """
    spans: list[tuple[int, int]] = []
    n = len(token_ids)
    start_len = len(model_start_ids)
    end_len = len(turn_end_ids)
    if start_len == 0 or end_len == 0:
        return spans

    i = 0
    while i <= n - start_len:
        if token_ids[i : i + start_len] == model_start_ids:
            content_start = i + start_len
            j = content_start
            found_end = n
            while j <= n - end_len:
                if token_ids[j : j + end_len] == turn_end_ids:
                    found_end = j + end_len
                    break
                j += 1
            if found_end > content_start:
                spans.append((content_start, found_end))
            i = found_end
        else:
            i += 1
    return spans


def mask_non_assistant_labels(
    token_ids: list[int],
    model_start_ids: list[int],
    turn_end_ids: list[int],
) -> list[int]:
    """Set labels=-100 everywhere except inside assistant (`model`) turns."""
    spans = find_assistant_token_spans(token_ids, model_start_ids, turn_end_ids)
    if not spans:
        # Safe fallback if a sequence was truncated before the assistant turn.
        return list(token_ids)
    labels = [-100] * len(token_ids)
    for start, end in spans:
        labels[start:end] = token_ids[start:end]
    return labels


def detect_gemma4_turn_markers(tokenizer) -> tuple[list[int], list[int]]:
    """Detect Gemma 4's exact `<|turn>model\\n` and `<turn|>` token sequences."""
    candidates = [
        ("<|turn>model\n", "<turn|>"),
        ("<start_of_turn>model\n", "<end_of_turn>"),
    ]
    probe = tokenizer.apply_chat_template(
        [{"role": "user", "content": "hi"}, {"role": "assistant", "content": "hello"}],
        tokenize=False,
        add_generation_prompt=False,
    )
    for start_str, end_str in candidates:
        if start_str in probe and end_str in probe:
            start_ids = tokenizer.encode(start_str, add_special_tokens=False)
            end_ids = tokenizer.encode(end_str, add_special_tokens=False)
            if start_ids and end_ids:
                return start_ids, end_ids
    return [], []


def build_tokenized_dataset(
    rows: list[dict],
    tokenizer,
    max_length: int,
    assistant_only_loss: bool = True,
):
    """Build a Hugging Face `Dataset` pre-tokenized with assistant-only loss masking.

    With 11 DocHelper Rust + web tool schemas declared in every system prompt
    (~1,200 tokens), assistant-only loss masking ensures 100% of gradient signal
    burns tool-call JSON syntax, Rust file edits/creations, grounded summaries,
    and multilingual replies into LoRA / QAT weights.
    """
    from datasets import Dataset

    start_ids, end_ids = detect_gemma4_turn_markers(tokenizer) if assistant_only_loss else ([], [])
    use_mask = assistant_only_loss and bool(start_ids and end_ids)
    if assistant_only_loss and not use_mask:
        print("    [WARN] Could not detect Gemma 4 turn markers; falling back to full-sequence loss.")
    elif use_mask:
        print(f"    Assistant-only loss masking ACTIVE (start_ids={start_ids}, end_ids={end_ids}).")

    records: list[dict[str, Any]] = []
    masked_tokens = 0
    total_tokens = 0
    for row in rows:
        text = tokenizer.apply_chat_template(
            row["messages"],
            tools=row.get("tools") or None,
            tokenize=False,
            add_generation_prompt=False,
        )
        enc = tokenizer(text, truncation=True, max_length=max_length, add_special_tokens=False)
        input_ids = enc["input_ids"]
        attention_mask = enc["attention_mask"]
        if use_mask:
            labels = mask_non_assistant_labels(input_ids, start_ids, end_ids)
        else:
            labels = list(input_ids)
        total_tokens += len(labels)
        masked_tokens += sum(1 for x in labels if x == -100)
        records.append(
            {
                "input_ids": input_ids,
                "attention_mask": attention_mask,
                "labels": labels,
            }
        )

    if use_mask and total_tokens > 0:
        active_pct = 100.0 * (total_tokens - masked_tokens) / total_tokens
        print(f"    Active loss tokens (assistant tool calls + replies): {active_pct:.1f}% of sequence.")
    return Dataset.from_list(records)


class PreTokenizedCausalLMCollator:
    """Pads variable-length pre-tokenized sequences with `-100` label padding."""

    def __init__(self, pad_token_id: int) -> None:
        self.pad_token_id = pad_token_id

    def __call__(self, features: list[dict[str, Any]]) -> dict[str, Any]:
        import torch

        max_len = max(len(f["input_ids"]) for f in features)
        input_ids_batch = []
        attn_mask_batch = []
        labels_batch = []
        for f in features:
            pad_n = max_len - len(f["input_ids"])
            input_ids_batch.append(f["input_ids"] + [self.pad_token_id] * pad_n)
            attn_mask_batch.append(f["attention_mask"] + [0] * pad_n)
            labels_batch.append(f["labels"] + [-100] * pad_n)
        return {
            "input_ids": torch.tensor(input_ids_batch, dtype=torch.long),
            "attention_mask": torch.tensor(attn_mask_batch, dtype=torch.long),
            "labels": torch.tensor(labels_batch, dtype=torch.long),
        }


def merge_lora_to_standalone_bf16(
    base_model_source: Path | str,
    adapter_dir: Path,
    merged_output_dir: Path,
    max_memory: dict[int, str],
) -> None:
    """Merge Stage 1 LoRA weights into clean standalone BF16 safetensors."""
    import torch
    from peft import PeftModel

    print(f"==> Merging LoRA adapter ({adapter_dir}) -> {merged_output_dir} ...")
    processor, tokenizer = load_processor_and_tokenizer(base_model_source)
    base_model = load_gemma4_e2b_bf16(
        model_source=base_model_source,
        max_memory=max_memory,
        device_map="auto",
    )
    peft_model = PeftModel.from_pretrained(base_model, str(adapter_dir))
    merged = peft_model.merge_and_unload()

    merged_output_dir.mkdir(parents=True, exist_ok=True)
    merged.save_pretrained(
        str(merged_output_dir),
        safe_serialization=True,
        max_shard_size="4GB",
    )
    tokenizer.save_pretrained(str(merged_output_dir))
    if processor is not None:
        processor.save_pretrained(str(merged_output_dir))

    del merged, peft_model, base_model
    gc.collect()
    torch.cuda.empty_cache()
    print(f"    Standalone BF16 checkpoint written: {merged_output_dir}")


def main() -> int:
    args = parse_args()
    paths = configure_cuda_environment(args.work_dir)

    # Import PyTorch / HF stack ONLY AFTER CUDA_DEVICE_ORDER & allocator env vars are set.
    import torch
    from peft import LoraConfig, get_peft_model
    from trl import SFTConfig, SFTTrainer

    torch.manual_seed(args.seed)
    torch.backends.cuda.matmul.allow_tf32 = True
    torch.backends.cudnn.allow_tf32 = True

    max_memory = build_max_memory_map()
    print_gpu_topology(max_memory)

    model_source: Path | str = (
        args.model_path
        if args.model_path is not None
        else (paths.base_model_dir if paths.base_model_dir.exists() else BASE_MODEL_ID)
    )
    train_file = args.train_file or paths.train_jsonl
    val_file = args.val_file or paths.val_jsonl
    adapter_dir = args.output_dir or paths.stage1_lora_dir
    merged_dir = args.merged_output_dir or paths.stage1_merged_dir

    if not train_file.exists():
        print(
            f"ERROR: Training dataset not found at {train_file}.\n"
            f"Run: python prepare_e2b_assets.py --work-dir \"{paths.root}\"",
            file=sys.stderr,
        )
        return 1

    print(f"==> Base QAT BF16 checkpoint: {model_source}")
    processor, tokenizer = load_processor_and_tokenizer(model_source)

    assistant_only = not args.no_assistant_only_loss
    print("==> Tokenizing 4-pillar SFT datasets with Gemma 4 native multilingual & tool template...")
    train_ds = build_tokenized_dataset(
        load_jsonl_rows(train_file), tokenizer, args.max_length, assistant_only_loss=assistant_only
    )
    val_ds = (
        build_tokenized_dataset(
            load_jsonl_rows(val_file), tokenizer, args.max_length, assistant_only_loss=assistant_only
        )
        if val_file.exists()
        else None
    )
    print(f"    Train examples: {len(train_ds)} | Val examples: {len(val_ds) if val_ds else 0}")

    print("==> Loading Gemma 4 E2B in FULL BF16 across 3 GPUs (device_map='auto', SDPA)...")
    model = load_gemma4_e2b_bf16(
        model_source=model_source,
        max_memory=max_memory,
        device_map="auto",
    )

    model.gradient_checkpointing_enable(gradient_checkpointing_kwargs={"use_reentrant": False})
    model.enable_input_require_grads()

    target_modules = collect_lm_linear_targets(
        model,
        proj_suffixes=("q_proj", "k_proj", "v_proj", "o_proj", "gate_proj", "up_proj", "down_proj"),
    )
    if not target_modules:
        target_modules = ["q_proj", "k_proj", "v_proj", "o_proj", "gate_proj", "up_proj", "down_proj"]
    print(f"==> Attaching BF16 LoRA (r={args.lora_r}, alpha={args.lora_alpha}) to {len(target_modules)} LM linear layers...")

    lora_config = LoraConfig(
        r=args.lora_r,
        lora_alpha=args.lora_alpha,
        lora_dropout=args.lora_dropout,
        bias="none",
        task_type="CAUSAL_LM",
        target_modules=target_modules,
    )
    model = get_peft_model(model, lora_config)
    model.print_trainable_parameters()

    adapter_dir.mkdir(parents=True, exist_ok=True)
    steps_per_epoch = max(1, (len(train_ds) + (args.batch_size * args.grad_accum) - 1) // (args.batch_size * args.grad_accum))
    est_total_steps = args.max_steps if args.max_steps > 0 else max(1, int(steps_per_epoch * args.epochs))
    warmup_steps = max(1, int(est_total_steps * args.warmup_ratio)) if args.warmup_ratio > 0 else 0
    print(
        f"==> Stage 1 schedule: ~{steps_per_epoch} steps/epoch x {args.epochs:g} epochs "
        f"= ~{est_total_steps} optimizer steps (warmup_steps={warmup_steps}, eff_batch={args.batch_size * args.grad_accum})"
    )

    sft_config = SFTConfig(
        output_dir=str(adapter_dir),
        num_train_epochs=args.epochs,
        max_steps=args.max_steps,
        per_device_train_batch_size=args.batch_size,
        per_device_eval_batch_size=args.batch_size,
        gradient_accumulation_steps=args.grad_accum,
        learning_rate=args.lr,
        lr_scheduler_type="cosine",
        warmup_steps=warmup_steps,
        weight_decay=0.01,
        max_grad_norm=1.0,
        logging_steps=10,
        save_strategy="epoch",
        eval_strategy="epoch" if val_ds is not None else "no",
        bf16=True,
        fp16=False,
        optim="adamw_8bit",
        max_length=args.max_length,
        packing=False,
        dataset_kwargs={"skip_prepare_dataset": True},
        gradient_checkpointing=True,
        gradient_checkpointing_kwargs={"use_reentrant": False},
        dataloader_pin_memory=False,
        ddp_find_unused_parameters=False,
        remove_unused_columns=False,
        report_to="none",
        seed=args.seed,
    )

    trainer = SFTTrainer(
        model=model,
        processing_class=tokenizer,
        args=sft_config,
        train_dataset=train_ds,
        eval_dataset=val_ds,
        data_collator=PreTokenizedCausalLMCollator(pad_token_id=tokenizer.pad_token_id),
    )

    print("==> Starting Stage 1 Full BF16 LoRA SFT...")
    trainer.train()

    print(f"==> Saving Stage 1 LoRA adapter -> {adapter_dir}")
    trainer.model.save_pretrained(str(adapter_dir))
    tokenizer.save_pretrained(str(adapter_dir))
    if processor is not None:
        processor.save_pretrained(str(adapter_dir))

    del trainer, model
    gc.collect()
    torch.cuda.empty_cache()

    if args.merge:
        merge_lora_to_standalone_bf16(
            base_model_source=model_source,
            adapter_dir=adapter_dir,
            merged_output_dir=merged_dir,
            max_memory=max_memory,
        )

    print("==> Stage 1 complete.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
