"""Local tests for the PDF sample planner. No downloads required."""

import unittest

from download_diverse_corpus import reserve_filenames


def sample(source, filename="GlyphLayout.pdf"):
    return {"category": "fonts", "url": source, "filename": filename}


class SampleNamesTest(unittest.TestCase):
    def test_collisions_are_distinct_on_case_insensitive_filesystems(self):
        plan = [sample("a"), sample("b"), sample("c", "glyphlayout.pdf")]
        reserve_filenames(plan, {})
        self.assertEqual(plan[0]["filename"], "GlyphLayout.pdf")
        self.assertEqual(len({item["filename"].casefold() for item in plan}), 3)
        self.assertTrue(all(item["filename"].endswith(".pdf") for item in plan))

    def test_previous_download_keeps_its_name_when_order_changes(self):
        manifest = {"fonts/GlyphLayout.pdf": {"source_url": "b"}}
        plan = [sample("a"), sample("b")]
        reserve_filenames(plan, manifest)
        other = plan[0]["filename"]
        self.assertNotEqual(other, "GlyphLayout.pdf")
        self.assertEqual(plan[1]["filename"], "GlyphLayout.pdf")
        manifest[f"fonts/{other}"] = {"source_url": "a"}
        repeat = [sample("b"), sample("a")]
        reserve_filenames(repeat, manifest)
        self.assertEqual(repeat, plan[::-1])


if __name__ == "__main__":
    unittest.main()
