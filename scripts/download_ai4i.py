#!/usr/bin/env python3
"""
Download the public dataset used in this project: AI4I 2020 Predictive Maintenance (UCI).

  Page   : https://archive.ics.uci.edu/dataset/601/predictive+maintenance
  DOI    : 10.24432/C5HS5C
  License: CC BY 4.0 (keep the attribution, see docs/public_data.md)
  Size   : 10,000 rows (sensor readings and failure labels)

The file is saved as data/real/ai4i2020.csv (not committed, see .gitignore).
Only the standard library is used.

Usage:
    python scripts/download_ai4i.py [--out data/real]

If the download fails (no internet, blocked network), download the ZIP manually from the page above
and put ai4i2020.csv into the output folder, then run this script again with --check-only.

Exit codes: 0 = file downloaded/found and valid, 1 = download or file problem, 2 = file differs from the expected schema.
"""
from __future__ import annotations

import argparse
import csv
import hashlib
import io
import re
import sys
import urllib.request
import zipfile
from pathlib import Path

URL = "https://archive.ics.uci.edu/static/public/601/ai4i+2020+predictive+maintenance+dataset.zip"
MEMBER = "ai4i2020.csv"
EXPECTED_ROWS = 10_000
# column names without units, lower case (the CSV header has units such as "[K]", they are ignored here)
EXPECTED_COLUMNS = ["udi", "product id", "type", "air temperature", "process temperature",
                    "rotational speed", "torque", "tool wear", "machine failure",
                    "twf", "hdf", "pwf", "osf", "rnf"]
FAILURE_MODES = ["twf", "hdf", "pwf", "osf", "rnf"]


def normalize(name: str) -> str:
    return re.sub(r"\s*\[.*?\]", "", name.strip().lstrip("﻿")).strip().lower()


def download(url: str) -> bytes:
    req = urllib.request.Request(url, headers={"User-Agent": "manufacturing-bi-project/1.0"})
    with urllib.request.urlopen(req, timeout=60) as resp:  # noqa: S310 (fixed https URL)
        return resp.read()


def extract_member(payload: bytes) -> bytes:
    """Read the one expected file from the ZIP in memory. Nothing is ever extracted to a path."""
    with zipfile.ZipFile(io.BytesIO(payload)) as zf:
        names = {Path(n).name: n for n in zf.namelist()}
        if MEMBER not in names:
            raise ValueError(f"{MEMBER} not found in the archive (found: {sorted(names)})")
        return zf.read(names[MEMBER])


def validate(data: bytes) -> int:
    """Return 0 if the file matches the expected schema, 2 otherwise. Prints a short profile."""
    text = data.decode("utf-8-sig")
    rows = list(csv.reader(io.StringIO(text)))
    header_raw, body = rows[0], [r for r in rows[1:] if r]
    header = [normalize(h) for h in header_raw]
    problems: list[str] = []

    if header != EXPECTED_COLUMNS:
        problems.append(f"columns differ. Expected {EXPECTED_COLUMNS}, found {header}")
    if len(body) != EXPECTED_ROWS:
        problems.append(f"expected {EXPECTED_ROWS} rows, found {len(body)}")
    if problems:
        print("File does NOT match the expected schema:", *problems, sep="\n  - ", file=sys.stderr)
        return 2

    col = {name: i for i, name in enumerate(header)}
    empty = sum(1 for r in body for v in r if v.strip() == "")
    failures = sum(1 for r in body if r[col["machine failure"]] == "1")
    any_mode = sum(1 for r in body if any(r[col[m]] == "1" for m in FAILURE_MODES))
    inconsistent = sum(1 for r in body
                       if (r[col["machine failure"]] == "1") != any(r[col[m]] == "1" for m in FAILURE_MODES))
    types = {}
    for r in body:
        types[r[col["type"]]] = types.get(r[col["type"]], 0) + 1

    print(f"Rows: {len(body)}   columns: {len(header)}   empty cells: {empty}")
    print(f"Machine failure = 1: {failures} rows ({failures / len(body):.2%})")
    print(f"Rows with at least one failure mode: {any_mode}")
    print(f"Rows where 'Machine failure' disagrees with the five failure modes: {inconsistent}")
    print("Product types:", dict(sorted(types.items())))
    if empty:
        print("Note: UCI states there are no missing values, but empty cells were found.", file=sys.stderr)
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", default="data/real", help="output folder (default: data/real)")
    ap.add_argument("--check-only", action="store_true", help="do not download, only validate the existing file")
    ap.add_argument("--url", default=URL, help=argparse.SUPPRESS)
    args = ap.parse_args()

    out = Path(args.out)
    target = out / MEMBER

    if not args.check_only:
        out.mkdir(parents=True, exist_ok=True)
        print(f"Downloading {args.url}")
        try:
            data = extract_member(download(args.url))
        except Exception as exc:  # noqa: BLE001
            print(f"Download failed: {exc}", file=sys.stderr)
            print(f"Download the ZIP manually from the UCI page and save {MEMBER} to {out}, "
                  f"then run: python scripts/download_ai4i.py --check-only", file=sys.stderr)
            return 1
        target.write_bytes(data)
        print(f"Saved {target}")

    if not target.exists():
        print(f"{target} not found.", file=sys.stderr)
        return 1

    data = target.read_bytes()
    print(f"SHA-256: {hashlib.sha256(data).hexdigest()}")
    return validate(data)


if __name__ == "__main__":
    raise SystemExit(main())
