#!/bin/bash
# Opens Lyris with every surface and the search sheet on screen, reads its
# windows through System Events the way VoiceOver or a window manager does,
# and fails if the app's main thread stops answering afterwards.
# Usage: scripts/ax-check.sh [path to Lyris.app]   (run by CI)
set -u
APP_BUNDLE="${1:-.build/Lyris.app}"
OUT="$PWD/.build"
LOG="$OUT/ax.log"
mkdir -p "$OUT/previews"

LYRIS_LANGUAGE=zh-Hans LYRIS_PREVIEW_SET=accessibility LYRIS_RENDER_PREVIEWS="$OUT/previews" \
  "$APP_BUNDLE/Contents/MacOS/Lyris" > "$LOG" 2>&1 &
APP=$!
sleep 10

walk() {
  osascript "$(dirname "$0")/ax-walk.applescript" "$APP" &
  local client=$!
  ( sleep 40; kill "$client" 2>/dev/null ) >/dev/null 2>&1 &
  if wait "$client"; then echo "AX-WALK finished"; else echo "AX-WALK did not finish (exit $?)"; fi
}

walk
sleep 2
walk
sleep 2
before=$(grep -c AX-HEARTBEAT "$LOG" || true)
sleep 3
after=$(grep -c AX-HEARTBEAT "$LOG" || true)
grep -v AX-HEARTBEAT "$LOG" | tail -40 || true

if [ "$after" -le "$before" ]; then
  echo "AX-CHECK HANG heartbeat stopped at $after"
  sample "$APP" 1 -file "$OUT/ax-sample.txt" >/dev/null 2>&1 || true
  head -260 "$OUT/ax-sample.txt" || true
  kill -9 "$APP" 2>/dev/null || true
  exit 1
fi
echo "AX-CHECK OK heartbeats $before -> $after"
kill "$APP" 2>/dev/null || true
