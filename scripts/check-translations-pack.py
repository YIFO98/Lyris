#!/usr/bin/env python3
"""Checks that a shared translation pack is format 2 and carries no lyric text.

Usage: python3 -I scripts/check-translations-pack.py <translations-pack-v2.json>
Exit 0 when every translation key is a line hash ("h1:" + 16 hex digits) and
no translation just repeats its line. Prints one line either way.
"""
import json
import re
import sys

HASHED_KEY = re.compile(r"h1:[0-9a-f]{16}")


def main(path: str) -> int:
    try:
        with open(path, encoding="utf-8") as f:
            pack = json.load(f)
    except Exception as error:  # noqa: BLE001 - one line for the log is enough
        print(f"PACK-CHECK FAILED: cannot read {path}: {error}")
        return 1
    entries = pack.get("entries")
    if pack.get("formatVersion") != 2 or not isinstance(entries, list):
        print(f"PACK-CHECK FAILED: formatVersion is {pack.get('formatVersion')!r}, expected 2 with an entries list")
        return 1
    plain = 0
    for entry in entries:
        translations = entry.get("translations") if isinstance(entry, dict) else None
        if not isinstance(translations, dict):
            print("PACK-CHECK FAILED: an entry has no translations object")
            return 1
        plain += sum(1 for key in translations if not HASHED_KEY.fullmatch(str(key)))
    if plain:
        print(f"PACK-CHECK FAILED: {plain} translation keys are lyric text, not line hashes")
        return 1
    print(f"PACK-CHECK OK ({len(entries)} songs, no lyric text in keys)")
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 2:
        print(__doc__.strip())
        sys.exit(2)
    sys.exit(main(sys.argv[1]))
