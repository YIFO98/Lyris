#!/bin/bash
# Lyris asks the player what is playing with Apple events addressed to the
# player's process ID. An event addressed to an app by its bundle
# identifier launches the app when it is not running, which is how a player
# the user had just quit came straight back. This sends events the way
# Lyris does (LYRIS_PREVIEW_SET=events) to System Events, kills it, keeps
# sending, and checks that nothing brought it back. Then the same with the
# Music app through Lyris's own bridge, when this Mac lets Lyris talk to it.
# Run by CI.
set -u
APP_BUNDLE="${APP_BUNDLE:-.build/Lyris.app}"
OUT="$PWD/.build"
mkdir -p "$OUT/previews"
log="$OUT/events-check.log"

# Something to address: System Events starts when a script first asks.
osascript -e 'tell application "System Events" to get name' >/dev/null 2>&1 || true

started_music=""
if ! pgrep -x Music >/dev/null 2>&1; then
  open -gj -a Music >/dev/null 2>&1 && started_music=1
  for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
    pgrep -x Music >/dev/null 2>&1 && break
    sleep 1
  done
  sleep 3
fi

target="$(pgrep -x "System Events" | head -1)"
echo "EVENTS-CHECK System Events is process ${target:-none}"

LYRIS_PREVIEW_SET=events LYRIS_PROBE_PID="$target" LYRIS_PROBE_MUSIC=1 LYRIS_RENDER_PREVIEWS="$OUT/previews" \
  "$APP_BUNDLE/Contents/MacOS/Lyris" > "$log" 2>&1 &
app=$!
( sleep 90; kill -9 "$app" 2>/dev/null ) >/dev/null 2>&1 &
wait "$app" 2>/dev/null
cat "$log"
# Only the Music this script opened is closed again.
[ -n "$started_music" ] && pkill -x Music >/dev/null 2>&1

# Lyris killed it and went on asking for two seconds. Is it back?
back="$(pgrep -x "System Events" | head -1)"
echo "EVENTS-CHECK after the kill System Events is process ${back:-none}"
# For comparison: the same question by bundle identifier does launch it.
if [ -z "$back" ]; then
  osascript -e 'tell application id "com.apple.systemevents" to get name' >/dev/null 2>&1
  sleep 1
  if pgrep -x "System Events" >/dev/null 2>&1; then
    echo "EVENTS-CHECK for comparison: an event by bundle identifier started System Events again"
  fi
fi

if grep -q '^EVENTS-PROBE skipped' "$log" || grep -q '^EVENTS-PROBE error=-1743' "$log"; then
  echo "EVENTS-CHECK SKIPPED: this machine does not let Lyris send Apple events"
  exit 0
fi
failed=""
grep -q '^EVENTS-PROBE name=System Events$' "$log" || failed="$failed name"
grep -Eq '^EVENTS-PROBE processes=[1-9][0-9]* first=named$' "$log" || failed="$failed elements"
grep -Eq '^EVENTS-PROBE missing=-[0-9]+ endsTheReading=false$' "$log" || failed="$failed missing-property"
grep -Eq '^EVENTS-PROBE afterKill sends=[1-9][0-9]* ' "$log" || failed="$failed sends-after-kill"
[ -z "$back" ] || failed="$failed relaunch"
if grep -q '^MUSIC-PROBE afterKill .* relaunched=yes$' "$log"; then
  failed="$failed music-relaunch"
fi
if [ -n "$failed" ]; then
  echo "EVENTS-CHECK FAILED:$failed"
  exit 1
fi
echo "EVENTS-CHECK OK"
