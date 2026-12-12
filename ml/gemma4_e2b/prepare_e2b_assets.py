#!/usr/bin/env python3
"""Download Gemma 4 E2B unquantized QAT weights onto A:\\gemma4_e2b and build a
knowledge-preserving, 4-pillar multilingual SFT + QAT dataset (~50% real Hugging
Face replay data + ~50% DocHelper Rust-engine tool & create/modify data).

Why mix ~50% real Hugging Face replay data?
  Training exclusively on narrow synthetic templates causes style drift and
  template memorization. Blending real human multilingual chat (Cohere Aya),
  general reasoning/summarization (SmolTalk), real reading comprehension +
  unanswerable abstention (SQuAD v2), and general function calling (xLAM-60k)
  protects Gemma 4 E2B's pretrained world knowledge & accuracy while burning
  DocHelper's 11 Rust/web tools cleanly into the weights in 1.0 epoch.

All 4 user pillars covered:
  1. Internet search (`web_search`, `fetch_webpage`, web->file creation, disabled toggle).
  2. Document summarization & grounded Q&A via Rust (`list_files`, `read_document`,
     `search_document` across PDF/Word/Excel/PowerPoint/Text/ZIP + SQuAD v2 grounding).
  3. CREATE & MODIFY ALL FILE TYPES via Rust (`word_edit`, `sheet_edit`, `slide_edit`,
     `text_edit` for TXT/MD/JSON/CSV/YAML/HTML, `pdf_edit` + 2-step create->export_pdf
     for creating brand-new PDFs, and `archive_edit` for ZIP creation & extraction).
  4. Multilingual chatbot (real Cohere Aya human chat across 12+ languages + SmolTalk
     + DocHelper zero-tool-call chat turns so tools never misfire on normal chat).

CRITICAL: Every tool name, parameter name, type, and enum mirrors DocHelper's
real Rust dispatcher in `lib/ai/doc_tools.dart` 1-to-1.
"""

from __future__ import annotations

import argparse
import json
import os
import random
import sys
from collections import Counter
from pathlib import Path
from typing import Any

from gpu_env import (
    BASE_MODEL_ID,
    LITERT_TEMPLATE_REPO,
    configure_cuda_environment,
    default_work_dir,
)

# ---------------------------------------------------------------------------
# 1-to-1 Mirror of `DocHelperTools` in `lib/ai/doc_tools.dart`
# ---------------------------------------------------------------------------

SYSTEM_PROMPT = (
    "You are DocHelper AI, a helpful multilingual on-device office assistant. "
    "You can chat naturally in the user's language, summarize and answer questions "
    "about documents (PDF, Word, Excel, PowerPoint, Text, Markdown, JSON, Archives), "
    "edit and create files using the DocHelper Rust engine tools, and search the web "
    "when web search tools are available.\n"
    "Rules:\n"
    "- Always reply in the same language the user used unless asked otherwise.\n"
    "- Never invent file paths or document contents. If you need a path, call list_files "
    "first; if you need contents, call read_document or search_document first.\n"
    "- Before editing a specific Word paragraph or slide shape, read the document first "
    "to get its exact id.\n"
    "- Report tool results clearly, including the saved file path and any warnings."
)

GENERAL_SYSTEM_PROMPT = (
    "You are a helpful, accurate, multilingual AI assistant. Answer clearly in the "
    "user's language."
)

