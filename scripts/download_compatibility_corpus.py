#!/usr/bin/env python3
"""Fetch the opt-in Word, Sheets and Slides samples and verify their original bytes."""

import csv
import hashlib
from pathlib import Path
from urllib.request import urlopen

ROOT = Path(__file__).resolve().parents[1]
FIXTURES = ROOT / "test" / "compatibility" / "fixtures.csv"
DESTINATION = ROOT / "build" / "compatibility"
LIMIT = 32 * 1024 * 1024


def fetch(suite, name, sha256, url):
    if (
        suite not in {"word", "pages", "iwork"}
        or not name
        or Path(name).name != name
        or name in {".", ".."}
        or not url.startswith("https://raw.githubusercontent.com/")
    ):
        raise ValueError(f"Unexpected fixture entry for {name!r}")
    path = DESTINATION / suite / name
    if path.exists():
        with path.open("rb") as source:
            data = source.read(LIMIT + 1)
    else:
        with urlopen(url, timeout=45) as response:
            data = response.read(LIMIT + 1)
    if len(data) > LIMIT or hashlib.sha256(data).hexdigest() != sha256:
        raise ValueError(f"Unexpected bytes for {name}. Check the source and local copy.")
    if not path.exists():
        path.parent.mkdir(parents=True, exist_ok=True)
        with path.open("xb") as target:
            target.write(data)


if __name__ == "__main__":
    with FIXTURES.open(encoding="utf-8", newline="") as manifest:
        entries = list(csv.DictReader(manifest))
    for entry in entries:
        fetch(**entry)
    print(f"Verified {len(entries)} samples in {DESTINATION}")
