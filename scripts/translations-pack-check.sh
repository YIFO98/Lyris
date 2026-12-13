#!/usr/bin/env bash
# CI check: the pack generator writes format 2 with the same line hashes as
# `SharedLineKey.key(for:)` in LyrisKit, converts a format-1 pack, and leaves
# no lyric text in the keys. Uses a throwaway archive; prints one result line.
set -euo pipefail
cd "$(dirname "$0")/.."
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

mkdir -p "$WORK/archive/Zeta"
cat > "$WORK/archive/Zeta/golden.json" <<'JSON'
{"lyricsKey": "golden hour|zeta|182", "identity": "anthropic:claude~poetic",
 "targetLanguage": "zh-Hans", "fingerprint": "fp-golden", "storedAt": "2026-12-12T00:00:00Z",
 "source": "spotify", "title": "Golden Hour", "artist": "Zeta",
 "translations": {"Golden hour": "落日熔金之时", "Zeta": "Zeta"}}
JSON
cat > "$WORK/old.json" <<'JSON'
{"formatVersion": 1, "entries": [{"lyricsKey": "first snow|alpha|195", "targetLanguage": "zh-Hans",
 "fingerprint": "fp-snow", "title": "First Snow", "artist": "Alpha", "style": "natural",
 "translations": {"First snow": "初雪", "夜に駆ける": "向夜晚奔去"}}]}
JSON

scripts/sync-translations-pack.sh --archive-dir "$WORK/archive" --merge "$WORK/old.json" --output "$WORK/pack.json" >/dev/null
python3 -I scripts/check-translations-pack.py "$WORK/pack.json" >/dev/null

fail() { echo "TRANSLATIONS-PACK-CHECK FAILED: $1"; exit 1; }
# Reference values, also asserted in SharedTranslationPackTests.
grep -q '"h1:d826d27be54d90af": "落日熔金之时"' "$WORK/pack.json" || fail "Golden hour hash"
grep -q '"h1:ab6d20c5b42bc75e": "初雪"' "$WORK/pack.json" || fail "First snow hash"
grep -q '"h1:6fe76f84da5e87b6": "向夜晚奔去"' "$WORK/pack.json" || fail "Japanese line hash"
for text in '"Golden hour"' '"First snow"' '"夜に駆ける"' storedAt '"source"' spotify; do
  if grep -qF "$text" "$WORK/pack.json"; then fail "$text is in the pack"; fi
done
# A line "translated" to itself is dropped, so the archive song keeps one line.
python3 -I -c 'import json,sys; e=[x for x in json.load(open(sys.argv[1]))["entries"] if x["artist"]=="Zeta"][0]; sys.exit(len(e["translations"])!=1)' "$WORK/pack.json" \
  || fail "untranslated line kept"
echo "TRANSLATIONS-PACK-CHECK OK"
