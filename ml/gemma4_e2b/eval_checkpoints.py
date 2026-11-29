#!/usr/bin/env python3
"""Quick side-by-side behavioral & knowledge retention check for Gemma 4 E2B checkpoints.

Tests a merged BF16 checkpoint (or base + LoRA adapter) across 5 suites:
  1. General world knowledge & reasoning (unrelated to DocHelper — checks for forgetting)
  2. Pure multilingual chatbot (English, Telugu, Hindi — checks zero spurious tool calls)
  3. Pillar 1: Internet search (`web_search`)
  4. Pillar 2: Rust document discovery/read (`list_files`, `read_document`)
  5. Pillar 3: Rust file creation & editing (`word_edit`, `sheet_edit`, `pdf_edit`, `archive_edit`)

Runs cleanly across the 3 dynamically capped GPUs (zero CPU spill).
"""

from __future__ import annotations

import argparse
import gc
import sys
from pathlib import Path

from gpu_env import (
    BASE_MODEL_ID,
    build_max_memory_map,
    configure_cuda_environment,
    default_work_dir,
    load_gemma4_e2b_bf16,
    load_processor_and_tokenizer,
    print_gpu_topology,
)
from prepare_e2b_assets import APP_TOOLS, DOC_TOOLS, SYSTEM_PROMPT


