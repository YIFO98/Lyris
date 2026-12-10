#!/bin/bash
# Clicks the menu-bar icon, lets the app do what the "手动搜索…" button in
# the window under it does (open the search, close that window), then
# clicks the icon once more: that one click has to open the window again.
#
#   scripts/menubar-check.sh
#   MENUBAR_SCENARIOS="menubar+oldclose menubar" scripts/menubar-check.sh
#
# "menubar+oldclose" closes the window with NSWindow.close(), which left
# the icon needing two clicks. Run by CI.
set -u
APP_BUNDLE="${APP_BUNDLE:-.build/Lyris.app}"
OUT="$PWD/.build"
HERE="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$OUT/previews"
failed=""

for scenario in ${MENUBAR_SCENARIOS:-menubar}; do
  log="$OUT/menubar-$scenario.log"
  LYRIS_LANGUAGE=zh-Hans LYRIS_PREVIEW_SET=accessibility LYRIS_AX_SCENARIO="$scenario" LYRIS_AX_HOLD=40 \
    LYRIS_RENDER_PREVIEWS="$OUT/previews" "$APP_BUNDLE/Contents/MacOS/Lyris" > "$log" 2>&1 &
  app=$!
  case "$scenario" in
    *selfclick*)
      sleep 16
      ;;
    *)
      sleep 7
      osascript "$HERE/menubar-click.applescript" "$app" 2>&1 | sed "s/^/[$scenario] first /"
      sleep 6
      osascript "$HERE/menubar-click.applescript" "$app" 2>&1 | sed "s/^/[$scenario] second /"
      sleep 3
      ;;
  esac
  grep -v AX-HEARTBEAT "$log" | tail -20 | sed "s/^/[$scenario] /" || true
  opens=$(grep -c "AX-POPUP open" "$log" || true)
  acted=$(grep -c "AX-POPUP acted" "$log" || true)
  if [ "$acted" -ge 1 ] && [ "$opens" -ge 2 ]; then
    echo "MENUBAR-CHECK OK $scenario (opened $opens times)"
  else
    echo "MENUBAR-CHECK FAIL $scenario (opened $opens times, acted $acted)"
    failed="$failed $scenario"
  fi
  kill -9 "$app" 2>/dev/null || true
  wait "$app" 2>/dev/null || true
done

if [ -n "$failed" ]; then
  echo "MENUBAR-CHECK FAILED:$failed"
  exit 1
fi
echo "MENUBAR-CHECK ALL OK"
