#!/bin/bash
# Opens Lyris with its surfaces on screen, reads its windows through System
# Events the way VoiceOver or a window manager does, and fails if the app's
# main thread stops answering afterwards.
#
#   scripts/ax-check.sh                     everything at once
#   AX_SCENARIOS="card sheet" scripts/ax-check.sh   one run per scenario
#
# Scenario names are in PreviewRenderer.holdForAccessibilityClient. Run by CI.
set -u
APP_BUNDLE="${APP_BUNDLE:-.build/Lyris.app}"
OUT="$PWD/.build"
HERE="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$OUT/previews"
failed=""

for scenario in ${AX_SCENARIOS:-all}; do
  log="$OUT/ax-$scenario.log"
  LYRIS_LANGUAGE=zh-Hans LYRIS_PREVIEW_SET=accessibility LYRIS_AX_SCENARIO="$scenario" LYRIS_AX_HOLD=90 \
    LYRIS_RENDER_PREVIEWS="$OUT/previews" "$APP_BUNDLE/Contents/MacOS/Lyris" > "$log" 2>&1 &
  app=$!
  sleep 8
  for pass in 1 2; do
    osascript "$HERE/ax-walk.applescript" "$app" > "$OUT/ax-walk.txt" 2>&1 &
    client=$!
    ( sleep 20; kill "$client" 2>/dev/null ) >/dev/null 2>&1 &
    wait "$client" 2>/dev/null || echo "[$scenario] AX-WALK did not finish"
    sed "s/^/[$scenario] /" "$OUT/ax-walk.txt"
    sleep 1
  done
  before=$(grep -c AX-HEARTBEAT "$log" || true)
  sleep 3
  after=$(grep -c AX-HEARTBEAT "$log" || true)
  grep -v AX-HEARTBEAT "$log" | tail -8 | sed "s/^/[$scenario] /" || true
  if [ "$after" -le "$before" ]; then
    echo "AX-CHECK HANG $scenario (heartbeat stopped at $after)"
    if [ -z "$failed" ]; then
      sample "$app" 1 -file "$OUT/ax-sample.txt" >/dev/null 2>&1 || true
      head -140 "$OUT/ax-sample.txt" || true
    fi
    failed="$failed $scenario"
    kill -9 "$app" 2>/dev/null || true
  else
    echo "AX-CHECK OK $scenario (heartbeats $before -> $after)"
    kill "$app" 2>/dev/null || true
  fi
  wait "$app" 2>/dev/null || true
done

for file in "$OUT"/previews/ax-*.png; do
  [ -f "$file" ] || continue
  name="$(basename "$file" .png)"
  sips -s format jpeg -s formatOptions 75 "$file" --out "$OUT/$name.jpg" >/dev/null 2>&1 || continue
  echo "PREVIEW-BEGIN $name"
  base64 -i "$OUT/$name.jpg"
  echo "PREVIEW-END $name"
done

if [ -n "$failed" ]; then
  echo "AX-CHECK FAILED:$failed"
  exit 1
fi
echo "AX-CHECK ALL OK"
