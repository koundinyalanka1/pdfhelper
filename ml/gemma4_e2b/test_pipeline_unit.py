#!/usr/bin/env python3
"""Fast offline unit tests for the streamlined Gemma 4 E2B winning pipeline.

Verifies (without downloading any model weights or network calls):
  1. Dynamic `max_memory` assignment across shuffled PCIe slot orders & zero CPU spill.
  2. 1-to-1 tool alignment with `lib/ai/doc_tools.dart` (all 11 Rust/web tools & all 39 actions).
  3. Creation of ALL file types (Word, Excel, PowerPoint, brand-new PDFs via 2-step
     create->export_pdf, Text/MD/JSON/CSV/YAML/HTML, and ZIP archives).
  4. Real Hugging Face replay normalizers (Cohere Aya, SmolTalk, SQuAD v2, xLAM-60k).
  5. Gemma 4 assistant-only loss masking (`<|turn>model\\n...<turn|>`).
"""

from __future__ import annotations

import json
import random
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

from gpu_env import build_max_memory_map, resolve_cap_for_gpu_name
from prepare_e2b_assets import (
    APP_TOOLS,
    generate_datasets,
    normalize_aya_row,
    normalize_smoltalk_row,
    normalize_squad_row,
    normalize_xlam_row,
)
from train_bf16_lora import mask_non_assistant_labels


class TestGpuMemoryMapping(unittest.TestCase):
    def test_dynamic_mapping_independent_of_pcie_order(self) -> None:
        permutations = [
            [
                (0, "NVIDIA GeForce RTX 3060", 12.0),
                (1, "NVIDIA GeForce RTX 3080", 12.0),
                (2, "NVIDIA GeForce RTX 5060 Ti", 15.93),
            ],
            [
                (0, "NVIDIA GeForce RTX 5060 Ti", 15.93),
                (1, "NVIDIA GeForce RTX 3060", 12.0),
                (2, "NVIDIA GeForce RTX 3080 Ti", 12.0),
            ],
            [
                (0, "NVIDIA GeForce RTX 3080 Ti", 12.0),
                (1, "NVIDIA GeForce RTX 5060 Ti", 15.93),
                (2, "NVIDIA GeForce RTX 3060", 12.0),
            ],
        ]

        for devices in permutations:
            mm = build_max_memory_map(device_names=devices)
            self.assertNotIn("cpu", mm)
            self.assertNotIn("disk", mm)
            for idx, name, _ in devices:
                if "5060 ti" in name.lower():
                    self.assertEqual(mm[idx], "14.5GiB")
                elif "3080" in name.lower():
                    self.assertEqual(mm[idx], "9.5GiB")
                elif "3060" in name.lower():
                    self.assertEqual(mm[idx], "10.5GiB")
            total = sum(float(v.replace("GiB", "")) for v in mm.values())
            self.assertAlmostEqual(total, 34.5, places=3)

    def test_single_gpu_cap_resolution(self) -> None:
        self.assertEqual(resolve_cap_for_gpu_name("NVIDIA GeForce RTX 5060 Ti"), "14.5GiB")
        self.assertEqual(resolve_cap_for_gpu_name("NVIDIA GeForce RTX 3080"), "9.5GiB")
        self.assertEqual(resolve_cap_for_gpu_name("NVIDIA GeForce RTX 3080 Ti"), "9.5GiB")
        self.assertEqual(resolve_cap_for_gpu_name("NVIDIA GeForce RTX 3060"), "10.5GiB")


