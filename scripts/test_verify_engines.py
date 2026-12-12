"""Checks for short-lived document workers in the Linux PDF sweep."""

import sys
import unittest
from unittest.mock import patch

from verify_engines import Unsupported, linux_process_rss, run_command


@unittest.skipUnless(sys.platform.startswith("linux"), "uses Linux process accounting")
class LinuxWorkerTest(unittest.TestCase):
    def test_exiting_process_can_lose_its_memory_fields_before_becoming_a_zombie(self):
        with patch("pathlib.Path.read_text", side_effect=["State: R", "State: Z"]):
            self.assertIsNone(linux_process_rss(123))

    def test_missing_memory_support_on_a_live_worker_is_an_error(self):
        with patch("pathlib.Path.read_text", return_value="State: R"):
            with self.assertRaises(Unsupported):
                linux_process_rss(123)

    def test_final_memory_measurement_is_enforced_between_samples(self):
        worker = [sys.executable, "-c", "x = bytearray(24 * 1024 * 1024)"]
        with patch("verify_engines.linux_peak_rss", return_value=None):
            result = run_command(worker, rss_bytes=16 << 20)
        self.assertEqual(result.status, "MEMORY_LIMIT")
        self.assertGreater(result.sampled_peak_rss_bytes, 16 << 20)

    def test_short_lived_worker_reports_its_exit_code_and_peak(self):
        result = run_command([sys.executable, "-c", "raise SystemExit(7)"])
        self.assertEqual(result.status, "FAILED")
        self.assertEqual(result.exit_code, 7)
        self.assertGreater(result.sampled_peak_rss_bytes, 0)

    def test_deadline_still_stops_a_running_worker(self):
        result = run_command([sys.executable, "-c", "import time; time.sleep(5)"], timeout=0.1)
        self.assertEqual(result.status, "TIMEOUT")


if __name__ == "__main__":
    unittest.main()
