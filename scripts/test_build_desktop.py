"""Exercise the desktop release checks without starting a platform build."""

import os
from pathlib import Path
import subprocess
import sys
import unittest
from unittest.mock import patch

import build_desktop as desktop


class DesktopPackagingTest(unittest.TestCase):
    @patch.object(desktop, "flutter_command", return_value="flutter")
    @patch.object(subprocess, "run")
    def test_bundled_libraries_override_development_paths_only_in_the_child(self, run, _flutter):
        paths = {engine: Path("Test build") / engine for engine in desktop.ENGINES}
        with patch.dict(os.environ, {"SHEET_CORE_LIB_PATH": "local"}):
            desktop.test_bundle(paths)
            self.assertEqual(os.environ["SHEET_CORE_LIB_PATH"], "local")
        cmd = run.call_args.args[0]
        options = run.call_args.kwargs
        self.assertEqual(cmd[:2], ["flutter", "test"])
        self.assertTrue(options["check"])
        for suite in ("screens/sheet_editor_screen", "screens/slide_editor_screen",
                      "compatibility/chart_show"):
            self.assertIn(f"test/{suite}_test.dart", cmd)
        self.assertEqual(options["env"]["DOCHELPER_TEST_BUNDLE"], "1")
        for engine, path in paths.items():
            self.assertEqual(options["env"][engine.upper() + "_CORE_LIB_PATH"], str(path))

    @patch.object(desktop.platform, "machine", return_value="x86_64")
    @patch.object(desktop, "test_bundle", side_effect=subprocess.CalledProcessError(1, "flutter"))
    @patch.object(desktop, "package")
    def test_failure_prevents_archiving_on_every_host(self, package, _test, _machine):
        args = ["build_desktop.py", "--test", "--check-only", "bundle", "--package-dir", "output"]
        with patch.object(sys, "argv", args):
            for host, target in [("darwin", "macos"), ("win32", "windows"), ("linux", "linux")]:
                with self.subTest(host=host), patch.object(sys, "platform", host):
                    with patch.object(desktop, "verify") as verify:
                        with self.assertRaises(subprocess.CalledProcessError):
                            desktop.main()
                        verify.assert_called_once_with(Path("bundle").resolve(), target)
                    package.assert_not_called()


if __name__ == "__main__":
    unittest.main()
