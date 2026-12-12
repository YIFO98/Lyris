#!/bin/bash
# Checks the four-character codes Lyris sends to the Music app against the
# scripting dictionary of the Music app on this Mac. The codes and the terms
# they stand for are read from the "// Music sdef:" comments in
# PlayerBridge.swift, so there is no second list to keep in step. Run by CI.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SOURCE="$HERE/../Sources/Lyris/Playback/PlayerBridge.swift"
APP="${MUSIC_APP:-/System/Applications/Music.app}"
DICTIONARY="$(mktemp)"
trap 'rm -f "$DICTIONARY"' EXIT

if ! sdef "$APP" > "$DICTIONARY" 2>/dev/null || [ ! -s "$DICTIONARY" ]; then
  echo "SDEF-CHECK FAILED: could not read the scripting dictionary of $APP"
  exit 1
fi

pairs="$(sed -nE 's/.*fourCharCode\("(.{4})"\).*\/\/ Music sdef: ([a-z]+) ?(.*)$/\1|\2|\3/p' "$SOURCE")"
suite="$(printf '%s\n' "$pairs" | awk -F'|' '$2 == "suite" { print $1 }')"
if [ -z "$suite" ]; then
  echo "SDEF-CHECK FAILED: no suite code found in $SOURCE"
  exit 1
fi

checked=0
missing=0
while IFS='|' read -r code kind name; do
  [ -n "$code" ] || continue
  [ "$kind" = suite ] && continue
  expected="$code"
  [ "$kind" = command ] && expected="$suite$code"
  checked=$((checked + 1))
  if grep -F "<$kind " "$DICTIONARY" | grep -F "name=\"$name\"" | grep -qF "code=\"$expected\""; then
    continue
  fi
  missing=$((missing + 1))
  echo "SDEF-CHECK MISMATCH $kind \"$name\": Lyris sends $expected, the dictionary says:"
  grep -F "<$kind " "$DICTIONARY" | grep -F "name=\"$name\"" | sed 's/^[[:space:]]*/    /' | head -5
done <<LIST
$pairs
LIST

if [ "$checked" -lt 20 ]; then
  echo "SDEF-CHECK FAILED: only $checked codes found in $SOURCE"
  exit 1
fi
if [ "$missing" -gt 0 ]; then
  echo "SDEF-CHECK FAILED: $missing of $checked codes differ"
  exit 1
fi
echo "SDEF-CHECK OK ($checked codes match $(basename "$APP"))"