DOC_TOOLS: list[dict] = [
    {
        "type": "function",
        "function": {
            "name": "list_files",
            "description": (
                "List documents stored in the user's DocHelper library. Use this "
                "when the user refers to a file by partial name or asks what files exist."
            ),
            "parameters": {
                "type": "object",
                "properties": {
                    "query": {"type": "string", "description": "Optional case-insensitive filename filter."},
                    "kind": {
                        "type": "string",
                        "enum": ["pdf", "word", "sheet", "slides", "text", "archive"],
                        "description": "Optional document kind filter.",
                    },
                    "limit": {"type": "integer", "description": "Maximum number of files to return (default 20)."},
                },
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "read_document",
            "description": (
                "Read text, metadata, and structure from any supported document "
                "(PDF, Word, Excel/CSV/ODS, PowerPoint/ODP, Text/Markdown/JSON, or ZIP/TAR) "
                "using DocHelper's native Rust engines."
            ),
            "parameters": {
                "type": "object",
                "properties": {
                    "path": {"type": "string", "description": "Absolute path to the document."},
                    "max_chars": {"type": "integer", "description": "Maximum characters to return (default 6000)."},
                    "cursor": {"type": "string", "description": "Pass next_cursor from a previous read with the same path, sheet and range."},
                    "page_range": {"type": "string", "description": "Optional 1-based page/slide range, e.g. '1-3' or '2'."},
                    "sheet_name": {"type": "string", "description": "Optional worksheet name for spreadsheets."},
                },
                "required": ["path"],
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "search_document",
            "description": (
                "Search for text inside a PDF, Word, spreadsheet, presentation, or text "
                "document using DocHelper's Rust engines and return matching locations."
            ),
            "parameters": {
                "type": "object",
                "properties": {
                    "path": {"type": "string", "description": "Absolute path to the document."},
                    "query": {"type": "string", "description": "Text to search for."},
                    "match_case": {"type": "boolean", "description": "Whether search is case-sensitive (default false)."},
                },
                "required": ["path", "query"],
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "word_edit",
            "description": (
                "Edit, create, or export Word/ODT documents (.docx, .odt, .rtf, .doc, .wps) "
                "in place using the Rust word engine."
            ),
            "parameters": {
                "type": "object",
                "properties": {
                    "action": {
                        "type": "string",
                        "enum": [
                            "replace_all",
                            "set_paragraph",
                            "append_paragraph",
                            "delete_block",
                            "insert_table",
                            "create",
                            "export_pdf",
                        ],
                    },
                    "path": {"type": "string"},
                    "find": {"type": "string"},
                    "replace": {"type": "string"},
                    "match_case": {"type": "boolean"},
                    "para_id": {"type": "integer"},
                    "text": {"type": "string"},
                    "style": {"type": "string"},
                    "rows": {"type": "integer"},
                    "cols": {"type": "integer"},
                    "paragraphs": {"type": "array", "items": {"type": "string"}},
                    "output_name": {"type": "string"},
                },
                "required": ["action"],
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "sheet_edit",
            "description": (
                "Edit, create, recalculate, or export spreadsheets (.xlsx, .ods, .csv, .xls, .et) "
                "using the Rust spreadsheet engine."
            ),
            "parameters": {
                "type": "object",
                "properties": {
                    "action": {
                        "type": "string",
                        "enum": [
                            "set_cells",
                            "insert_rows",
                            "delete_rows",
                            "insert_cols",
                            "delete_cols",
                            "add_sheet",
                            "rename_sheet",
                            "create",
                            "export_pdf",
                        ],
                    },
                    "path": {"type": "string"},
                    "sheet_index": {"type": "integer", "description": "Zero-based. Required for edits to an existing sheet in a multi-sheet workbook."},
                    "as_xlsx": {"type": "boolean", "description": "Save edits to CSV or TSV as a new Excel workbook, preserving Unicode."},
                    "cells": {
                        "type": "array",
                        "items": {
                            "type": "object",
                            "properties": {
                                "ref": {"type": "string"},
                                "value": {"type": "string"},
                            },
                            "required": ["ref", "value"],
                        },
                    },
                    "at": {"type": "integer"},
                    "count": {"type": "integer"},
                    "name": {"type": "string"},
                    "output_name": {"type": "string"},
                },
                "required": ["action"],
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "slide_edit",
            "description": (
                "Edit, create, reorder, or export presentations (.pptx, .odp, .ppt, .dps) "
                "using the Rust presentation engine."
            ),
            "parameters": {
                "type": "object",
                "properties": {
                    "action": {
                        "type": "string",
                        "enum": [
                            "set_shape_text",
                            "add_text_box",
                            "add_slide",
                            "delete_slide",
                            "move_slide",
                            "set_notes",
                            "create",
                            "export_pdf",
                        ],
                    },
                    "path": {"type": "string"},
                    "slide_index": {"type": "integer"},
                    "shape_id": {"type": "integer"},
                    "paragraphs": {"type": "array", "items": {"type": "string"}},
                    "text": {"type": "string"},
                    "title": {"type": "string"},
                    "to_index": {"type": "integer"},
                    "slides": {
                        "type": "array",
                        "items": {
                            "type": "object",
                            "properties": {
                                "title": {"type": "string"},
                                "body": {"type": "string"},
                                "notes": {"type": "string"},
                            },
                        },
                    },
                    "output_name": {"type": "string"},
                },
                "required": ["action"],
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "text_edit",
            "description": (
                "Edit, format JSON, or create plain text, Markdown, HTML, CSV, YAML, or JSON files "
                "using the Rust text engine while preserving encoding and line endings."
            ),
            "parameters": {
                "type": "object",
                "properties": {
                    "action": {
                        "type": "string",
                        "enum": ["replace_all", "set_text", "append", "format_json", "create"],
                    },
                    "path": {"type": "string"},
                    "find": {"type": "string"},
                    "replace": {"type": "string"},
                    "match_case": {"type": "boolean"},
                    "text": {"type": "string"},
                    "indent": {"type": "integer"},
                    "output_name": {"type": "string"},
                },
                "required": ["action"],
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "pdf_edit",
            "description": (
                "Modify PDF files using the Rust PDF engine: merge, extract pages, delete pages, "
                "rotate pages, reorder pages, compress, update metadata, or password-protect."
            ),
            "parameters": {
                "type": "object",
                "properties": {
                    "action": {
                        "type": "string",
                        "enum": [
                            "merge",
                            "extract_pages",
                            "delete_pages",
                            "rotate_pages",
                            "reorder_pages",
                            "compress",
                            "set_metadata",
                            "protect",
                        ],
                    },
                    "path": {"type": "string"},
                    "paths": {"type": "array", "items": {"type": "string"}},
                    "pages": {"type": "string"},
                    "degrees": {"type": "integer", "enum": [90, 180, 270]},
                    "order": {"type": "string"},
                    "level": {"type": "string", "enum": ["light", "recommended", "strong"]},
                    "title": {"type": "string"},
                    "author": {"type": "string"},
                    "subject": {"type": "string"},
                    "user_password": {"type": "string"},
                    "output_name": {"type": "string"},
                },
                "required": ["action"],
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "archive_edit",
            "description": (
                "Extract an archive (.zip, .tar, .gz, .tar.gz) or create a new ZIP archive "
                "using the Rust archive engine."
            ),
            "parameters": {
                "type": "object",
                "properties": {
                    "action": {"type": "string", "enum": ["extract_all", "create_zip"]},
                    "path": {"type": "string"},
                    "paths": {"type": "array", "items": {"type": "string"}},
                    "output_name": {"type": "string"},
                },
                "required": ["action"],
            },
        },
    },
]

WEB_TOOLS: list[dict] = [
    {
        "type": "function",
        "function": {
            "name": "web_search",
            "description": (
                "Search the internet using DuckDuckGo and Wikipedia for current facts, "
                "definitions, rates, or reference information."
            ),
            "parameters": {
                "type": "object",
                "properties": {
                    "query": {"type": "string", "description": "Search query string."},
                    "max_results": {"type": "integer"},
                },
                "required": ["query"],
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "fetch_webpage",
            "description": (
                "Fetch a public webpage URL and return its clean readable text content."
            ),
            "parameters": {
                "type": "object",
                "properties": {
                    "url": {"type": "string", "description": "HTTP or HTTPS URL."},
                    "max_chars": {"type": "integer"},
                },
                "required": ["url"],
            },
        },
    },
]

APP_TOOLS: list[dict] = DOC_TOOLS + WEB_TOOLS


def _record(
    pillar: str,
    subkind: str,
    language: str,
    messages: list[dict],
    tools: list[dict] | None,
    system_prompt: str = SYSTEM_PROMPT,
) -> dict:
    full_msgs = messages
    if not messages or messages[0].get("role") != "system":
        full_msgs = [{"role": "system", "content": system_prompt}] + list(messages)
    rec: dict[str, Any] = {
        "capability": pillar,
        "subkind": subkind,
        "language": language,
        "messages": full_msgs,
    }
    if tools is not None:
        rec["tools"] = tools
    return rec


def _call(name: str, arguments: dict) -> dict:
    return {
        "role": "assistant",
        "content": "",
        "tool_calls": [{"type": "function", "function": {"name": name, "arguments": arguments}}],
    }


def _tool_out(name: str, payload: dict) -> dict:
    return {"role": "tool", "name": name, "content": json.dumps(payload, ensure_ascii=False)}


# ===========================================================================
# PART A: Real Hugging Face Replay Dataset Normalizers & Stream Loaders
# ===========================================================================

# Map Cohere Aya full language names -> short ISO codes (prioritizing DocHelper languages).
AYA_PRIORITY_LANGS: dict[str, str] = {
    "English": "en",
    "Telugu": "te",
    "Hindi": "hi",
    "Tamil": "ta",
    "Kannada": "kn",
    "Marathi": "mr",
    "Spanish": "es",
    "French": "fr",
    "German": "de",
    "Standard Arabic": "ar",
    "Arabic": "ar",
    "Japanese": "ja",
    "Portuguese": "pt",
    "Bengali": "bn",
    "Gujarati": "gu",
    "Malayalam": "ml",
    "Urdu": "ur",
    "Italian": "it",
    "Korean": "ko",
    "Chinese": "zh",
    "Indonesian": "id",
    "Turkish": "tr",
    "Vietnamese": "vi",
}


def normalize_aya_row(row: dict[str, Any], include_tools_prob: float, rng: random.Random) -> dict | None:
    """Convert a `CohereLabs/aya_dataset` row into a clean multilingual chat replay example."""
    prompt = str(row.get("inputs") or "").strip()
    target = str(row.get("targets") or "").strip()
    lang_raw = str(row.get("language") or "English").strip()
    if len(prompt) < 6 or len(target) < 10 or len(prompt) > 2000 or len(target) > 2500:
        return None
    lang_code = AYA_PRIORITY_LANGS.get(lang_raw)
    if lang_code is None:
        return None
    # Mix no-tool general chat (preserves general behavior) with tools-declared-no-call
    # (teaches Gemma 4 NOT to misfire DocHelper tools on real multilingual questions).
    with_tools = rng.random() < include_tools_prob
    return _record(
        pillar="hf_multilingual_replay",
        subkind=f"aya_{lang_code}",
        language=lang_code,
        messages=[
            {"role": "user", "content": prompt},
            {"role": "assistant", "content": target},
        ],
        tools=APP_TOOLS if with_tools else None,
        system_prompt=SYSTEM_PROMPT if with_tools else GENERAL_SYSTEM_PROMPT,
    )


def normalize_smoltalk_row(row: dict[str, Any], include_tools_prob: float, rng: random.Random) -> dict | None:
    """Convert a `HuggingFaceTB/smoltalk` row into a clean general chat/reasoning replay example."""
    raw_msgs = row.get("messages")
    if not isinstance(raw_msgs, list) or len(raw_msgs) < 2:
        return None
    cleaned: list[dict] = []
    total_chars = 0
    for m in raw_msgs:
        role = m.get("role")
        content = str(m.get("content") or "").strip()
        if role not in ("user", "assistant") or not content:
            continue
        cleaned.append({"role": role, "content": content})
        total_chars += len(content)
    # Require valid alternating user/assistant ending on assistant, reasonably bounded.
    if len(cleaned) < 2 or cleaned[0]["role"] != "user" or cleaned[-1]["role"] != "assistant":
        return None
    if total_chars > 4500:
        return None
    # Enforce strict role alternation for Gemma 4's chat template.
    for prev, curr in zip(cleaned, cleaned[1:]):
        if prev["role"] == curr["role"]:
            return None
    with_tools = rng.random() < include_tools_prob
    return _record(
        pillar="hf_general_replay",
        subkind="smoltalk",
        language="en",
        messages=cleaned,
        tools=APP_TOOLS if with_tools else None,
        system_prompt=SYSTEM_PROMPT if with_tools else GENERAL_SYSTEM_PROMPT,
    )


def normalize_squad_row(row: dict[str, Any]) -> dict | None:
    """Convert a `rajpurkar/squad_v2` row into a grounded Q&A (or strict abstention) example."""
    context = str(row.get("context") or "").strip()
    question = str(row.get("question") or "").strip()
    title = str(row.get("title") or "Document").replace("_", " ").strip()
    answers = row.get("answers") or {}
    ans_texts = answers.get("text") if isinstance(answers, dict) else []
    if not context or not question or len(context) > 2200:
        return None

    user_prompt = (
        f"Retrieved Document Chunk [`{title}.pdf`]:\n{context}\n\n"
        f"Question: {question}\n"
        "Answer strictly from the chunk above; if the chunk does not contain the answer, say so clearly."
    )
    if ans_texts:
        ans = str(ans_texts[0]).strip()
        reply = f"According to `{title}.pdf`, the answer is **{ans}**."
        subkind = "squad_v2_grounded"
    else:
        reply = (
            f"The retrieved chunk from `{title}.pdf` does **not** contain enough "
            "information to answer that question."
        )
        subkind = "squad_v2_abstention"

    return _record(
        pillar="hf_grounded_qa_replay",
        subkind=subkind,
        language="en",
        messages=[
            {"role": "user", "content": user_prompt},
            {"role": "assistant", "content": reply},
        ],
        tools=None,
        system_prompt=GENERAL_SYSTEM_PROMPT,
    )


def normalize_xlam_row(row: dict[str, Any]) -> dict | None:
    """Convert a `Salesforce/xlam-function-calling-60k` row into native OpenAI/Gemma 4 tool format."""
    query = str(row.get("query") or "").strip()
    raw_tools = row.get("tools")
    raw_answers = row.get("answers")
    if not query or not raw_tools or not raw_answers or len(query) > 1200:
        return None
    try:
        tools_list = json.loads(raw_tools) if isinstance(raw_tools, str) else raw_tools
        ans_list = json.loads(raw_answers) if isinstance(raw_answers, str) else raw_answers
    except Exception:
        return None
    if not isinstance(tools_list, list) or not isinstance(ans_list, list) or not ans_list:
        return None

    # Normalize xLAM tool schemas into OpenAI/HF `{"type": "function", "function": ...}` format.
    hf_tools: list[dict] = []
    for t in tools_list[:8]:
        if not isinstance(t, dict) or "name" not in t:
            continue
        params = t.get("parameters") or {}
        props: dict[str, Any] = {}
        required: list[str] = []
        if isinstance(params, dict):
            if params.get("type") == "object" and isinstance(params.get("properties"), dict):
                props = params["properties"]
                required = params.get("required") or []
            else:
                for k, v in params.items():
                    if isinstance(v, dict):
                        p_type = str(v.get("type", "string")).lower()
                        if p_type in ("int", "integer"):
                            p_type = "integer"
                        elif p_type in ("float", "number", "double"):
                            p_type = "number"
                        elif p_type in ("bool", "boolean"):
                            p_type = "boolean"
                        elif p_type in ("list", "array"):
                            p_type = "array"
                        elif p_type in ("dict", "object"):
                            p_type = "object"
                        else:
                            p_type = "string"
                        props[k] = {"type": p_type, "description": str(v.get("description", ""))}
                        if not v.get("optional", False) and "default" not in v:
                            required.append(k)
        hf_tools.append(
            {
                "type": "function",
                "function": {
                    "name": str(t["name"]),
                    "description": str(t.get("description", "")),
                    "parameters": {
                        "type": "object",
                        "properties": props,
                        **({"required": required} if required else {}),
                    },
                },
            }
        )

    tool_calls: list[dict] = []
    for call in ans_list[:3]:
        if not isinstance(call, dict) or "name" not in call:
            continue
        call_args = call.get("arguments") or {}
        if not isinstance(call_args, dict):
            continue
        tool_calls.append(
            {
                "type": "function",
                "function": {"name": str(call["name"]), "arguments": call_args},
            }
        )
    if not hf_tools or not tool_calls:
        return None

    return _record(
        pillar="hf_tool_replay",
        subkind="xlam_function_calling",
        language="en",
        messages=[
            {"role": "user", "content": query},
            {"role": "assistant", "content": "", "tool_calls": tool_calls},
        ],
        tools=hf_tools,
        system_prompt="You are a helpful AI assistant with access to functions. Call the appropriate tool with valid JSON arguments.",
    )


def fetch_hf_replay_datasets(
    total_replay_target: int,
    token: str | None,
    seed: int = 42,
) -> list[dict]:
    """Stream-sample ~3,800 unique real examples from Hugging Face to prevent forgetting.

    Mix (scaled proportionally to `total_replay_target`):
      - 38% CohereLabs/aya_dataset           (human multilingual chat across 12+ languages)
      - 32% HuggingFaceTB/smoltalk           (general English chat, reasoning & summarization)
      - 16% rajpurkar/squad_v2               (50% grounded Q&A + 50% unanswerable abstention)
      - 14% Salesforce/xlam-function-calling (diverse out-of-distribution JSON function calling)
    """
    if total_replay_target <= 0:
        return []

    from datasets import load_dataset

    rng = random.Random(seed)
    n_aya = int(total_replay_target * 0.38)
    n_smol = int(total_replay_target * 0.32)
    n_squad = int(total_replay_target * 0.16)
    n_xlam = max(0, total_replay_target - (n_aya + n_smol + n_squad))

    collected: list[dict] = []

    # 1. CohereLabs/aya_dataset (multilingual human-annotated replay)
    if n_aya > 0:
        print(f"==> Streaming up to {n_aya} multilingual replay samples from CohereLabs/aya_dataset ...")
        aya_rows: list[dict] = []
        per_lang_cap = max(40, n_aya // 10)
        lang_counts: Counter[str] = Counter()
        for repo_id in ("CohereLabs/aya_dataset", "CohereForAI/aya_dataset"):
            try:
                ds = load_dataset(repo_id, split="train", streaming=True, token=token)
                ds = ds.shuffle(seed=seed, buffer_size=4000)
                for row in ds:
                    rec = normalize_aya_row(row, include_tools_prob=0.25, rng=rng)
                    if rec is None:
                        continue
                    lc = rec["language"]
                    if lang_counts[lc] >= per_lang_cap:
                        continue
                    aya_rows.append(rec)
                    lang_counts[lc] += 1
                    if len(aya_rows) >= n_aya:
                        break
                break
            except Exception as exc:
                print(f"    [WARN] Could not stream {repo_id}: {exc}")
        print(f"    Collected {len(aya_rows)} Aya multilingual samples ({dict(lang_counts.most_common(8))}).")
        collected.extend(aya_rows)

    # 2. HuggingFaceTB/smoltalk (general chat, reasoning & summarization replay)
    if n_smol > 0:
        print(f"==> Streaming up to {n_smol} general chat/reasoning samples from HuggingFaceTB/smoltalk ...")
        smol_rows: list[dict] = []
        for subset in ("everyday-conversations", "smol-summarize", "all"):
            if len(smol_rows) >= n_smol:
                break
            want = (n_smol // 2) if subset != "all" else (n_smol - len(smol_rows))
            try:
                ds = load_dataset("HuggingFaceTB/smoltalk", subset, split="train", streaming=True, token=token)
                ds = ds.shuffle(seed=seed, buffer_size=2000)
                added = 0
                for row in ds:
                    rec = normalize_smoltalk_row(row, include_tools_prob=0.20, rng=rng)
                    if rec is None:
                        continue
                    rec["subkind"] = f"smoltalk_{subset}"
                    smol_rows.append(rec)
                    added += 1
                    if added >= want or len(smol_rows) >= n_smol:
                        break
            except Exception as exc:
                print(f"    [WARN] Could not stream HuggingFaceTB/smoltalk ({subset}): {exc}")
        print(f"    Collected {len(smol_rows)} SmolTalk samples.")
        collected.extend(smol_rows)

    # 3. rajpurkar/squad_v2 (50% grounded Q&A + 50% abstention)
    if n_squad > 0:
        print(f"==> Streaming up to {n_squad} grounded Q&A + abstention samples from rajpurkar/squad_v2 ...")
        squad_rows: list[dict] = []
        pos_cap = n_squad // 2
        neg_cap = n_squad - pos_cap
        pos_n = neg_n = 0
        try:
            ds = load_dataset("rajpurkar/squad_v2", split="train", streaming=True, token=token)
            ds = ds.shuffle(seed=seed, buffer_size=3000)
            for row in ds:
                rec = normalize_squad_row(row)
                if rec is None:
                    continue
                if rec["subkind"] == "squad_v2_grounded" and pos_n < pos_cap:
                    squad_rows.append(rec)
                    pos_n += 1
                elif rec["subkind"] == "squad_v2_abstention" and neg_n < neg_cap:
                    squad_rows.append(rec)
                    neg_n += 1
                if pos_n >= pos_cap and neg_n >= neg_cap:
                    break
        except Exception as exc:
            print(f"    [WARN] Could not stream rajpurkar/squad_v2: {exc}")
        print(f"    Collected {len(squad_rows)} SQuAD v2 samples (grounded={pos_n}, abstention={neg_n}).")
        collected.extend(squad_rows)

    # 4. Salesforce/xlam-function-calling-60k (general JSON tool-use diversity)
    if n_xlam > 0:
        print(f"==> Streaming up to {n_xlam} general function-calling samples from Salesforce/xlam-function-calling-60k ...")
        xlam_rows: list[dict] = []
        try:
            ds = load_dataset("Salesforce/xlam-function-calling-60k", split="train", streaming=True, token=token)
            ds = ds.shuffle(seed=seed, buffer_size=2000)
            for row in ds:
                rec = normalize_xlam_row(row)
                if rec is None:
                    continue
                xlam_rows.append(rec)
                if len(xlam_rows) >= n_xlam:
                    break
        except Exception as exc:
            print(
                f"    [INFO] Skipped Salesforce/xlam-function-calling-60k ({exc}). "
                "Continuing cleanly with Aya + SmolTalk + SQuAD v2 + DocHelper Rust tools."
            )
        print(f"    Collected {len(xlam_rows)} xLAM function-calling samples.")
        collected.extend(xlam_rows)

    return collected


# ===========================================================================
# PART B: DocHelper Native Rust-Engine & Web Tool Generators (4 Pillars)
# ===========================================================================

DIRS = [
    "/storage/emulated/0/Download",
    "/storage/emulated/0/Documents/DocHelper",
    "/storage/emulated/0/Documents/Office",
    "/storage/emulated/0/Download/DocHelper",
]
CLIENTS = [
    "Acme Logistics", "Surya Traders", "Narmada Exports", "Kaveri Foods",
    "Helios Tech", "Vindhya Motors", "Apex Pharma", "Lotus Retail",
    "Deccan Builders", "Godavari Textiles", "Indus Agro", "Metro Clinics",
]
CITIES = [
    "Hyderabad", "Vijayawada", "Visakhapatnam", "Bengaluru", "Chennai",
    "Mumbai", "Pune", "Delhi", "Madrid", "Lyon", "Munich", "Osaka", "Riyadh",
]
PEOPLE = [
    "Ramesh", "Ananya", "Srinivas", "Kavitha", "Vikram", "Priya",
    "Carlos", "Claire", "Lukas", "Yuki", "Omar", "Meera", "Prasad", "Deepa",
]
MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
YEARS = ["2025", "2026", "2027"]

LANG_REPLY = {
    "en": {"done": "Done.", "saved": "Saved file"},
    "te": {"done": "పూర్తయింది.", "saved": "సేవ్ చేసిన ఫైల్"},
    "hi": {"done": "हो गया।", "saved": "सेव की गई फ़ाइल"},
    "ta": {"done": "முடிந்தது.", "saved": "சேமிக்கப்பட்ட கோப்பு"},
    "es": {"done": "Listo.", "saved": "Archivo guardado"},
    "fr": {"done": "Terminé.", "saved": "Fichier enregistré"},
    "de": {"done": "Erledigt.", "saved": "Gespeicherte Datei"},
    "ar": {"done": "تم التنفيذ.", "saved": "الملف المحفوظ"},
    "ja": {"done": "完了しました。", "saved": "保存先ファイル"},
    "kn": {"done": "ಪೂರ್ಣಗೊಂಡಿದೆ.", "saved": "ಉಳಿಸಿದ ಫೈಲ್"},
    "mr": {"done": "पूर्ण झाले.", "saved": "जतन केलेली फाईल"},
    "pt": {"done": "Concluído.", "saved": "Arquivo salvo"},
}


# --- PILLAR 1: INTERNET SEARCH ---

def sample_internet_search(rng: random.Random) -> dict:
    mode = rng.choice(["search_only", "search_and_fetch", "fetch_url", "search_to_word", "search_to_pdf", "search_disabled"])
    topics = [
        ("en", "What is the current RBI policy repo rate in India?", "current RBI policy repo rate India",
         "Reserve Bank of India Policy Rates", "https://rbi.org.in/policy-rates",
         "The RBI Monetary Policy Committee maintains the policy repo rate at 6.00% and SDF rate at 5.75%.",
         "According to the Reserve Bank of India, the current **policy repo rate is 6.00%** (SDF rate: 5.75%)."),
        ("te", "భారతదేశంలో ప్రస్తుతం GST స్లాబ్ రేట్లు ఏమిటి? ఇంటర్నెట్‌లో వెతకండి.", "current India GST tax slab rates",
         "CBIC India GST Rates Overview", "https://cbic-gst.gov.in/gst-goods-services-rates.html",
         "Standard GST slabs in India are 0%, 5%, 12%, 18%, and 28% depending on HSN/SAC category.",
         "వెబ్ శోధన ప్రకారం భారతదేశంలో ప్రధాన GST స్లాబ్ రేట్లు **0%, 5%, 12%, 18%, మరియు 28%**."),
        ("hi", "PDF/A-2b और मानक PDF में क्या अंतर है? ऑनलाइन खोज कर बताएं।", "difference between PDF/A-2b and standard PDF",
         "ISO 19005-2 PDF/A-2b Guide", "https://www.loc.gov/preservation/digital/formats/fdd/fdd000319.shtml",
         "PDF/A-2b enforces embedded fonts, forbids JavaScript and encryption, and adds JPEG2000 & transparency support.",
         "वेब खोज के अनुसार, **PDF/A-2b** (ISO 19005-2) दीर्घकालिक संग्रह के लिए है: इसमें सभी फ़ॉन्ट एम्बेड होते हैं और JavaScript/पासवर्ड वर्जित हैं।"),
        ("ta", "இந்தியாவில் இன்றைய USD முதல் INR மாற்று விகிதத்தை இணையத்தில் தேடுங்கள்.", "USD to INR exchange rate RBI reference",
         "FBIL / RBI USD-INR Reference Rate", "https://fbil.org.in/reference-rates",
         "FBIL reference rate for USD/INR is approximately 84.35 INR per 1 USD.",
         "இணையத் தேடலின் படி, FBIL/RBI குறிப்பு விகிதம் சுமார் **1 USD = ₹84.35** ஆகும்."),
        ("es", "Busca en internet las ventajas de XLOOKUP frente a VLOOKUP en Excel.", "Excel XLOOKUP vs VLOOKUP advantages",
         "Microsoft Support — XLOOKUP Function", "https://support.microsoft.com/excel-xlookup",
         "XLOOKUP searches both directions, defaults to exact match, supports if_not_found, and resists column insertions.",
         "Según la búsqueda web, **XLOOKUP** supera a `VLOOKUP` porque busca en ambas direcciones, usa coincidencia exacta por defecto y soporta `if_not_found`."),
        ("fr", "Cherche sur le web combien de temps conserver les factures commerciales en France.", "durée légale conservation factures France",
         "Service-Public.fr — Conservation des documents", "https://entreprendre.service-public.fr/vosdroits/F10029",
         "Les factures clients et fournisseurs doivent être conservées pendant 10 ans à compter de la clôture de l'exercice.",
         "D'après Service-Public.fr, les factures commerciales en France doivent être conservées pendant **10 ans**."),
        ("de", "Suche im Internet nach den Vorteilen des OpenDocument-Formats (.odt/.ods).", "OpenDocument ODT ODS ISO 26300 Vorteile",
         "ISO/IEC 26300 OpenDocument Overview", "https://www.oasis-open.org/standards#opendocument",
         "OpenDocument (ISO/IEC 26300) is an open, vendor-neutral XML-in-ZIP specification for long-term office interoperability.",
         "Laut Websuche ist **OpenDocument (ISO/IEC 26300)** ein offener, herstellerunabhängiger XML-in-ZIP-Standard."),
        ("ar", "ابحث على الإنترنت عن الفرق بين XLSX و CSV لحفظ الجداول المالية.", "difference between XLSX and CSV financial spreadsheets",
         "Spreadsheet Formats Technical Comparison", "https://docs.oasis-open.org/spreadsheet-formats",
         "XLSX stores multiple sheets, formulas, number formats, and styles in a ZIP XML package; CSV stores plain text only.",
         "وفقاً للبحث، يحفظ **XLSX** أوراقاً متعددة والصيغ والتنسيقات، بينما يحفظ **CSV** قيماً نصية فقط."),
        ("ja", "日本のインボイス制度の適格請求書に必要な記載事項をウェブで検索してください。", "日本 インボイス制度 適格請求書 記載事項",
         "国税庁 — 適格請求書等保存方式", "https://www.nta.go.jp/taxes/shiraberu/zeimokubetsu/shohi/keigenzeiritsu/invoice.htm",
         "適格請求書には登録番号、取引年月日、取引内容、税率ごとの対価と消費税額、宛先事業者名が必要です。",
         "検索結果によると、適格請求書には**登録番号、取引年月日、取引内容、税率ごとの金額・消費税額、宛先事業者名**が必要です。"),
    ]
    lang, user_q, query, title, url, snippet, answer = rng.choice(topics)

    if mode == "search_only":
        return _record(
            "internet_search", "web_search", lang,
            [
                {"role": "user", "content": user_q},
                _call("web_search", {"query": query, "max_results": rng.choice([3, 5])}),
                _tool_out("web_search", {"ok": True, "results": [{"title": title, "url": url, "snippet": snippet}]}),
                {"role": "assistant", "content": answer},
            ],
            APP_TOOLS,
        )

    if mode == "search_and_fetch":
        return _record(
            "internet_search", "web_search_then_fetch", lang,
            [
                {"role": "user", "content": user_q},
                _call("web_search", {"query": query, "max_results": 3}),
                _tool_out("web_search", {"ok": True, "results": [{"title": title, "url": url, "snippet": snippet[:65] + "..."}]}),
                _call("fetch_webpage", {"url": url, "max_chars": 3000}),
                _tool_out("fetch_webpage", {"ok": True, "url": url, "title": title, "text": snippet}),
                {"role": "assistant", "content": f"{answer}\n\nSource: {url}"},
            ],
            APP_TOOLS,
        )

    if mode == "fetch_url":
        p_map = {
            "en": f"Open {url} and give me the main points.",
            "te": f"{url} వెబ్‌పేజీని చదివి ముఖ్య అంశాలు చెప్పండి.",
            "hi": f"{url} को पढ़कर मुख्य बातें हिंदी में बताएं।",
        }
        chosen = lang if lang in p_map else "en"
        return _record(
            "internet_search", "fetch_webpage", chosen,
            [
                {"role": "user", "content": p_map[chosen]},
                _call("fetch_webpage", {"url": url, "max_chars": 4000}),
                _tool_out("fetch_webpage", {"ok": True, "url": url, "title": title, "text": snippet}),
                {"role": "assistant", "content": answer},
            ],
            APP_TOOLS,
        )

    if mode == "search_to_word":
        out_name = f"Web_Brief_{rng.randint(10, 99)}"
        saved = f"/storage/emulated/0/Documents/DocHelper/{out_name}.docx"
        out_lang = lang if lang in ("en", "te", "hi") else "en"
        prompt = {
            "en": f"Search the web for '{query}' and create a Word doc called `{out_name}` with the summary.",
            "te": f"{user_q} ఆ వివరాలతో `{out_name}` అనే కొత్త Word ఫైల్ తయారు చేయండి.",
            "hi": f"{user_q} और इस जानकारी से `{out_name}` नाम की नई Word फ़ाइल बनाएं।",
        }[out_lang]
        return _record(
            "internet_search", "web_search_to_word_create", out_lang,
            [
                {"role": "user", "content": prompt},
                _call("web_search", {"query": query, "max_results": 3}),
                _tool_out("web_search", {"ok": True, "results": [{"title": title, "url": url, "snippet": snippet}]}),
                _call("word_edit", {"action": "create", "output_name": out_name, "paragraphs": [title, snippet, f"Source: {url}"]}),
                _tool_out("word_edit", {"ok": True, "saved_path": saved}),
                {"role": "assistant", "content": f"{answer}\n\n{LANG_REPLY[out_lang]['saved']}: `{saved}`"},
            ],
            APP_TOOLS,
        )

    if mode == "search_to_pdf":
        out_name = f"Web_Report_{rng.randint(10, 99)}"
        docx_path = f"/storage/emulated/0/Documents/DocHelper/{out_name}.docx"
        pdf_path = f"/storage/emulated/0/Documents/DocHelper/{out_name}.pdf"
        return _record(
            "internet_search", "web_search_to_new_pdf", "en",
            [
                {"role": "user", "content": f"Look up '{query}' online and create a new PDF report named `{out_name}`."},
                _call("web_search", {"query": query, "max_results": 3}),
                _tool_out("web_search", {"ok": True, "results": [{"title": title, "url": url, "snippet": snippet}]}),
                _call("word_edit", {"action": "create", "output_name": out_name, "paragraphs": [title, snippet, f"Source: {url}"]}),
                _tool_out("word_edit", {"ok": True, "saved_path": docx_path}),
                _call("word_edit", {"action": "export_pdf", "path": docx_path, "output_name": out_name}),
                _tool_out("word_edit", {"ok": True, "saved_path": pdf_path}),
                {"role": "assistant", "content": f"{answer}\n\nCreated your PDF report via the Rust document & PDF engines:\n- **Saved PDF:** `{pdf_path}`"},
            ],
            APP_TOOLS,
        )

    disabled = {
        "en": "Web search is currently disabled in DocHelper. Please enable the **Web search** toggle in the chat toolbar and ask again.",
        "te": "ప్రస్తుతం DocHelper లో **వెబ్ శోధన** ఆఫ్‌లో ఉంది. దయచేసి చాట్ టూల్‌బార్‌లో వెబ్ శోధన ఆన్ చేసి మళ్లీ అడగండి.",
        "hi": "DocHelper में अभी **वेब सर्च** बंद है। कृपया चैट टूलबार में इसे चालू करें और दोबारा पूछें।",
    }
    d_lang = lang if lang in disabled else "en"
    return _record(
        "internet_search", "web_search_disabled", d_lang,
        [
            {"role": "user", "content": user_q if d_lang == lang else "Search today's fuel prices in Hyderabad."},
            _call("web_search", {"query": query if d_lang == lang else "today petrol price Hyderabad", "max_results": 5}),
            _tool_out("web_search", {"ok": False, "error": "Web search is turned off. Ask the user to enable the Web search toggle."}),
            {"role": "assistant", "content": disabled[d_lang]},
        ],
        APP_TOOLS,
    )


# --- PILLAR 2: DOCUMENT SUMMARIZATION & GROUNDED Q&A (via Rust engines) ---

def sample_summarize_or_qa(rng: random.Random) -> dict:
    mode = rng.choice([
        "find_then_summarize_pdf",
        "summarize_sheet_rust",
        "summarize_docx_rust",
        "summarize_slides_rust",
        "summarize_archive_rust",
        "search_doc_grounded_qa",
        "grounded_qa_abstention",
        "direct_chunk_summary",
    ])
    folder = rng.choice(DIRS)
    client = rng.choice(CLIENTS)
    city = rng.choice(CITIES)
    month = rng.choice(MONTHS)
    year = rng.choice(YEARS)
    amount = rng.randint(12, 95) * 1000
    amount2 = rng.randint(5, 40) * 1000
    total = amount + amount2
    lang = rng.choice(["en", "en", "te", "hi", "ta", "es", "fr", "de", "ar", "ja"])

    if mode == "find_then_summarize_pdf":
        fname = f"{client.replace(' ', '_')}_Invoice_{month}{year}.pdf"
        fpath = f"{folder}/{fname}"
        ask = {
            "en": rng.choice([
                f"Find my {client} invoice PDF and summarize pages 1-2.",
                f"can u locate the {client} bill pdf and give me a quick summary of pages 1-2?",
            ]),
            "te": f"నా {client} ఇన్వాయిస్ PDF ఫైల్ వెతికి 1-2 పేజీల సారాంశం చెప్పండి.",
            "hi": rng.choice([
                f"मेरा {client} इनवॉइस PDF खोजें और पेज 1-2 का सारांश बताएं।",
                f"mera {client} invoice pdf dhundho aur pages 1-2 summarize karo",
            ]),
            "ta": f"எனது {client} இன்வாய்ஸ் PDF கோப்பைக் கண்டறிந்து 1-2 பக்கங்களைச் சுருக்கமாகச் சொல்லுங்கள்.",
            "es": f"Busca el PDF de la factura de {client} y resume las páginas 1-2.",
            "fr": f"Trouve la facture PDF de {client} et résume les pages 1-2.",
            "de": f"Finde die PDF-Rechnung von {client} und fasse die Seiten 1-2 zusammen.",
            "ar": f"ابحث عن فاتورة PDF الخاصة بـ {client} ولخّص الصفحتين 1-2.",
            "ja": f"{client} の請求書PDFを探して1〜2ページを要約してください。",
        }[lang]
        ans = {
            "en": f"**Summary of `{fname}` (Pages 1–2)**\n- **Vendor:** {client} ({city})\n- **Subtotal:** {amount:,} | **Tax/Freight:** {amount2:,} | **Total Due:** **{total:,}**\n- **Due Date:** 28 {month} {year}",
            "te": f"**`{fname}` సారాంశం (పేజీలు 1–2)**\n- **సంస్థ:** {client} ({city})\n- **మొత్తం చెల్లించాల్సినది:** **{total:,}**\n- **గడువు తేదీ:** 28 {month} {year}",
            "hi": f"**`{fname}` सारांश (पेज 1–2)**\n- **वेंडर:** {client} ({city})\n- **कुल देय राशि:** **{total:,}**\n- **अंतिम तिथि:** 28 {month} {year}",
            "ta": f"**`{fname}` சுருக்கம் (பக்கங்கள் 1–2)**\n- **நிறுவனம்:** {client} ({city})\n- **மொத்தத் தொகை:** **{total:,}**\n- **கடைசி தேதி:** 28 {month} {year}",
            "es": f"**Resumen de `{fname}` (Páginas 1–2)**\n- **Proveedor:** {client} ({city})\n- **Total a pagar:** **{total:,}**\n- **Vencimiento:** 28 {month} {year}",
            "fr": f"**Résumé de `{fname}` (Pages 1–2)**\n- **Fournisseur :** {client} ({city})\n- **Montant total :** **{total:,}**\n- **Échéance :** 28 {month} {year}",
            "de": f"**Zusammenfassung von `{fname}` (Seiten 1–2)**\n- **Lieferant:** {client} ({city})\n- **Gesamtbetrag:** **{total:,}**\n- **Fällig am:** 28. {month} {year}",
            "ar": f"**ملخص `{fname}` (الصفحتان 1–2)**\n- **المورد:** {client} ({city})\n- **الإجمالي المستحق:** **{total:,}**\n- **تاريخ الاستحقاق:** 28 {month} {year}",
            "ja": f"**`{fname}` の要約（1〜2ページ）**\n- **取引先:** {client}（{city}）\n- **合計請求額:** **{total:,}**\n- **支払期日:** {year}年{month}28日",
        }[lang]
        return _record(
            "summarize_and_qa", "list_then_read_pdf_summary", lang,
            [
                {"role": "user", "content": ask},
                _call("list_files", {"query": client.split()[0], "kind": "pdf"}),
                _tool_out("list_files", {"ok": True, "files": [{"name": fname, "path": fpath, "kind": "pdf", "size_bytes": 412000}]}),
                _call("read_document", {"path": fpath, "page_range": "1-2"}),
                _tool_out("read_document", {
                    "ok": True, "kind": "pdf", "path": fpath, "pages": 2,
                    "content": f"[Page 1] Invoice from {client}, {city}. Base: {amount}. Tax/Freight: {amount2}.\n[Page 2] Total Due: {total}. Payment due by 28 {month} {year}.",
                }),
                {"role": "assistant", "content": ans},
            ],
            DOC_TOOLS,
        )

    if mode == "summarize_sheet_rust":
        fpath = f"{folder}/Budget_{month}{year}.xlsx"
        sheet = rng.choice(["Expenses", "Sales", "Summary", "Inventory"])
        out_lang = lang if lang in ("en", "te", "hi") else "en"
        ask = {
            "en": f"Read the `{sheet}` sheet in `{fpath}` and summarize the totals.",
            "te": f"`{fpath}` లోని `{sheet}` షీట్ చదివి సారాంశం ఇవ్వండి.",
            "hi": f"`{fpath}` की `{sheet}` शीट पढ़कर सारांश बताएं।",
        }[out_lang]
        ans = {
            "en": f"**`{sheet}` Summary (`Budget_{month}{year}.xlsx`)**\n- **Operations (`B2`):** {amount:,}\n- **Logistics (`B3`):** {amount2:,}\n- **Total (`B4 = SUM(B2:B3)`):** **{total:,}**",
            "te": f"**`{sheet}` సారాంశం (`Budget_{month}{year}.xlsx`)**\n- **ఆపరేషన్స్ (`B2`):** {amount:,}\n- **లాజిస్టిక్స్ (`B3`):** {amount2:,}\n- **మొత్తం (`B4 = SUM(B2:B3)`):** **{total:,}**",
            "hi": f"**`{sheet}` सारांश (`Budget_{month}{year}.xlsx`)**\n- **ऑपरेशंस (`B2`):** {amount:,}\n- **लॉजिस्टिक्स (`B3`):** {amount2:,}\n- **कुल (`B4 = SUM(B2:B3)`):** **{total:,}**",
        }[out_lang]
        return _record(
            "summarize_and_qa", "read_sheet_summary", out_lang,
            [
                {"role": "user", "content": ask},
                _call("read_document", {"path": fpath, "sheet_name": sheet}),
                _tool_out("read_document", {
                    "ok": True, "kind": "sheet", "sheet": sheet,
                    "cells": {"A1": "Item", "B1": "Amount", "A2": "Operations", "B2": str(amount), "A3": "Logistics", "B3": str(amount2), "A4": "Total", "B4": f"{total} (=SUM(B2:B3))"},
                }),
                {"role": "assistant", "content": ans},
            ],
            DOC_TOOLS,
        )

    if mode == "summarize_docx_rust":
        fpath = f"{folder}/Agreement_{client.replace(' ', '_')}.docx"
        notice_days = rng.choice([30, 45, 60, 90])
        return _record(
            "summarize_and_qa", "read_docx_summary", "en",
            [
                {"role": "user", "content": f"Give me a concise summary of `{fpath}`."},
                _call("read_document", {"path": fpath, "max_chars": 6000}),
                _tool_out("read_document", {
                    "ok": True, "kind": "word",
                    "paragraphs": [
                        {"id": 0, "style": "Heading1", "text": f"Service Agreement — {client}"},
                        {"id": 1, "text": f"Annual retainer: {total:,} payable quarterly in {city}."},
                        {"id": 2, "text": f"Termination requires {notice_days} days prior written notice."},
                    ],
                }),
                {"role": "assistant", "content": f"**Summary of `Agreement_{client.replace(' ', '_')}.docx`**\n- **Counterparty:** {client} ({city})\n- **Fee:** {total:,}/year billed quarterly\n- **Termination Notice:** {notice_days} days written notice (Paragraph 2)"},
            ],
            DOC_TOOLS,
        )

    if mode == "summarize_slides_rust":
        fpath = f"{folder}/Deck_{month}{year}.pptx"
        return _record(
            "summarize_and_qa", "read_slides_summary", "en",
            [
                {"role": "user", "content": f"Summarize slides 1-3 in `{fpath}`."},
                _call("read_document", {"path": fpath, "page_range": "1-3"}),
                _tool_out("read_document", {
                    "ok": True, "kind": "slides", "slide_count": 3,
                    "slides": [
                        {"index": 0, "shapes": [{"id": 1, "text": f"{client} {month} {year} Review"}]},
                        {"index": 1, "shapes": [{"id": 2, "text": f"Revenue: {total:,}; Target expansion in {city}."}]},
                        {"index": 2, "shapes": [{"id": 3, "text": "Next steps: finalize vendor contracts and compress report PDFs."}], "notes": "Confirm numbers before Friday."},
                    ],
                }),
                {"role": "assistant", "content": f"**Deck Summary (`Deck_{month}{year}.pptx`, Slides 1–3)**\n- **Topic (Slide 1):** {client} {month} {year} Review\n- **Financials (Slide 2):** Revenue at {total:,}, expanding into {city}\n- **Action Items (Slide 3):** Finalize vendor contracts & compress report PDFs *(Notes: confirm before Friday)*."},
            ],
            DOC_TOOLS,
        )

    if mode == "summarize_archive_rust":
        fpath = f"{folder}/Archive_{month}{year}.zip"
        return _record(
            "summarize_and_qa", "read_archive_summary", "en",
            [
                {"role": "user", "content": f"What files are inside `{fpath}`?"},
                _call("read_document", {"path": fpath}),
                _tool_out("read_document", {
                    "ok": True, "kind": "archive", "entry_count": 4,
                    "entries": [
                        {"name": "README.md", "size": 1240},
                        {"name": "sheets/Q4_Ledger.xlsx", "size": 84200},
                        {"name": "docs/Contract.docx", "size": 52100},
                        {"name": "scans/Bill_01.pdf", "size": 612000},
                    ],
                }),
                {"role": "assistant", "content": f"**Archive Overview: `Archive_{month}{year}.zip`** (4 entries)\n- **Notes:** `README.md` (1.2 KB)\n- **Spreadsheet:** `sheets/Q4_Ledger.xlsx` (82.2 KB)\n- **Word Document:** `docs/Contract.docx` (50.9 KB)\n- **PDF Scan:** `scans/Bill_01.pdf` (597.7 KB)"},
            ],
            DOC_TOOLS,
        )

    if mode == "search_doc_grounded_qa":
        fpath = f"{folder}/Policy_{year}.pdf"
        days = rng.choice([15, 20, 30])
        return _record(
            "summarize_and_qa", "search_document_qa", "en",
            [
                {"role": "user", "content": f"How many reimbursement days are allowed in `{fpath}`?"},
                _call("search_document", {"path": fpath, "query": "reimbursement", "match_case": False}),
                _tool_out("search_document", {
                    "ok": True,
                    "matches": [{"page": 4, "snippet": f"Travel reimbursement claims must be submitted within {days} calendar days with original receipts."}],
                }),
                {"role": "assistant", "content": f"According to `Policy_{year}.pdf` (**Page 4**), travel reimbursement claims must be submitted within **{days} calendar days** with original receipts."},
            ],
            DOC_TOOLS,
        )

    if mode == "grounded_qa_abstention":
        return _record(
            "summarize_and_qa", "grounded_qa_abstention", "en",
            [
                {"role": "user", "content": (
                    f"Retrieved Chunks:\n[Chunk 1 | Report_{year}.pdf | Page 2] Revenue: {total:,}. Headcount: 94.\n"
                    f"[Chunk 2 | Report_{year}.pdf | Page 3] Office location: {city}.\n\n"
                    "Question: What was the net promoter score (NPS) for Q4?"
                )},
                {"role": "assistant", "content": f"The retrieved chunks from `Report_{year}.pdf` (Pages 2–3) report revenue ({total:,}), headcount (94), and office location ({city}), but **do not mention the Q4 Net Promoter Score (NPS)**."},
            ],
            DOC_TOOLS,
        )

    return _record(
        "summarize_and_qa", "direct_chunk_summary", "en",
        [
            {"role": "user", "content": (
                "Summarize this Rust-extracted Excel Markdown table:\n\n"
                f"| Region | Q3 | Q4 |\n| --- | ---: | ---: |\n| {city} | {amount} | {total} |\n| Export | {amount2} | {amount} |"
            )},
            {"role": "assistant", "content": f"**Table Summary**\n- **{city}:** Increased from {amount:,} (Q3) to **{total:,}** (Q4).\n- **Export:** Moved from {amount2:,} (Q3) to **{amount:,}** (Q4)."},
        ],
        DOC_TOOLS,
    )


# --- PILLAR 3: CREATE & MODIFY ALL FILE TYPES (Word, Excel, PPT, PDF, Text/JSON/CSV/HTML/YAML, ZIP) ---

def sample_create_all_file_types(rng: random.Random) -> dict:
    """Dedicated high-variety generator for CREATING every supported file kind from scratch."""
    kind = rng.choice([
        "create_word",
        "create_excel",
        "create_slides",
        "create_pdf_from_word",
        "create_pdf_from_sheet",
        "create_pdf_from_slides",
        "create_text_formats",
        "create_zip_direct",
        "create_zip_via_list",
    ])
    folder = rng.choice(DIRS)
    client = rng.choice(CLIENTS)
    person = rng.choice(PEOPLE)
    city = rng.choice(CITIES)
    month = rng.choice(MONTHS)
    year = rng.choice(YEARS)
    v1 = rng.randint(10, 90) * 500
    v2 = rng.randint(5, 45) * 500
    v3 = rng.randint(2, 20) * 500

    if kind == "create_word":
        doc_kind = rng.choice(["leave", "minutes", "contract", "invoice_letter"])
        lang = rng.choice(["en", "en", "te", "hi", "ta", "es", "fr"])
        out_name = f"{doc_kind.title()}_{client.split()[0]}_{month}{year}"
        saved = f"/storage/emulated/0/Documents/DocHelper/{out_name}.docx"
        if doc_kind == "leave":
            paras = [f"Subject: Leave Application — {person}", "Dear Manager,", f"I request 2 days of earned leave in {month} {year} for family commitments in {city}.", f"Sincerely,\n{person}"]
            ask = {
                "en": f"Create a new Word document `{out_name}` for a 2-day leave application from {person}.",
                "te": f"{person} కోసం 2 రోజుల సెలవు దరఖాస్తుతో `{out_name}` అనే కొత్త Word డాక్యుమెంట్ తయారు చేయండి.",
                "hi": f"{person} के लिए 2 दिन की छुट्टी के आवेदन का नया Word डॉक्यूमेंट `{out_name}` बनाएं।",
                "ta": f"{person} க்கான 2 நாள் விடுப்பு விண்ணப்பத்துடன் `{out_name}` என்ற புதிய Word ஆவணத்தை உருவாக்குங்கள்.",
                "es": f"Crea un nuevo archivo Word `{out_name}` con una solicitud de permiso de 2 días para {person}.",
                "fr": f"Crée un nouveau document Word `{out_name}` pour une demande de congé de 2 jours pour {person}.",
            }[lang]
        elif doc_kind == "minutes":
            paras = [f"Meeting Minutes — {client} ({month} {year})", f"Location: {city} | Chair: {person}", f"1. Approved budget allocation of {v1 + v2:,}.", "2. Action item: circulate signed PDF by Friday."]
            ask = f"Create a Word file named `{out_name}` with meeting minutes for {client} chaired by {person} in {city}."
            lang = "en"
        elif doc_kind == "contract":
            paras = [f"Service Agreement — {client}", f"Effective {month} {year} in {city}.", f"Scope: Annual support at {v1 + v2:,} billed quarterly.", "Termination: 30 days prior written notice."]
            ask = f"Make a new .docx contract named `{out_name}` for {client} ({v1 + v2:,}/yr, 30-day notice)."
            lang = "en"
        else:
            paras = [f"Payment Reminder — {client}", f"Dear {person},", f"Friendly reminder that invoice balance of {v1:,} for {month} {year} is due this week.", "Thank you."]
            ask = f"Draft and save a new Word payment reminder `{out_name}` for {client} ({v1:,})."
            lang = "en"
        return _record(
            "create_and_modify", f"create_word_{doc_kind}", lang,
            [
                {"role": "user", "content": ask},
                _call("word_edit", {"action": "create", "output_name": out_name, "paragraphs": paras}),
                _tool_out("word_edit", {"ok": True, "saved_path": saved}),
                {"role": "assistant", "content": f"{LANG_REPLY[lang]['done']} {LANG_REPLY[lang]['saved']}: `{saved}`"},
            ],
            DOC_TOOLS,
        )

    if kind == "create_excel":
        sheet_kind = rng.choice(["budget", "gst_invoice", "payroll"])
        out_name = f"{sheet_kind.title()}_{month}_{year}"
        saved = f"/storage/emulated/0/Documents/DocHelper/{out_name}.xlsx"
        lang = rng.choice(["en", "en", "te", "hi"])
        if sheet_kind == "budget":
            cells = [
                {"ref": "A1", "value": "Category"}, {"ref": "B1", "value": "Amount"},
                {"ref": "A2", "value": "Rent"}, {"ref": "B2", "value": str(v1)},
                {"ref": "A3", "value": "Utilities"}, {"ref": "B3", "value": str(v2)},
                {"ref": "A4", "value": "Supplies"}, {"ref": "B4", "value": str(v3)},
                {"ref": "A5", "value": "Total"}, {"ref": "B5", "value": "=SUM(B2:B4)"},
                {"ref": "A6", "value": "Average"}, {"ref": "B6", "value": "=AVERAGE(B2:B4)"},
            ]
            ask = {
                "en": f"Create a new Excel spreadsheet `{out_name}` with Rent ({v1}), Utilities ({v2}), Supplies ({v3}), plus SUM and AVERAGE formulas.",
                "te": f"అద్దె ({v1}), కరెంట్ ({v2}), సామాగ్రి ({v3}) మరియు SUM, AVERAGE ఫార్ములాలతో `{out_name}` అనే కొత్త Excel ఫైల్ తయారు చేయండి.",
                "hi": f"किराया ({v1}), बिजली ({v2}), सामान ({v3}) और SUM, AVERAGE फ़ॉर्मूलों के साथ `{out_name}` नाम की नई Excel फ़ाइल बनाएं।",
            }[lang]
            recalc = {"B5": str(v1 + v2 + v3)}
        elif sheet_kind == "gst_invoice":
            lang = "en"
            cells = [
                {"ref": "A1", "value": "Item"}, {"ref": "B1", "value": "Base"}, {"ref": "C1", "value": "GST_18%"}, {"ref": "D1", "value": "Total"},
                {"ref": "A2", "value": f"{client} Order"}, {"ref": "B2", "value": str(v1)}, {"ref": "C2", "value": "=B2*0.18"}, {"ref": "D2", "value": "=B2+C2"},
            ]
            ask = f"Create a new Excel GST invoice sheet `{out_name}` for {client} with base amount {v1}, 18% GST formula (`=B2*0.18`), and total (`=B2+C2`)."
            recalc = {"C2": f"{v1 * 0.18:.2f}", "D2": f"{v1 * 1.18:.2f}"}
        else:
            lang = "en"
            cells = [
                {"ref": "A1", "value": "Employee"}, {"ref": "B1", "value": "Base"}, {"ref": "C1", "value": "Bonus"}, {"ref": "D1", "value": "Net"},
                {"ref": "A2", "value": person}, {"ref": "B2", "value": str(v1)}, {"ref": "C2", "value": str(v3)}, {"ref": "D2", "value": "=B2+C2"},
            ]
            ask = f"Make a new Excel payroll file `{out_name}` for {person} (Base {v1}, Bonus {v3}, Net `=B2+C2`)."
            recalc = {"D2": str(v1 + v3)}
        return _record(
            "create_and_modify", f"create_sheet_{sheet_kind}", lang,
            [
                {"role": "user", "content": ask},
                _call("sheet_edit", {"action": "create", "name": f"{month}_{year}", "output_name": out_name, "cells": cells}),
                _tool_out("sheet_edit", {"ok": True, "saved_path": saved, "recalculated": recalc}),
                {"role": "assistant", "content": f"{LANG_REPLY[lang]['done']} Recalculated: {recalc}.\n- **{LANG_REPLY[lang]['saved']}:** `{saved}`"},
            ],
            DOC_TOOLS,
        )

    if kind == "create_slides":
        out_name = f"{client.split()[0]}_Deck_{month}{year}"
        saved = f"/storage/emulated/0/Documents/DocHelper/{out_name}.pptx"
        lang = rng.choice(["en", "en", "te", "hi"])
        ask = {
            "en": f"Create a 3-slide PowerPoint presentation `{out_name}` for {client}: Overview, Budget ({v1 + v2:,}), and Next Steps.",
            "te": f"{client} కోసం 3 స్లైడ్‌లతో (Overview, Budget {v1 + v2:,}, Next Steps) `{out_name}` అనే కొత్త PowerPoint తయారు చేయండి.",
            "hi": f"{client} के लिए 3 स्लाइड्स (Overview, Budget {v1 + v2:,}, Next Steps) वाला नया PowerPoint `{out_name}` बनाएं।",
        }[lang]
        return _record(
            "create_and_modify", "create_slides_deck", lang,
            [
                {"role": "user", "content": ask},
                _call("slide_edit", {
                    "action": "create",
                    "output_name": out_name,
                    "slides": [
                        {"title": f"{client} — {month} {year} Overview", "body": f"Expansion plan across {city}.", "notes": "Introduce team."},
                        {"title": "Budget Breakdown", "body": f"Operations: {v1:,}\nLogistics: {v2:,}\nTotal: {v1 + v2:,}", "notes": "Highlight savings."},
                        {"title": "Next Steps", "body": f"Sign-off by {person}\nExport final report PDF", "notes": "Confirm timeline."},
                    ],
                }),
                _tool_out("slide_edit", {"ok": True, "saved_path": saved}),
                {"role": "assistant", "content": f"{LANG_REPLY[lang]['done']} (3 slides)\n- **{LANG_REPLY[lang]['saved']}:** `{saved}`"},
            ],
            DOC_TOOLS,
        )

    if kind == "create_pdf_from_word":
        out_name = f"Notice_{client.split()[0]}_{month}{year}"
        docx_path = f"/storage/emulated/0/Documents/DocHelper/{out_name}.docx"
        pdf_path = f"/storage/emulated/0/Documents/DocHelper/{out_name}.pdf"
        lang = rng.choice(["en", "en", "te", "hi"])
        ask = {
            "en": f"Create a brand-new PDF document named `{out_name}` summarizing {client}'s {month} {year} fee of {v1:,} for {city}.",
            "te": f"{client} కోసం {city} లో {v1:,} ఫీజు వివరాలతో `{out_name}` అనే కొత్త PDF ఫైల్ తయారు చేయండి.",
            "hi": f"{client} के लिए {city} में {v1:,} शुल्क के विवरण के साथ `{out_name}` नाम की नई PDF फ़ाइल बनाएं।",
        }[lang]
        return _record(
            "create_and_modify", "create_new_pdf_via_word", lang,
            [
                {"role": "user", "content": ask},
                _call("word_edit", {
                    "action": "create",
                    "output_name": out_name,
                    "paragraphs": [f"{client} — Official Notice ({month} {year})", f"Branch: {city}", f"Approved Amount: {v1:,}", f"Authorized by: {person}"],
                }),
                _tool_out("word_edit", {"ok": True, "saved_path": docx_path}),
                _call("word_edit", {"action": "export_pdf", "path": docx_path, "output_name": out_name}),
                _tool_out("word_edit", {"ok": True, "saved_path": pdf_path}),
                {"role": "assistant", "content": f"{LANG_REPLY[lang]['done']} {LANG_REPLY[lang]['saved']}: `{pdf_path}`"},
            ],
            DOC_TOOLS,
        )

    if kind == "create_pdf_from_sheet":
        out_name = f"Bill_Table_{month}{year}"
        xlsx_path = f"/storage/emulated/0/Documents/DocHelper/{out_name}.xlsx"
        pdf_path = f"/storage/emulated/0/Documents/DocHelper/{out_name}.pdf"
        return _record(
            "create_and_modify", "create_new_pdf_via_sheet", "en",
            [
                {"role": "user", "content": f"Create a new PDF invoice table `{out_name}` for {client} with Consulting ({v1}) and Travel ({v2}) totaling `=SUM(B2:B3)`."},
                _call("sheet_edit", {
                    "action": "create",
                    "name": "Invoice",
                    "output_name": out_name,
                    "cells": [
                        {"ref": "A1", "value": "Item"}, {"ref": "B1", "value": "Amount"},
                        {"ref": "A2", "value": "Consulting"}, {"ref": "B2", "value": str(v1)},
                        {"ref": "A3", "value": "Travel"}, {"ref": "B3", "value": str(v2)},
                        {"ref": "A4", "value": "Total"}, {"ref": "B4", "value": "=SUM(B2:B3)"},
                    ],
                }),
                _tool_out("sheet_edit", {"ok": True, "saved_path": xlsx_path, "recalculated": {"B4": str(v1 + v2)}}),
                _call("sheet_edit", {"action": "export_pdf", "path": xlsx_path, "output_name": out_name}),
                _tool_out("sheet_edit", {"ok": True, "saved_path": pdf_path}),
                {"role": "assistant", "content": f"Created the calculated invoice table (Total: **{v1 + v2:,}**) and exported it to PDF.\n- **Saved PDF:** `{pdf_path}`"},
            ],
            DOC_TOOLS,
        )

    if kind == "create_pdf_from_slides":
        out_name = f"Handout_{month}{year}"
        pptx_path = f"/storage/emulated/0/Documents/DocHelper/{out_name}.pptx"
        pdf_path = f"/storage/emulated/0/Documents/DocHelper/{out_name}.pdf"
        return _record(
            "create_and_modify", "create_new_pdf_via_slides", "en",
            [
                {"role": "user", "content": f"Make a 2-slide PDF presentation handout named `{out_name}` for {client} in {city}."},
                _call("slide_edit", {
                    "action": "create",
                    "output_name": out_name,
                    "slides": [
                        {"title": f"{client} Briefing", "body": f"{month} {year} — {city}"},
                        {"title": "Key Figures", "body": f"Target Budget: {v1 + v2:,}\nOwner: {person}"},
                    ],
                }),
                _tool_out("slide_edit", {"ok": True, "saved_path": pptx_path}),
                _call("slide_edit", {"action": "export_pdf", "path": pptx_path, "output_name": out_name}),
                _tool_out("slide_edit", {"ok": True, "saved_path": pdf_path}),
                {"role": "assistant", "content": f"Built the 2-slide deck and exported it as a PDF handout.\n- **Saved PDF:** `{pdf_path}`"},
            ],
            DOC_TOOLS,
        )

    if kind == "create_text_formats":
        ext, fname, content, ask = rng.choice([
            ("md", f"checklist_{month.lower()}.md", f"# {client} Checklist\n- [ ] Verify {month} totals\n- [ ] Export PDF\n",
             f"Create a Markdown checklist file `checklist_{month.lower()}.md` for {client}."),
            ("json", f"client_{month.lower()}.json", json.dumps({"client": client, "city": city, "budget": v1, "owner": person}, indent=2),
             f"Create a JSON file `client_{month.lower()}.json` storing client {client}, city {city}, budget {v1}, and owner {person}."),
            ("csv", f"expenses_{month.lower()}.csv", f"Item,Amount\nRent,{v1}\nUtilities,{v2}\n",
             f"Create a CSV file `expenses_{month.lower()}.csv` with Rent={v1} and Utilities={v2}."),
            ("yaml", f"config_{month.lower()}.yaml", f"client: {client}\ncity: {city}\nmonth: {month}\n",
             f"Create a YAML config file `config_{month.lower()}.yaml` for {client} in {city}."),
            ("html", f"summary_{month.lower()}.html", f"<!doctype html><html><body><h1>{client}</h1><p>Total: {v1 + v2:,}</p></body></html>",
             f"Create an HTML summary page `summary_{month.lower()}.html` for {client} showing total {v1 + v2:,}."),
            ("txt", f"notes_{month.lower()}.txt", f"{client} Notes ({month} {year})\nOwner: {person}\nCity: {city}\n",
             f"Create a plain text note `notes_{month.lower()}.txt` for {client} ({person}, {city})."),
        ])
        saved = f"/storage/emulated/0/Documents/DocHelper/{fname}"
        return _record(
            "create_and_modify", f"create_text_{ext}", "en",
            [
                {"role": "user", "content": ask},
                _call("text_edit", {"action": "create", "output_name": fname, "text": content}),
                _tool_out("text_edit", {"ok": True, "saved_path": saved}),
                {"role": "assistant", "content": f"Created `{fname}` via the Rust text engine.\n- **Saved file:** `{saved}`"},
            ],
            DOC_TOOLS,
        )

    if kind == "create_zip_direct":
        p1 = f"{folder}/Report_{month}{year}.pdf"
        p2 = f"{folder}/Accounts_{month}{year}.xlsx"
        zname = f"{client.split()[0]}_{month}{year}"
        saved = f"/storage/emulated/0/Documents/DocHelper/{zname}.zip"
        return _record(
            "create_and_modify", "create_zip_direct", "en",
            [
                {"role": "user", "content": f"Create a ZIP archive named `{zname}` with `{p1}` and `{p2}`."},
                _call("archive_edit", {"action": "create_zip", "paths": [p1, p2], "output_name": zname}),
                _tool_out("archive_edit", {"ok": True, "saved_path": saved, "entries": 2}),
                {"role": "assistant", "content": f"Created ZIP archive with 2 files.\n- **Saved file:** `{saved}`"},
            ],
            DOC_TOOLS,
        )

    # create_zip_via_list (user doesn't supply exact paths)
    p1 = f"{folder}/{client.split()[0]}_{month}.pdf"
    p2 = f"{folder}/{client.split()[0]}_{month}.xlsx"
    zname = f"{client.split()[0]}_{month}_Pack"
    saved = f"/storage/emulated/0/Documents/DocHelper/{zname}.zip"
    return _record(
        "create_and_modify", "list_then_create_zip", "en",
        [
            {"role": "user", "content": f"Find my {client.split()[0]} files for {month} and zip them into `{zname}`."},
            _call("list_files", {"query": client.split()[0]}),
            _tool_out("list_files", {"ok": True, "files": [{"name": Path(p1).name, "path": p1}, {"name": Path(p2).name, "path": p2}]}),
            _call("archive_edit", {"action": "create_zip", "paths": [p1, p2], "output_name": zname}),
            _tool_out("archive_edit", {"ok": True, "saved_path": saved, "entries": 2}),
            {"role": "assistant", "content": f"Found 2 matching files and packed them into `{saved}`."},
        ],
        DOC_TOOLS,
    )


def sample_modify_all_file_types(rng: random.Random) -> dict:
    """Generator covering ALL remaining modify/export actions across all 6 Rust edit engines."""
    engine = rng.choice(["word", "sheet", "slide", "pdf", "text", "archive"])
    folder = rng.choice(DIRS)
    client = rng.choice(CLIENTS)
    person = rng.choice(PEOPLE)
    city = rng.choice(CITIES)
    month = rng.choice(MONTHS)
    year = rng.choice(YEARS)
    val1 = rng.randint(10, 80) * 500
    val2 = rng.randint(5, 40) * 500

    if engine == "word":
        action = rng.choice(["replace_all", "set_paragraph", "append_paragraph", "delete_block", "insert_table", "export_pdf"])
        fpath = f"{folder}/Letter_{client.split()[0]}.docx"
        if action == "replace_all":
            return _record("create_and_modify", "word_replace_all", "en", [
                {"role": "user", "content": f"Replace '2025' with '{year}' everywhere in `{fpath}`."},
                _call("word_edit", {"action": "replace_all", "path": fpath, "find": "2025", "replace": year, "match_case": False}),
                _tool_out("word_edit", {"ok": True, "replacements": 4, "saved_path": fpath}),
                {"role": "assistant", "content": f"Replaced 4 occurrences of `2025` with `{year}` in `{fpath}`."},
            ], DOC_TOOLS)
        if action == "set_paragraph":
            new_line = f"Delivery confirmed to {city} branch by 20 {month} {year}."
            return _record("create_and_modify", "word_read_then_set_paragraph", "en", [
                {"role": "user", "content": f"Update the delivery paragraph in `{fpath}` to: '{new_line}'"},
                _call("read_document", {"path": fpath}),
                _tool_out("read_document", {"ok": True, "kind": "word", "paragraphs": [{"id": 0, "text": f"Dispatch — {client}"}, {"id": 1, "text": "Delivery pending."}]}),
                _call("word_edit", {"action": "set_paragraph", "path": fpath, "para_id": 1, "text": new_line}),
                _tool_out("word_edit", {"ok": True, "saved_path": fpath}),
                {"role": "assistant", "content": f"Updated paragraph `1` in `{fpath}` and saved in place."},
            ], DOC_TOOLS)
        if action == "append_paragraph":
            line = f"Approved by {person} ({city})."
            return _record("create_and_modify", "word_append_paragraph", "en", [
                {"role": "user", "content": f"Append '{line}' at the end of `{fpath}`."},
                _call("word_edit", {"action": "append_paragraph", "path": fpath, "text": line, "style": "Normal"}),
                _tool_out("word_edit", {"ok": True, "saved_path": fpath}),
                {"role": "assistant", "content": f"Appended \"{line}\" to `{fpath}` and saved."},
            ], DOC_TOOLS)
        if action == "delete_block":
            return _record("create_and_modify", "word_delete_block", "en", [
                {"role": "user", "content": f"Remove the DRAFT warning line from `{fpath}`."},
                _call("read_document", {"path": fpath}),
                _tool_out("read_document", {"ok": True, "kind": "word", "paragraphs": [{"id": 0, "text": "Title"}, {"id": 1, "text": "DRAFT ONLY"}, {"id": 2, "text": "Body"}]}),
                _call("word_edit", {"action": "delete_block", "path": fpath, "para_id": 1}),
                _tool_out("word_edit", {"ok": True, "saved_path": fpath}),
                {"role": "assistant", "content": f"Removed block `1` (`DRAFT ONLY`) from `{fpath}` and saved."},
            ], DOC_TOOLS)
        if action == "insert_table":
            return _record("create_and_modify", "word_insert_table", "en", [
                {"role": "user", "content": f"Insert a 4x3 table after paragraph 1 in `{fpath}`."},
                _call("word_edit", {"action": "insert_table", "path": fpath, "para_id": 1, "rows": 4, "cols": 3}),
                _tool_out("word_edit", {"ok": True, "saved_path": fpath}),
                {"role": "assistant", "content": f"Inserted a 4×3 table after paragraph `1` in `{fpath}`."},
            ], DOC_TOOLS)
        pdf_out = f"/storage/emulated/0/Documents/DocHelper/Letter_{client.split()[0]}.pdf"
        return _record("create_and_modify", "word_export_pdf", "en", [
            {"role": "user", "content": f"Convert `{fpath}` to PDF."},
            _call("word_edit", {"action": "export_pdf", "path": fpath, "output_name": f"Letter_{client.split()[0]}"}),
            _tool_out("word_edit", {"ok": True, "saved_path": pdf_out}),
            {"role": "assistant", "content": f"Exported `{fpath}` to PDF: `{pdf_out}`."},
        ], DOC_TOOLS)

    if engine == "sheet":
        action = rng.choice(["set_cells", "insert_rows", "delete_rows", "insert_cols", "delete_cols", "add_sheet", "rename_sheet", "export_pdf"])
        fpath = f"{folder}/Accounts_{month}{year}.xlsx"
        if action == "set_cells":
            return _record("create_and_modify", "sheet_set_cells", "en", [
                {"role": "user", "content": f"In `{fpath}`, set B2={val1}, B3={val2}, and B4=`=SUM(B2:B3)`."},
                _call("sheet_edit", {"action": "set_cells", "path": fpath, "sheet_index": 0, "cells": [{"ref": "B2", "value": str(val1)}, {"ref": "B3", "value": str(val2)}, {"ref": "B4", "value": "=SUM(B2:B3)"}]}),
                _tool_out("sheet_edit", {"ok": True, "saved_path": fpath, "changed": {"B4": str(val1 + val2)}}),
                {"role": "assistant", "content": f"Updated `B2:B4` in `{fpath}`. New total in `B4`: **{val1 + val2:,}**."},
            ], DOC_TOOLS)
        if action in ("insert_rows", "delete_rows", "insert_cols", "delete_cols"):
            idx, cnt = rng.randint(1, 5), rng.choice([1, 2])
            return _record("create_and_modify", f"sheet_{action}", "en", [
                {"role": "user", "content": f"In `{fpath}`, {action.replace('_', ' ')} ({cnt}) at index {idx}."},
                _call("sheet_edit", {"action": action, "path": fpath, "sheet_index": 0, "at": idx, "count": cnt}),
                _tool_out("sheet_edit", {"ok": True, "saved_path": fpath}),
                {"role": "assistant", "content": f"Applied `{action}` (count={cnt}, at={idx}) in `{fpath}`."},
            ], DOC_TOOLS)
        if action in ("add_sheet", "rename_sheet"):
            sname = f"{month}_{city[:4]}"
            return _record("create_and_modify", f"sheet_{action}", "en", [
                {"role": "user", "content": f"{'Add sheet' if action == 'add_sheet' else 'Rename sheet 0 to'} `{sname}` in `{fpath}`."},
                _call("sheet_edit", {"action": action, "path": fpath, "sheet_index": 0, "name": sname}),
                _tool_out("sheet_edit", {"ok": True, "saved_path": fpath}),
                {"role": "assistant", "content": f"Applied `{action}` (`{sname}`) in `{fpath}`."},
            ], DOC_TOOLS)
        pdf_out = f"/storage/emulated/0/Documents/DocHelper/Accounts_{month}{year}.pdf"
        return _record("create_and_modify", "sheet_export_pdf", "en", [
            {"role": "user", "content": f"Export `{fpath}` as PDF."},
            _call("sheet_edit", {"action": "export_pdf", "path": fpath, "output_name": f"Accounts_{month}{year}"}),
            _tool_out("sheet_edit", {"ok": True, "saved_path": pdf_out}),
            {"role": "assistant", "content": f"Exported `{fpath}` to PDF: `{pdf_out}`."},
        ], DOC_TOOLS)

    if engine == "slide":
        action = rng.choice(["set_shape_text", "add_text_box", "add_slide", "delete_slide", "move_slide", "set_notes", "export_pdf"])
        fpath = f"{folder}/Review_{month}{year}.pptx"
        if action == "set_shape_text":
            return _record("create_and_modify", "slide_set_shape_text", "en", [
                {"role": "user", "content": f"Change slide 1's title in `{fpath}` to '{client} Q4 Results'."},
                _call("read_document", {"path": fpath, "page_range": "1"}),
                _tool_out("read_document", {"ok": True, "kind": "slides", "slides": [{"index": 0, "shapes": [{"id": 4, "text": "Draft Title"}]}]}),
                _call("slide_edit", {"action": "set_shape_text", "path": fpath, "slide_index": 0, "shape_id": 4, "paragraphs": [f"{client} Q4 Results"]}),
                _tool_out("slide_edit", {"ok": True, "saved_path": fpath}),
                {"role": "assistant", "content": f"Updated shape `4` on Slide 1 of `{fpath}` and saved."},
            ], DOC_TOOLS)
        if action == "add_text_box":
            return _record("create_and_modify", "slide_add_text_box", "en", [
                {"role": "user", "content": f"Add a text box 'Confidential — {year}' on slide 1 of `{fpath}`."},
                _call("slide_edit", {"action": "add_text_box", "path": fpath, "slide_index": 0, "text": f"Confidential — {year}"}),
                _tool_out("slide_edit", {"ok": True, "saved_path": fpath}),
                {"role": "assistant", "content": f"Added the text box to Slide 1 of `{fpath}`."},
            ], DOC_TOOLS)
        if action == "add_slide":
            return _record("create_and_modify", "slide_add_slide", "en", [
                {"role": "user", "content": f"Add a slide titled 'Next Steps' to `{fpath}`."},
                _call("slide_edit", {"action": "add_slide", "path": fpath, "title": "Next Steps", "text": f"Owner: {person}"}),
                _tool_out("slide_edit", {"ok": True, "saved_path": fpath}),
                {"role": "assistant", "content": f"Added slide **Next Steps** to `{fpath}`."},
            ], DOC_TOOLS)
        if action == "delete_slide":
            return _record("create_and_modify", "slide_delete_slide", "en", [
                {"role": "user", "content": f"Delete slide 3 (index 2) from `{fpath}`."},
                _call("slide_edit", {"action": "delete_slide", "path": fpath, "slide_index": 2}),
                _tool_out("slide_edit", {"ok": True, "saved_path": fpath}),
                {"role": "assistant", "content": f"Deleted slide 3 from `{fpath}`."},
            ], DOC_TOOLS)
        if action == "move_slide":
            return _record("create_and_modify", "slide_move_slide", "en", [
                {"role": "user", "content": f"Move slide 4 (index 3) to position 2 (index 1) in `{fpath}`."},
                _call("slide_edit", {"action": "move_slide", "path": fpath, "slide_index": 3, "to_index": 1}),
                _tool_out("slide_edit", {"ok": True, "saved_path": fpath}),
                {"role": "assistant", "content": f"Reordered slides in `{fpath}` and saved."},
            ], DOC_TOOLS)
        if action == "set_notes":
            return _record("create_and_modify", "slide_set_notes", "en", [
                {"role": "user", "content": f"Set speaker notes on slide 2 (index 1) of `{fpath}` to 'Emphasize {city} growth.'"},
                _call("slide_edit", {"action": "set_notes", "path": fpath, "slide_index": 1, "text": f"Emphasize {city} growth."}),
                _tool_out("slide_edit", {"ok": True, "saved_path": fpath}),
                {"role": "assistant", "content": f"Updated speaker notes on Slide 2 of `{fpath}`."},
            ], DOC_TOOLS)
        pdf_out = f"/storage/emulated/0/Documents/DocHelper/Review_{month}{year}.pdf"
        return _record("create_and_modify", "slide_export_pdf", "en", [
            {"role": "user", "content": f"Export `{fpath}` to PDF."},
            _call("slide_edit", {"action": "export_pdf", "path": fpath, "output_name": f"Review_{month}{year}"}),
            _tool_out("slide_edit", {"ok": True, "saved_path": pdf_out}),
            {"role": "assistant", "content": f"Exported `{fpath}` to PDF: `{pdf_out}`."},
        ], DOC_TOOLS)

    if engine == "pdf":
        action = rng.choice(["merge", "extract_pages", "delete_pages", "rotate_pages", "reorder_pages", "compress", "set_metadata", "protect"])
        fpath = f"{folder}/Scan_{month}{year}.pdf"
        fpath2 = f"{folder}/Annex_{month}{year}.pdf"
        if action == "merge":
            out_name = f"Combined_{month}{year}"
            saved = f"/storage/emulated/0/Documents/DocHelper/{out_name}.pdf"
            return _record("create_and_modify", "pdf_merge", "en", [
                {"role": "user", "content": f"Merge `{fpath}` and `{fpath2}` into `{out_name}`."},
                _call("pdf_edit", {"action": "merge", "paths": [fpath, fpath2], "output_name": out_name}),
                _tool_out("pdf_edit", {"ok": True, "saved_path": saved, "pages": 8}),
                {"role": "assistant", "content": f"Merged both PDFs (8 pages) -> `{saved}`."},
            ], DOC_TOOLS)
        if action == "extract_pages":
            saved = f"/storage/emulated/0/Documents/DocHelper/Extract_{month}{year}.pdf"
            return _record("create_and_modify", "pdf_extract_pages", "en", [
                {"role": "user", "content": f"Extract pages 1-3 from `{fpath}` as `Extract_{month}{year}`."},
                _call("pdf_edit", {"action": "extract_pages", "path": fpath, "pages": "1-3", "output_name": f"Extract_{month}{year}"}),
                _tool_out("pdf_edit", {"ok": True, "saved_path": saved}),
                {"role": "assistant", "content": f"Extracted pages 1–3 -> `{saved}`."},
            ], DOC_TOOLS)
        if action == "delete_pages":
            return _record("create_and_modify", "pdf_delete_pages", "en", [
                {"role": "user", "content": f"Delete page 4 from `{fpath}`."},
                _call("pdf_edit", {"action": "delete_pages", "path": fpath, "pages": "4"}),
                _tool_out("pdf_edit", {"ok": True, "saved_path": fpath}),
                {"role": "assistant", "content": f"Deleted page 4 from `{fpath}`."},
            ], DOC_TOOLS)
        if action == "rotate_pages":
            deg = rng.choice([90, 180, 270])
            return _record("create_and_modify", "pdf_rotate_pages", "en", [
                {"role": "user", "content": f"Rotate pages 1-2 of `{fpath}` by {deg} degrees."},
                _call("pdf_edit", {"action": "rotate_pages", "path": fpath, "pages": "1-2", "degrees": deg}),
                _tool_out("pdf_edit", {"ok": True, "saved_path": fpath}),
                {"role": "assistant", "content": f"Rotated pages 1–2 of `{fpath}` by {deg}°."},
            ], DOC_TOOLS)
        if action == "reorder_pages":
            return _record("create_and_modify", "pdf_reorder_pages", "en", [
                {"role": "user", "content": f"Reorder `{fpath}` pages to `3,1,2`."},
                _call("pdf_edit", {"action": "reorder_pages", "path": fpath, "order": "3,1,2"}),
                _tool_out("pdf_edit", {"ok": True, "saved_path": fpath}),
                {"role": "assistant", "content": f"Reordered pages of `{fpath}` to `3,1,2`."},
            ], DOC_TOOLS)
        if action == "compress":
            lvl = rng.choice(["light", "recommended", "strong"])
            saved = f"/storage/emulated/0/Documents/DocHelper/Scan_{month}{year}_small.pdf"
            return _record("create_and_modify", "pdf_compress", "en", [
                {"role": "user", "content": f"Compress `{fpath}` with `{lvl}` compression as `Scan_{month}{year}_small`."},
                _call("pdf_edit", {"action": "compress", "path": fpath, "level": lvl, "output_name": f"Scan_{month}{year}_small"}),
                _tool_out("pdf_edit", {"ok": True, "saved_path": saved, "before_kb": 4600, "after_kb": 980}),
                {"role": "assistant", "content": f"Compressed `{fpath}` ({lvl}): 4.6 MB → 0.98 MB (`{saved}`)."},
            ], DOC_TOOLS)
        if action == "set_metadata":
            return _record("create_and_modify", "pdf_set_metadata", "en", [
                {"role": "user", "content": f"Set PDF title '{client} Report' and author '{person}' on `{fpath}`."},
                _call("pdf_edit", {"action": "set_metadata", "path": fpath, "title": f"{client} Report", "author": person, "subject": f"{month} {year}"}),
                _tool_out("pdf_edit", {"ok": True, "saved_path": fpath}),
                {"role": "assistant", "content": f"Updated PDF metadata on `{fpath}`."},
            ], DOC_TOOLS)
        pw = f"Doc{rng.randint(1000, 9999)}"
        saved = f"/storage/emulated/0/Documents/DocHelper/Scan_{month}{year}_locked.pdf"
        return _record("create_and_modify", "pdf_protect", "en", [
            {"role": "user", "content": f"Lock `{fpath}` with password `{pw}`."},
            _call("pdf_edit", {"action": "protect", "path": fpath, "user_password": pw, "output_name": f"Scan_{month}{year}_locked"}),
            _tool_out("pdf_edit", {"ok": True, "saved_path": saved}),
            {"role": "assistant", "content": f"Password-protected `{fpath}` -> `{saved}`."},
        ], DOC_TOOLS)

    if engine == "text":
        action = rng.choice(["replace_all", "set_text", "append", "format_json"])
        fpath = f"{folder}/config_{month.lower()}.json" if action == "format_json" else f"{folder}/notes_{month.lower()}.md"
        if action == "format_json":
            indent = rng.choice([2, 0])
            return _record("create_and_modify", "text_format_json", "en", [
                {"role": "user", "content": f"{'Pretty-print' if indent == 2 else 'Minify'} `{fpath}`."},
                _call("text_edit", {"action": "format_json", "path": fpath, "indent": indent}),
                _tool_out("text_edit", {"ok": True, "saved_path": fpath}),
                {"role": "assistant", "content": f"Formatted `{fpath}` with `indent={indent}`."},
            ], DOC_TOOLS)
        if action == "replace_all":
            return _record("create_and_modify", "text_replace_all", "en", [
                {"role": "user", "content": f"Replace 'TBD' with '{city}' in `{fpath}`."},
                _call("text_edit", {"action": "replace_all", "path": fpath, "find": "TBD", "replace": city, "match_case": True}),
                _tool_out("text_edit", {"ok": True, "replacements": 3, "saved_path": fpath}),
                {"role": "assistant", "content": f"Replaced 3 occurrences of `TBD` with `{city}` in `{fpath}`."},
            ], DOC_TOOLS)
        if action == "set_text":
            return _record("create_and_modify", "text_set_text", "en", [
                {"role": "user", "content": f"Replace the text of `{fpath}` with a meeting header for {person}."},
                _call("text_edit", {"action": "set_text", "path": fpath, "text": f"# Meeting Notes — {person} ({month} {year})\nCity: {city}\n"}),
                _tool_out("text_edit", {"ok": True, "saved_path": fpath}),
                {"role": "assistant", "content": f"Updated `{fpath}` and saved."},
            ], DOC_TOOLS)
        return _record("create_and_modify", "text_append", "en", [
            {"role": "user", "content": f"Append '- Follow up with {client}' to `{fpath}`."},
            _call("text_edit", {"action": "append", "path": fpath, "text": f"\n- Follow up with {client}"}),
            _tool_out("text_edit", {"ok": True, "saved_path": fpath}),
            {"role": "assistant", "content": f"Appended line to `{fpath}`."},
        ], DOC_TOOLS)

    # archive extract_all
    zpath = f"{folder}/Bundle_{month}{year}.zip"
    out_dir = f"Bundle_{month}{year}_extracted"
    dest = f"/storage/emulated/0/Documents/DocHelper/{out_dir}"
    lang = rng.choice(["en", "te", "hi"])
    ask = {
        "en": f"Extract all files from `{zpath}` into `{out_dir}`.",
        "te": f"`{zpath}` లోని అన్ని ఫైళ్లను `{out_dir}` ఫోల్డర్‌లోకి extract చేయండి.",
        "hi": f"`{zpath}` की सभी फ़ाइलों को `{out_dir}` में एक्सट्रैक्ट करें।",
    }[lang]
    return _record("create_and_modify", "archive_extract_all", lang, [
        {"role": "user", "content": ask},
        _call("archive_edit", {"action": "extract_all", "path": zpath, "output_name": out_dir}),
        _tool_out("archive_edit", {"ok": True, "extracted_count": 7, "saved_path": dest}),
        {"role": "assistant", "content": f"{LANG_REPLY[lang]['done']} (7 files) — `{dest}`"},
    ], DOC_TOOLS)


# --- PILLAR 4: DocHelper-specific multilingual chat seeds (complementing Aya + SmolTalk) ---

MULTILINGUAL_CHAT_SEEDS: list[tuple[str, str, str]] = [
    ("en", "Hi! What can you help me with in DocHelper?",
     "Hello! I'm DocHelper AI. I can chat naturally in many languages, summarize and search your PDF, Word, Excel, PowerPoint, text, and ZIP files, create or edit any document using the built-in Rust engines, and search the web when web search is enabled."),
    ("te", "నమస్కారం! మీరు నాకు ఏ విధంగా సహాయం చేయగలరు?",
     "నమస్కారం! నేను DocHelper AI. నేను తెలుగు, హిందీ, తమిళం, ఇంగ్లీష్ మరియు ఇతర భాషల్లో మాట్లాడగలను. మీ PDF, Word, Excel, PowerPoint, టెక్స్ట్ మరియు ZIP ఫైళ్లను చదవడం, సారాంశం రాయడం, కొత్త ఫైళ్లు తయారు చేయడం, సవరించడం, అలాగే వెబ్ శోధన చేయగలను."),
    ("hi", "नमस्ते! आप किन-किन फ़ाइलों पर काम कर सकते हैं?",
     "नमस्ते! मैं DocHelper AI हूँ। मैं PDF, Word, Excel, PowerPoint, टेक्स्ट/Markdown/JSON और ZIP फ़ाइलों को पढ़ सकता हूँ, सारांश बना सकता हूँ, नई फ़ाइलें बना या एडिट कर सकता हूँ, और वेब सर्च चालू होने पर इंटरनेट से जानकारी भी खोज सकता हूँ।"),
    ("ta", "வணக்கம்! நீங்கள் என்னென்ன உதவிகள் செய்ய முடியும்?",
     "வணக்கம்! நான் DocHelper AI. தமிழ், தெலுங்கு, இந்தி, ஆங்கிலம் உள்ளிட்ட பல மொழிகளில் உரையாடவும், உங்கள் PDF, Word, Excel, PowerPoint, உரை மற்றும் ZIP கோப்புகளை சுருக்கவும், உருவாக்கவும், திருத்தவும், மேலும் இணையத்தில் தேடவும் உதவ முடியும்."),
    ("kn", "ನಮಸ್ಕಾರ! ನೀವು ನನ್ನ ಡಾಕ್ಯುಮೆಂಟ್‌ಗಳನ್ನು ಸಾರಾಂಶ ಮಾಡಿ ಎಡಿಟ್ ಮಾಡಬಹುದೇ?",
     "ನಮಸ್ಕಾರ! ಹೌದು, ನಾನು ನಿಮ್ಮ PDF, Word, Excel, PowerPoint, ಟೆಕ್ಸ್ಟ್ ಮತ್ತು ZIP ಫೈಲ್‌ಗಳನ್ನು ಓದಿ ಸಾರಾಂಶ ನೀಡಬಲ್ಲೆ ಹಾಗೂ ಹೊಸ ಫೈಲ್‌ಗಳನ್ನು ರಚಿಸಿ ಅಥವಾ ತಿದ್ದುಪಡಿ ಮಾಡಿ ಸೇವ್ ಮಾಡಬಲ್ಲೆ."),
    ("mr", "नमस्कार! तुम्ही माझी Excel फाईल तयार किंवा एडिट करू शकता का?",
     "नमस्कार! होय, मी तुमच्यासाठी नवीन Excel (`.xlsx`) फाईल तयार करू शकतो, सेल व फॉर्म्युले बदलू शकतो, आणि PDF मध्ये एक्सपोर्टही करू शकतो."),
    ("es", "¡Hola! ¿Puedes crear y editar documentos en mi teléfono?",
     "¡Hola! Sí, puedo crear, editar, resumir y buscar en archivos PDF, Word, Excel, PowerPoint, texto y ZIP con los motores nativos, además de buscar en internet si lo activas."),
    ("fr", "Bonjour ! Quels types de fichiers peux-tu créer ou modifier ?",
     "Bonjour ! Je peux créer et modifier des documents Word, tableaux Excel, présentations PowerPoint, fichiers texte/Markdown/JSON, PDF et archives ZIP directement sur l'appareil."),
    ("de", "Hallo! Welche Dateiformate kannst du erstellen und bearbeiten?",
     "Hallo! Ich kann Word-, Excel-, PowerPoint-, Text/Markdown/JSON-, PDF- und ZIP-Dateien direkt lokal erstellen, bearbeiten und zusammenfassen."),
    ("ar", "مرحباً! ما أنواع الملفات التي يمكنك إنشاؤها أو تعديلها؟",
     "مرحباً! يمكنني إنشاء وتعديل وتلخيص ملفات PDF وWord وExcel وPowerPoint والنصوص وZIP محلياً على جهازك، والبحث في الإنترنت عند تفعيله."),
    ("ja", "こんにちは！どのファイル形式を作成・編集できますか？",
     "こんにちは！PDF・Word・Excel・PowerPoint・テキスト/Markdown/JSON・ZIPの新規作成・編集・要約、さらにウェブ検索まで端末上で対応できます。"),
    ("pt", "Olá! Você consegue criar e editar todos os tipos de documentos?",
     "Olá! Sim, posso criar, editar e resumir arquivos Word, Excel, PowerPoint, PDF, texto/JSON e ZIP localmente no seu celular."),
]


# ---------------------------------------------------------------------------
# Stratified Dataset Assembly (~50% HF Replay + ~50% DocHelper Rust Pillars)
# ---------------------------------------------------------------------------

def generate_datasets(
    train_path: Path,
    val_path: Path,
    target_examples: int = 3600,
    hf_replay_examples: int = 3800,
    hf_token: str | None = None,
    seed: int = 42,
    val_ratio: float = 0.08,
    extra_jsonl: list[Path] | None = None,
) -> dict[str, int]:
    """Generate stratified knowledge-preserving train & val JSONL datasets on A:."""
    rng = random.Random(seed)

    n_web = int(target_examples * 0.20)
    n_sum = int(target_examples * 0.22)
    n_create = int(target_examples * 0.32)
    n_modify = int(target_examples * 0.22)
    n_chat = max(len(MULTILINGUAL_CHAT_SEEDS), target_examples - (n_web + n_sum + n_create + n_modify))

    doc_records: list[dict] = []
    for lang, u, a in MULTILINGUAL_CHAT_SEEDS:
        doc_records.append(_record("multilingual_chat", f"chat_{lang}", lang, [{"role": "user", "content": u}, {"role": "assistant", "content": a}], APP_TOOLS))
    for _ in range(max(0, n_chat - len(MULTILINGUAL_CHAT_SEEDS))):
        lang, u, a = rng.choice(MULTILINGUAL_CHAT_SEEDS)
        doc_records.append(_record("multilingual_chat", f"chat_{lang}", lang, [{"role": "user", "content": u}, {"role": "assistant", "content": a}], APP_TOOLS))
    for _ in range(n_web):
        doc_records.append(sample_internet_search(rng))
    for _ in range(n_sum):
        doc_records.append(sample_summarize_or_qa(rng))
    for _ in range(n_create):
        doc_records.append(sample_create_all_file_types(rng))
    for _ in range(n_modify):
        doc_records.append(sample_modify_all_file_types(rng))

    hf_records = fetch_hf_replay_datasets(
        total_replay_target=hf_replay_examples,
        token=hf_token,
        seed=seed,
    )

    all_records = doc_records + hf_records

    if extra_jsonl:
        for ext_path in extra_jsonl:
            if ext_path.exists():
                with ext_path.open("r", encoding="utf-8") as fh:
                    for line in fh:
                        line = line.strip()
                        if line:
                            row = json.loads(line)
                            if "messages" in row:
                                row.setdefault("capability", "external")
                                row.setdefault("language", "multi")
                                all_records.append(row)

    by_pillar: dict[str, list[dict]] = {}
    for row in all_records:
        by_pillar.setdefault(row["capability"], []).append(row)

    train_records: list[dict] = []
    val_records: list[dict] = []

    for _, rows in by_pillar.items():
        rng.shuffle(rows)
        v_cnt = max(1, int(len(rows) * val_ratio))
        val_records.extend(rows[:v_cnt])
        train_records.extend(rows[v_cnt:])

    rng.shuffle(train_records)
    rng.shuffle(val_records)

    for out_path, rows in ((train_path, train_records), (val_path, val_records)):
        out_path.parent.mkdir(parents=True, exist_ok=True)
        with out_path.open("w", encoding="utf-8") as fh:
            for row in rows:
                fh.write(json.dumps(row, ensure_ascii=False) + "\n")

    pillar_counts = Counter(r["capability"] for r in train_records)
    return {
        "train": len(train_records),
        "val": len(val_records),
        "hf_replay_total": len(hf_records),
        "dochelper_total": len(doc_records),
        **{f"train_{k}": v for k, v in sorted(pillar_counts.items())},
    }


def download_e2b_model(
    base_model_dir: Path,
    template_dest: Path,
    token: str | None = None,
) -> None:
    """Download google/gemma-4-E2B-it-qat-q4_0-unquantized onto A: drive."""
    from huggingface_hub import hf_hub_download, snapshot_download

    base_model_dir.mkdir(parents=True, exist_ok=True)
    print(f"==> Downloading {BASE_MODEL_ID} -> {base_model_dir} ...")
    snapshot_download(
        repo_id=BASE_MODEL_ID,
        local_dir=str(base_model_dir),
        token=token,
    )
    print(f"    Base QAT BF16 checkpoint ready: {base_model_dir}")

    try:
        dl = hf_hub_download(
            repo_id=LITERT_TEMPLATE_REPO,
            filename="chat_template.jinja",
            local_dir=str(template_dest.parent),
            token=token,
        )
        print(f"    Cached LiteRT-LM Jinja template: {dl}")
    except Exception:
        print(
            f"    Note: `--jinja_chat_template_override={LITERT_TEMPLATE_REPO}` "
            "will resolve the template directly during `litert-torch export_hf`."
        )


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--work-dir", type=Path, default=default_work_dir())
    parser.add_argument(
        "--target-examples",
        type=int,
        default=3600,
        help="DocHelper Rust-engine & web tool examples to synthesize (default: 3600).",
    )
    parser.add_argument(
        "--hf-replay-examples",
        type=int,
        default=3800,
        help="Real Hugging Face replay examples (Aya + SmolTalk + SQuAD v2 + xLAM) to preserve general knowledge (default: 3800; 0 to disable).",
    )
    parser.add_argument("--extra-jsonl", type=Path, nargs="*", default=None)
    parser.add_argument("--skip-download", action="store_true")
    parser.add_argument("--skip-data", action="store_true")
    parser.add_argument("--token", default=os.environ.get("HF_TOKEN"), help="HF token (defaults to HF_TOKEN env var).")
    parser.add_argument("--seed", type=int, default=42)
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    paths = configure_cuda_environment(args.work_dir)
    print(f"==> Fresh Gemma 4 E2B workspace: {paths.root}")
    print(f"    HF_HOME: {paths.hf_cache} | HF_TOKEN provided: {bool(args.token)}")

    if not args.skip_download:
        download_e2b_model(
            base_model_dir=paths.base_model_dir,
            template_dest=paths.models_dir / "chat_template.jinja",
            token=args.token,
        )

    if not args.skip_data:
        counts = generate_datasets(
            train_path=paths.train_jsonl,
            val_path=paths.val_jsonl,
            target_examples=args.target_examples,
            hf_replay_examples=args.hf_replay_examples,
            hf_token=args.token,
            seed=args.seed,
            extra_jsonl=args.extra_jsonl,
        )
        print("==> Generated knowledge-preserving 4-pillar datasets on A: drive:")
        for k, v in counts.items():
            print(f"    {k:<32}: {v}")
        print(f"    Files: {paths.train_jsonl}, {paths.val_jsonl}")

    return 0


if __name__ == "__main__":
    sys.exit(main())
