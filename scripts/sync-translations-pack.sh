#!/usr/bin/env bash
# Exports and merges sanitized non-system translations into `translations-pack.json`
# for the open-source `Lyris-Translations` repository or Cloudflare Pages mirror.
#
# Zero timestamps (`storedAt`), zero player `source` tags, and zero API endpoints
# are ever written into the output file.
#
# Usage:
#   scripts/sync-translations-pack.sh [--archive-dir <TranslationsDir>] \
#     [--merge <existing-translations-pack.json>] \
#     [--output <translations-pack.json>]
set -euo pipefail

ARCHIVE_DIR="${LYRIS_TRANSLATIONS_DIR:-$HOME/Library/Application Support/Lyris/Lyrics/Translations}"
MERGE_FILE=""
OUTPUT_FILE="translations-pack.json"

usage() {
  cat <<'EOF'
Usage:
  scripts/sync-translations-pack.sh [options]

Options:
  --archive-dir <dir>   Local Lyris Translations directory to scan
                        (default: ~/Library/Application Support/Lyris/Lyrics/Translations)
  --merge <pack.json>   Existing translations-pack.json to merge non-destructively
                        (local archive entries take priority on matching fingerprint+language)
  --output <pack.json>  Destination JSON path (default: ./translations-pack.json)
  -h, --help            Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --archive-dir)
      [[ $# -ge 2 ]] || { echo "Missing value for --archive-dir" >&2; exit 2; }
      ARCHIVE_DIR="$2"
      shift 2
      ;;
    --merge)
      [[ $# -ge 2 ]] || { echo "Missing value for --merge" >&2; exit 2; }
      MERGE_FILE="$2"
      shift 2
      ;;
    --output)
      [[ $# -ge 2 ]] || { echo "Missing value for --output" >&2; exit 2; }
      OUTPUT_FILE="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

GENERATED_ON="$(TZ=America/Los_Angeles date +%Y-%m-%d)"

python3 - "$ARCHIVE_DIR" "$MERGE_FILE" "$OUTPUT_FILE" "$GENERATED_ON" <<'PY'
import json
import os
import sys
from pathlib import Path

archive_dir = Path(sys.argv[1]).expanduser()
merge_path = Path(sys.argv[2]).expanduser() if sys.argv[2] else None
output_path = Path(sys.argv[3]).expanduser()
generated_on = sys.argv[4]

VALID_STYLES = {"literal", "natural", "poetic"}


def parse_record_parts(record: dict):
    lyrics_key = record.get("lyricsKey")
    identity = record.get("identity")
    target_lang = record.get("targetLanguage")
    if isinstance(lyrics_key, str) and isinstance(identity, str) and isinstance(target_lang, str):
        return lyrics_key.strip(), identity.strip(), target_lang.strip()
    raw_key = record.get("key")
    if not isinstance(raw_key, str):
        return None
    pieces = raw_key.split("|")
    if len(pieces) < 5:
        return None
    return "|".join(pieces[:3]).strip(), "|".join(pieces[3:-1]).strip(), pieces[-1].strip()


def extract_style(identity: str) -> str:
    if "~" in identity:
        suffix = identity.rsplit("~", 1)[-1].strip()
        if suffix in VALID_STYLES:
            return suffix
    return "natural"


def clean_str(val):
    if isinstance(val, str):
        s = val.strip()
        return s if s else None
    return None


def clean_translations(raw):
    if not isinstance(raw, dict):
        return {}
    out = {}
    for k, v in raw.items():
        if isinstance(k, str) and isinstance(v, str) and k.strip() and v.strip():
            out[k] = v.strip()
    return out


# Keyed by (fingerprint, targetLanguage) -> (tier, stored_at_str, entry_dict)
# tier: 2 = personal local API translation, 1 = local community:shared, 0 = merged pack entry
best = {}

if merge_path and merge_path.is_file():
    with merge_path.open("r", encoding="utf-8") as f:
        existing_pack = json.load(f)
    for item in existing_pack.get("entries", []):
        if not isinstance(item, dict):
            continue
        fp = clean_str(item.get("fingerprint"))
        lang = clean_str(item.get("targetLanguage"))
        lyrics_key = clean_str(item.get("lyricsKey"))
        trans = clean_translations(item.get("translations"))
        if not (fp and lang and lyrics_key and trans):
            continue
        style = clean_str(item.get("style"))
        if style not in VALID_STYLES:
            style = "natural"
        entry = {
            "lyricsKey": lyrics_key,
            "targetLanguage": lang,
            "fingerprint": fp,
            "style": style,
            "translations": dict(sorted(trans.items())),
        }
        title = clean_str(item.get("title"))
        artist = clean_str(item.get("artist"))
        if title:
            entry["title"] = title
        if artist:
            entry["artist"] = artist
        best[(fp, lang)] = (0, "", entry)

if archive_dir.is_dir():
    explanations_root = (archive_dir / "Explanations").resolve()
    for root, dirs, files in os.walk(archive_dir):
        dirs[:] = [
            d for d in dirs
            if not d.startswith(".") and (Path(root) / d).resolve() != explanations_root
        ]
        for fname in files:
            if fname.startswith(".") or not fname.lower().endswith(".json"):
                continue
            fpath = Path(root) / fname
            try:
                with fpath.open("r", encoding="utf-8") as f:
                    rec = json.load(f)
            except Exception:
                continue
            if not isinstance(rec, dict):
                continue
            parts = parse_record_parts(rec)
            if not parts:
                continue
            lyrics_key, identity, lang = parts
            if not lyrics_key or not identity or not lang:
                continue
            if identity.lower().startswith("apple"):
                continue
            fp = clean_str(rec.get("fingerprint"))
            trans = clean_translations(rec.get("translations"))
            if not (fp and trans):
                continue

            pieces = lyrics_key.split("|")
            title = clean_str(rec.get("title")) or (clean_str(pieces[0]) if len(pieces) >= 1 else None)
            artist = clean_str(rec.get("artist")) or (clean_str(pieces[1]) if len(pieces) >= 2 else None)
            style = extract_style(identity)
            is_shared = identity == "community:shared" or identity.startswith("community:shared~")
            tier = 1 if is_shared else 2
            stored_at = clean_str(rec.get("storedAt")) or ""

            entry = {
                "lyricsKey": lyrics_key,
                "targetLanguage": lang,
                "fingerprint": fp,
                "style": style,
                "translations": dict(sorted(trans.items())),
            }
            if title:
                entry["title"] = title
            if artist:
                entry["artist"] = artist

            dedup_key = (fp, lang)
            candidate_rank = (tier, stored_at)
            if dedup_key not in best or candidate_rank >= (best[dedup_key][0], best[dedup_key][1]):
                best[dedup_key] = (tier, stored_at, entry)

entries = [v[2] for v in best.values()]
entries.sort(
    key=lambda e: (
        (e.get("artist") or "").lower(),
        (e.get("title") or "").lower(),
        e["lyricsKey"],
        e["targetLanguage"],
        e["fingerprint"],
    )
)

pack = {
    "count": len(entries),
    "entries": entries,
    "formatVersion": 1,
    "generatedOn": generated_on,
}

output_path.parent.mkdir(parents=True, exist_ok=True)
tmp_path = output_path.with_suffix(output_path.suffix + ".tmp")
with tmp_path.open("w", encoding="utf-8") as f:
    json.dump(pack, f, ensure_ascii=False, indent=2, sort_keys=True)
    f.write("\n")
tmp_path.replace(output_path)

print(f"✓ Wrote {len(entries)} sanitized entries to {output_path} (generatedOn={generated_on})")
PY
