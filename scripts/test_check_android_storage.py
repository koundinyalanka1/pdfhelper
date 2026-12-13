"""MediaStore checks must fail closed even when adb exits successfully."""

import unittest

from check_android_storage import REQUIRED, check_results


def transcript(names):
    lines = []
    for name in names:
        for code in (1, 0):
            lines.extend([
                f"INSTRUMENTATION_STATUS: numtests={len(names)}",
                f"INSTRUMENTATION_STATUS: test={name}",
                f"INSTRUMENTATION_STATUS_CODE: {code}",
            ])
    lines.extend([
        f"PublicPdfExporter: {len(names)} passed, 0 failed",
        "",
        "INSTRUMENTATION_CODE: -1",
    ])
    return "\r\n".join(lines)


class StorageResultsTest(unittest.TestCase):
    def test_complete_run(self):
        check_results(transcript(REQUIRED))

    def test_individual_failure_wins_over_successful_summary(self):
        output = transcript(REQUIRED).replace(
            "INSTRUMENTATION_STATUS_CODE: 0", "INSTRUMENTATION_STATUS_CODE: -2", 1
        )
        with self.assertRaises(ValueError):
            check_results(output)

    def test_old_apk_cannot_silently_omit_a_regression_test(self):
        with self.assertRaisesRegex(ValueError, "emptyPdfCannotReplaceSavedCopy"):
            check_results(transcript(REQUIRED - {"emptyPdfCannotReplaceSavedCopy"}))

    def test_truncated_or_inconsistent_output_is_rejected(self):
        output = transcript(REQUIRED)
        for bad in (
            "", output.split("INSTRUMENTATION_CODE:")[0],
            output.replace("0 failed", "1 failed"),
            output.replace("numtests=", "numtests=9", 1),
            transcript([*REQUIRED, "downloadsPublication"]),
        ):
            with self.subTest(output=bad[-80:]), self.assertRaises(ValueError):
                check_results(bad)
