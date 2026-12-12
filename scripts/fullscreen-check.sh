#!/bin/bash
# With "在全屏应用上方也显示" off, Lyris takes its overlay down on a display
# that a full-screen app covers. This runs the part of Lyris that decides
# that (LYRIS_PREVIEW_SET=fullscreen) next to a real window that is zoomed,
# put into full screen, taken out again, replaced by a window over the whole
# screen, and closed, and checks what Lyris made of each. Run by CI.
set -u
APP_BUNDLE="${APP_BUNDLE:-.build/Lyris.app}"
OUT="$PWD/.build"
HERE="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$OUT/previews"
log="$OUT/fullscreen-check.log"
: > "$log"

if ! swiftc -O "$HERE/fullscreen-window.swift" -o "$OUT/fullscreen-window" 2> "$OUT/fullscreen-window.build.log"; then
  cat "$OUT/fullscreen-window.build.log"
  echo "FULLSCREEN-CHECK FAILED: could not build the test window"
  exit 1
fi

LYRIS_PREVIEW_SET=fullscreen LYRIS_FULLSCREEN_LOG=all LYRIS_PROBE_HOLD=50 LYRIS_RENDER_PREVIEWS="$OUT/previews" \
  "$APP_BUNDLE/Contents/MacOS/Lyris" >> "$log" 2>&1 &
app=$!
sleep 4
"$OUT/fullscreen-window" >> "$log" 2>&1 &
window=$!
( sleep 45; kill "$window" 2>/dev/null ) >/dev/null 2>&1 &
wait "$window" 2>/dev/null
sleep 1
kill "$app" 2>/dev/null || true
wait "$app" 2>/dev/null || true

# The phases, what the window server listed each time Lyris changed its
# mind, and what it listed last before each phase ended, once settled.
awk '
  /^PHASE / {
    if (settled != "") { print "(settled:)"; print settled }
    settled = ""
    mode = ""
    print
    next
  }
  /^FULLSCREEN-CHANGE / { mode = "change"; settled = ""; print; next }
  /^FULLSCREEN-SAME / { mode = "same"; settled = $0; next }
  /^  / {
    if (mode == "change") print
    else if (mode == "same") settled = settled "\n" $0
    next
  }
  { mode = "" }
' "$log"

# What Lyris saw at the end of each phase.
seen="$(awk '
  /^PHASE / {
    if (phase != "") printf "%s=%s ", phase, last
    phase = $2
    last = "unknown"
    next
  }
  /^FULLSCREEN-STATE / { last = ($2 == "covered=[]") ? "clear" : "covered" }
' "$log")"
wanted="zoomed=clear fullscreen=covered windowed=clear borderless=covered closed=clear "
echo "FULLSCREEN-CHECK saw:    $seen"
echo "FULLSCREEN-CHECK wanted: $wanted"
if [ "$seen" != "$wanted" ]; then
  echo "FULLSCREEN-CHECK FAILED"
  exit 1
fi
echo "FULLSCREEN-CHECK OK"