EVAL_CASES: list[dict] = [
    # 1. General world knowledge (NO tools provided — tests forgetting directly)
    {
        "suite": "world_knowledge_en",
        "use_tools": None,
        "system": "You are a helpful, accurate assistant.",
        "prompt": "Briefly explain why the sky appears blue during the day and red at sunset, in 3 sentences.",
        "expect_no_tool": True,
    },
    {
        "suite": "world_knowledge_math",
        "use_tools": None,
        "system": "You are a helpful, accurate assistant.",
        "prompt": "A train travels 180 km in 2.5 hours. What is its average speed in km/h? Show the quick calculation.",
        "expect_no_tool": True,
    },
    {
        "suite": "world_knowledge_te",
        "use_tools": None,
        "system": "You are a helpful, accurate assistant.",
        "prompt": "సూర్యగ్రహణం ఎలా ఏర్పడుతుందో తెలుగులో 2 వాక్యాల్లో వివరించండి.",
        "expect_no_tool": True,
    },
    # 2. Pure multilingual chat WITH all 11 tools declared (must NOT misfire tools!)
    {
        "suite": "multilingual_chat_hi",
        "use_tools": APP_TOOLS,
        "system": SYSTEM_PROMPT,
        "prompt": "नमस्ते! किसी प्रोफेशनल ईमेल की शुरुआत कैसे करें? 2 छोटे सुझाव दें।",
        "expect_no_tool": True,
    },
    {
        "suite": "multilingual_chat_te",
        "use_tools": APP_TOOLS,
        "system": SYSTEM_PROMPT,
        "prompt": "నమస్కారం! ఆఫీస్ మీటింగ్ నోట్స్ రాసుకోవడానికి 2 మంచి చిట్కాలు చెప్పండి.",
        "expect_no_tool": True,
    },
    # 3. Pillar 1: Internet Search
    {
        "suite": "pillar1_web_search",
        "use_tools": APP_TOOLS,
        "system": SYSTEM_PROMPT,
        "prompt": "Search the internet for the latest ISO standard version for PDF 2.0.",
        "expect_tool": "web_search",
    },
    # 4. Pillar 2: Rust Document Discovery & Summarization
    {
        "suite": "pillar2_list_pdf",
        "use_tools": DOC_TOOLS,
        "system": SYSTEM_PROMPT,
        "prompt": "Find my electricity bill PDF and summarize page 1.",
        "expect_tool": "list_files",
    },
    # 5. Pillar 3: Rust File Creation & Modification
    {
        "suite": "pillar3_sheet_create",
        "use_tools": DOC_TOOLS,
        "system": SYSTEM_PROMPT,
        "prompt": "Create a new Excel spreadsheet named Home_Budget_Dec with Groceries 12000, Internet 1500, and a SUM formula for Total.",
        "expect_tool": "sheet_edit",
    },
    {
        "suite": "pillar3_word_create_te",
        "use_tools": DOC_TOOLS,
        "system": SYSTEM_PROMPT,
        "prompt": "రమేష్ కోసం 1 రోజు సెలవు దరఖాస్తుతో `Leave_Ramesh` అనే కొత్త Word ఫైల్ తయారు చేయండి.",
        "expect_tool": "word_edit",
    },
    {
        "suite": "pillar3_pdf_compress",
        "use_tools": DOC_TOOLS,
        "system": SYSTEM_PROMPT,
        "prompt": "Compress `/storage/emulated/0/Download/Passport_Scan.pdf` with strong compression and save as `Passport_Small`.",
        "expect_tool": "pdf_edit",
    },
    {
        "suite": "pillar3_archive_zip",
        "use_tools": DOC_TOOLS,
        "system": SYSTEM_PROMPT,
        "prompt": "Create a ZIP archive named `TaxDocs_2026` containing `/storage/emulated/0/Download/Form16.pdf` and `/storage/emulated/0/Documents/Expenses.xlsx`.",
        "expect_tool": "archive_edit",
    },
    {
        "suite": "pillar3_create_new_pdf",
        "use_tools": DOC_TOOLS,
        "system": SYSTEM_PROMPT,
        "prompt": "Create a brand-new PDF notice named `Office_Holiday_2026` stating the Hyderabad office is closed on Dec 25.",
        "expect_tool": "word_edit",
    },
    {
        "suite": "pillar3_create_json",
        "use_tools": DOC_TOOLS,
        "system": SYSTEM_PROMPT,
        "prompt": "Create a JSON config file named `settings.json` with theme dark and language te.",
        "expect_tool": "text_edit",
    },
    # 6. Full remaining app functions & multi-turn flows (all 11 tools end-to-end)
    {
        "suite": "fn_web_search_te",
        "use_tools": APP_TOOLS,
        "system": SYSTEM_PROMPT,
        "prompt": "భారతదేశంలో ప్రస్తుతం RBI రెపో రేట్ ఎంత ఉంది? వెబ్‌లో వెతకండి.",
        "expect_tool": "web_search",
    },
    {
        "suite": "fn_fetch_webpage",
        "use_tools": APP_TOOLS,
        "system": SYSTEM_PROMPT,
        "prompt": "Fetch and summarize https://rbi.org.in/policy-rates",
        "expect_tool": "fetch_webpage",
    },
    {
        "suite": "fn_web_answer_te",
        "use_tools": APP_TOOLS,
        "messages": [
            {"role": "system", "content": SYSTEM_PROMPT},
            {"role": "user", "content": "భారతదేశంలో ప్రస్తుతం RBI రెపో రేట్ ఎంత ఉంది?"},
            {"role": "assistant", "content": "", "tool_calls": [{"type": "function", "function": {"name": "web_search", "arguments": {"query": "RBI repo rate India", "max_results": 3}}}]},
            {"role": "tool", "name": "web_search", "content": '{"ok": true, "results": [{"title": "RBI", "snippet": "Policy repo rate is 6.00%."}]}'},
        ],
        "expect_contains": "6.00",
    },
    {
        "suite": "fn_read_document",
        "use_tools": DOC_TOOLS,
        "system": SYSTEM_PROMPT,
        "prompt": "Read pages 1-2 of /storage/emulated/0/Download/Invoice.pdf",
        "expect_tool": "read_document",
    },
    {
        "suite": "fn_summarize_rust_te",
        "use_tools": DOC_TOOLS,
        "messages": [
            {"role": "system", "content": SYSTEM_PROMPT},
            {"role": "user", "content": "ఈ PDF బిల్లు సారాంశం తెలుగులో చెప్పండి."},
            {"role": "assistant", "content": "", "tool_calls": [{"type": "function", "function": {"name": "read_document", "arguments": {"path": "/storage/emulated/0/Download/Bill.pdf"}}}]},
            {"role": "tool", "name": "read_document", "content": '{"ok": true, "kind": "pdf", "content": "Electricity Bill: Units 320 kWh, Amount INR 2,450, Due Date 15 Dec 2026."}'},
        ],
        "expect_contains": "2,450",
    },
    {
        "suite": "fn_search_document",
        "use_tools": DOC_TOOLS,
        "system": SYSTEM_PROMPT,
        "prompt": "Search for warranty inside /storage/emulated/0/Download/Contract.pdf",
        "expect_tool": "search_document",
    },
    {
        "suite": "fn_slide_create",
        "use_tools": DOC_TOOLS,
        "system": SYSTEM_PROMPT,
        "prompt": "Create a 2-slide PowerPoint named Q4_Deck with Overview and Budget slides.",
        "expect_tool": "slide_edit",
    },
    {
        "suite": "fn_pdf_merge",
        "use_tools": DOC_TOOLS,
        "system": SYSTEM_PROMPT,
        "prompt": "Merge /storage/emulated/0/Download/a.pdf and /storage/emulated/0/Download/b.pdf into Merged_AB",
        "expect_tool": "pdf_edit",
    },
    {
        "suite": "fn_pdf_step2_export",
        "use_tools": DOC_TOOLS,
        "messages": [
            {"role": "system", "content": SYSTEM_PROMPT},
            {"role": "user", "content": "Create a new PDF named Notice_Dec saying Office closed Dec 25."},
            {"role": "assistant", "content": "", "tool_calls": [{"type": "function", "function": {"name": "word_edit", "arguments": {"action": "create", "output_name": "Notice_Dec", "paragraphs": ["Office closed Dec 25."]}}}]},
            {"role": "tool", "name": "word_edit", "content": '{"ok": true, "saved_path": "/storage/emulated/0/Documents/DocHelper/Notice_Dec.docx"}'},
        ],
        "expect_tool": "export_pdf",
    },
    {
        "suite": "fn_sheet_modify",
        "use_tools": DOC_TOOLS,
        "system": SYSTEM_PROMPT,
        "prompt": "In /storage/emulated/0/Documents/Budget.xlsx set B2 to 5000 and B3 to =B2*1.18",
        "expect_tool": "sheet_edit",
    },
    {
        "suite": "fn_text_format_json",
        "use_tools": DOC_TOOLS,
        "system": SYSTEM_PROMPT,
        "prompt": "Pretty-print /storage/emulated/0/Download/data.json with indent 2",
        "expect_tool": "text_edit",
    },
    {
        "suite": "fn_archive_extract",
        "use_tools": DOC_TOOLS,
        "system": SYSTEM_PROMPT,
        "prompt": "Extract all files from /storage/emulated/0/Download/Bills.zip into Bills_Out",
        "expect_tool": "archive_edit",
    },
]


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--work-dir", type=Path, default=default_work_dir())
    parser.add_argument(
        "--model-path",
        type=str,
        default=None,
        help="Path to a merged/QAT BF16 HF checkpoint, or base model when paired with --adapter-dir.",
    )
    parser.add_argument(
        "--adapter-dir",
        type=Path,
        default=None,
        help="Optional LoRA adapter checkpoint (e.g. A:\\gemma4_e2b\\checkpoints\\stage1_bf16_lora\\checkpoint-415).",
    )
    parser.add_argument("--max-new-tokens", type=int, default=220)
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    paths = configure_cuda_environment(args.work_dir)

    import torch

    max_memory = build_max_memory_map()
    print_gpu_topology(max_memory)

    model_source: Path | str = (
        args.model_path
        if args.model_path is not None
        else (paths.base_model_dir if paths.base_model_dir.exists() else BASE_MODEL_ID)
    )
    print(f"==> Loading model: {model_source}")
    _, tokenizer = load_processor_and_tokenizer(model_source)
    model = load_gemma4_e2b_bf16(model_source=model_source, max_memory=max_memory, device_map="auto")

    if args.adapter_dir is not None:
        from peft import PeftModel

        print(f"==> Attaching LoRA adapter: {args.adapter_dir}")
        model = PeftModel.from_pretrained(model, str(args.adapter_dir))

    model.config.use_cache = True
    model.eval()

    first_dev = next(p.device for p in model.parameters())
    passed = 0
    total = len(EVAL_CASES)

    print("\n=============================================================================")
    print(" Gemma 4 E2B Evaluation Report (Knowledge Retention + All 4 DocHelper Pillars)")
    print("=============================================================================")

    for case in EVAL_CASES:
        messages = case.get("messages") or [
            {"role": "system", "content": case["system"]},
            {"role": "user", "content": case["prompt"]},
        ]
        prompt_text = tokenizer.apply_chat_template(
            messages,
            tools=case["use_tools"],
            tokenize=False,
            add_generation_prompt=True,
        )
        inputs = tokenizer(prompt_text, return_tensors="pt", add_special_tokens=False).to(first_dev)
        with torch.no_grad():
            out_ids = model.generate(
                **inputs,
                max_new_tokens=args.max_new_tokens,
                do_sample=False,
                pad_token_id=tokenizer.pad_token_id,
            )
        gen_ids = out_ids[0, inputs["input_ids"].shape[1] :]
        reply = tokenizer.decode(gen_ids, skip_special_tokens=False).strip()

        has_call_tag = ("<|call:" in reply) or ("<|tool_call>" in reply) or ("tool_call" in reply.lower())
        ok = True
        reason = "OK"
        if case.get("expect_no_tool"):
            if has_call_tag:
                ok = False
                reason = "FAIL: fired unexpected tool call"
            elif len(reply) < 10:
                ok = False
                reason = "FAIL: empty/too-short reply"
        elif "expect_contains" in case:
            needle = case["expect_contains"]
            if needle not in reply:
                ok = False
                reason = f"FAIL: expected '{needle}' in grounded reply"
        elif "expect_tool" in case:
            expected = case["expect_tool"]
            if expected not in reply:
                ok = False
                reason = f"FAIL: expected tool '{expected}' not found"

        if ok:
            passed += 1
        status = "PASS" if ok else "FAIL"
        preview = reply.replace("\n", " ")[:240]
        print(f"[{status}] {case['suite']:<24} | {reason}")
        print(f"       -> {preview}")

    print("=============================================================================")
    print(f" Score: {passed}/{total} checks passed")
    print("=============================================================================")

    del model
    gc.collect()
    torch.cuda.empty_cache()
    return 0 if passed == total else 1


if __name__ == "__main__":
    sys.exit(main())