class TestDatasetGeneratorAndCreateAllFiles(unittest.TestCase):
    EXPECTED_TOOLS = {
        "list_files",
        "read_document",
        "search_document",
        "word_edit",
        "sheet_edit",
        "slide_edit",
        "text_edit",
        "pdf_edit",
        "archive_edit",
        "web_search",
        "fetch_webpage",
    }

    def test_all_11_tools_all_39_actions_and_create_all_file_types(self) -> None:
        declared_tools = {t["function"]["name"] for t in APP_TOOLS}
        self.assertEqual(declared_tools, self.EXPECTED_TOOLS)

        dart_tools = SCRIPT_DIR.parent.parent / "lib" / "ai" / "doc_tools.dart"
        if dart_tools.exists():
            src = dart_tools.read_text(encoding="utf-8")
            for tool_name in self.EXPECTED_TOOLS:
                self.assertIn(f"name: '{tool_name}'", src, f"Missing {tool_name} in doc_tools.dart")

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            train_p = root / "train.jsonl"
            val_p = root / "val.jsonl"
            counts = generate_datasets(
                train_p, val_p,
                target_examples=1800,
                hf_replay_examples=0,
                seed=7,
            )
            self.assertGreater(counts["train"], 1500)
            self.assertGreater(counts["val"], 100)

            pillars: set[str] = set()
            subkinds: set[str] = set()
            observed_tools: set[str] = set()
            observed_actions: dict[str, set[str]] = {}
            text_create_exts: set[str] = set()

            for line in train_p.read_text(encoding="utf-8").splitlines():
                row = json.loads(line)
                pillars.add(row["capability"])
                subkinds.add(row["subkind"])
                for msg in row["messages"]:
                    for tc in msg.get("tool_calls", []):
                        fn = tc["function"]
                        observed_tools.add(fn["name"])
                        for key in fn["arguments"].keys():
                            self.assertTrue(key.isascii())
                        if "action" in fn["arguments"]:
                            observed_actions.setdefault(fn["name"], set()).add(fn["arguments"]["action"])
                        if fn["name"] == "text_edit" and fn["arguments"].get("action") == "create":
                            out_name = fn["arguments"].get("output_name", "")
                            if "." in out_name:
                                text_create_exts.add(out_name.rsplit(".", 1)[-1])

            self.assertEqual(pillars, {"internet_search", "summarize_and_qa", "create_and_modify", "multilingual_chat"})
            self.assertEqual(observed_tools, self.EXPECTED_TOOLS)
            self.assertTrue(
                {"create_new_pdf_via_word", "create_new_pdf_via_sheet", "create_new_pdf_via_slides", "create_slides_deck", "create_zip_direct", "list_then_create_zip"}.issubset(subkinds)
            )
            self.assertEqual(text_create_exts, {"md", "json", "csv", "yaml", "html", "txt"})

            for tool_def in APP_TOOLS:
                fn = tool_def["function"]
                action_spec = fn["parameters"].get("properties", {}).get("action")
                if action_spec and "enum" in action_spec:
                    self.assertEqual(observed_actions.get(fn["name"], set()), set(action_spec["enum"]))

    def test_hf_replay_normalizers(self) -> None:
        rng = random.Random(1)
        aya = normalize_aya_row({"inputs": "భారతదేశ రాజధాని ఏది?", "targets": "భారతదేశ రాజధాని న్యూఢిల్లీ.", "language": "Telugu"}, 0.0, rng)
        self.assertIsNotNone(aya)
        self.assertEqual(aya["language"], "te")
        self.assertNotIn("tools", aya)

        smol = normalize_smoltalk_row({"messages": [{"role": "user", "content": "Why is the sky blue?"}, {"role": "assistant", "content": "Rayleigh scattering scatters shorter blue wavelengths more strongly."}]}, 0.0, rng)
        self.assertIsNotNone(smol)
        self.assertEqual(smol["capability"], "hf_general_replay")

        sq_pos = normalize_squad_row({"title": "Solar_System", "context": "Mars has two moons, Phobos and Deimos.", "question": "How many moons does Mars have?", "answers": {"text": ["two"]}})
        sq_neg = normalize_squad_row({"title": "Solar_System", "context": "Mars has two moons, Phobos and Deimos.", "question": "What is Venus's mass?", "answers": {"text": []}})
        self.assertEqual(sq_pos["subkind"], "squad_v2_grounded")
        self.assertEqual(sq_neg["subkind"], "squad_v2_abstention")

        xlam = normalize_xlam_row({
            "query": "Get weather in Hyderabad",
            "tools": json.dumps([{"name": "get_weather", "description": "Get city weather", "parameters": {"city": {"type": "str", "description": "City name"}}}]),
            "answers": json.dumps([{"name": "get_weather", "arguments": {"city": "Hyderabad"}}]),
        })
        self.assertIsNotNone(xlam)
        self.assertEqual(xlam["messages"][-1]["tool_calls"][0]["function"]["name"], "get_weather")


class TestAssistantOnlyLossMasking(unittest.TestCase):
    def test_masks_system_user_and_tool_response_turns(self) -> None:
        tokens = [1, 2, 3, 4, 101, 102, 20, 21, 109, 30, 31, 32, 101, 102, 40, 41, 42, 109]
        labels = mask_non_assistant_labels(tokens, model_start_ids=[101, 102], turn_end_ids=[109])
        expected = [-100, -100, -100, -100, -100, -100, 20, 21, 109, -100, -100, -100, -100, -100, 40, 41, 42, 109]
        self.assertEqual(labels, expected)


if __name__ == "__main__":
    unittest.main(verbosity=2)
