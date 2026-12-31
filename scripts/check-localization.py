#!/usr/bin/env python3
"""Validate .strings tables: duplicate keys, zh/it key parity, placeholder parity."""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TABLES = {
    "zh-Hans": ROOT / "ADBClient/Resources/zh-Hans.lproj/Localizable.strings",
    "it": ROOT / "ADBClient/Resources/it.lproj/Localizable.strings",
}
ENTRY = re.compile(r'^"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)";', re.M)
PLACEHOLDER = re.compile(r"%(?:\d+\$)?(?:@|lld|ld|d|f|s)")


def load(path: Path) -> dict:
    entries = {}
    duplicates = []
    for key, value in ENTRY.findall(path.read_text(encoding="utf-8")):
        if key in entries:
            duplicates.append(key)
        entries[key] = value
    if duplicates:
        print(f"FAIL {path}: duplicate keys: {duplicates}")
        sys.exit(1)
    return entries


def main() -> int:
    tables = {name: load(path) for name, path in TABLES.items()}
    for name, entries in tables.items():
        print(f"{name}: {len(entries)} entries")
    zh, it = tables["zh-Hans"], tables["it"]
    failed = False
    for name, missing in [("it missing zh keys", set(zh) - set(it)),
                          ("zh missing it keys", set(it) - set(zh))]:
        if missing:
            failed = True
            print(f"FAIL {name}: {sorted(missing)[:20]}")
    for name, entries in tables.items():
        for key, value in entries.items():
            if sorted(PLACEHOLDER.findall(key)) != sorted(PLACEHOLDER.findall(value)):
                failed = True
                print(f"FAIL {name} placeholder mismatch: {key!r} -> {value!r}")
    print("LOCALIZATION CHECK FAILED" if failed else "LOCALIZATION CHECK PASSED")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
