#!/usr/bin/env python3
"""Check the installed DocHelper debug app's public saves on a test device."""

import argparse
import re
import subprocess

RUNNER = ("com.yourmateapps.pdfhelper.debug.test/"
          "com.yourmateapps.pdfhelper.PublicPdfExporterInstrumentation")

# A previous test APK can finish successfully while omitting newer checks.
REQUIRED = {
    "downloadsPublication", "documentsPublication",
    "nameCollisionsPreserveBothDocuments", "providerRenameDeleteAndLegacyRecovery",
    "staleUriCannotDeleteReplacementAtSamePath", "invalidSourceAndNamesAreRejected",
    "emptyPdfCannotReplaceSavedCopy", "emptyTextCanBeSavedAndUpdated",
    "updateReplacesCopyWithoutTruncating", "staleUriAfterUpdateCannotReachReplacement",
    "updateOfMissingCopyChangesNothing", "updateKeepsALongName",
}


def check_results(output):
    # am instrument can return shell success and Activity.RESULT_OK even
    # when individual assertions fail. Check every test and the final tally.
    name = None
    started = set()
    passed = set()
    lines = output.strip().splitlines()
    for line in lines:
        if line.startswith("INSTRUMENTATION_STATUS: test="):
            name = line.split("=", 1)[1]
        if line.startswith("INSTRUMENTATION_STATUS_CODE: "):
            code = line.split(": ", 1)[1]
            if name and code == "1" and name not in started:
                started.add(name)
            elif name in started and code == "0" and name not in passed:
                passed.add(name)
            else:
                raise ValueError(f"Failed or invalid test result for {name!r} (code {code})")
            name = None
    missing = (REQUIRED | started) - passed
    if missing:
        raise ValueError(f"Missing successful checks for {', '.join(sorted(missing))}")
    counts = re.findall(r"^INSTRUMENTATION_STATUS: numtests=(\d+)\r?$", output, re.M)
    if set(counts) != {str(len(passed))} or lines[-1] != "INSTRUMENTATION_CODE: -1" or (
        f"PublicPdfExporter: {len(passed)} passed, 0 failed" not in lines
    ):
        raise ValueError("Incomplete instrumentation run or conflicting result counts")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("serial", help="dedicated Android 10+ device from adb devices")
    parser.add_argument("--require-16k", action="store_true", help="require 16 KB runtime pages")
    args = parser.parse_args()

    def shell(*command):
        return subprocess.check_output(
            ["adb", "-s", args.serial, "shell", *command], text=True, timeout=300
        ).strip()

    sdk = int(shell("getprop", "ro.build.version.sdk"))
    abi = shell("getprop", "ro.product.cpu.abi")
    page = int(shell("getconf", "PAGE_SIZE"))
    print(f"Android API {sdk} · {abi} · {page} byte pages", flush=True)
    if sdk < 29:
        parser.error("MediaStore tests require Android 10 or newer")
    if args.require_16k and page != 16384:
        parser.error("This device does not use 16 KB pages")
    output = shell("am", "instrument", "-w", "-r", RUNNER)
    print(output, flush=True)
    try:
        check_results(output)
    except ValueError as error:
        raise SystemExit(str(error)) from error


if __name__ == "__main__":
    main()
