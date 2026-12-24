#!/bin/bash
# Runs every self-test and renders the snapshots from build/Islet.app, side by side, in a copy with
# its own bundle id so your real settings are never touched. Usage: Scripts/test.sh [output folder]
cd "$(dirname "$0")/.."
OUT="${1:-$(mktemp -d)}"; mkdir -p "$OUT/shots"
APP="$OUT/IsletTest.app"; rm -rf "$APP"; ditto build/Islet.app "$APP"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier app.islet.selftest" "$APP/Contents/Info.plist"
codesign --force --sign - "$APP" 2>/dev/null
X="$APP/Contents/MacOS/Islet"; bad=0
for t in features linger clipboard; do "$X" --selftest-$t > "$OUT/$t.txt" 2>&1 & eval "p_$t=$!"; done
"$X" --snapshot "$OUT/shots" > "$OUT/snapshots.txt" 2>&1 & s=$!
for t in clipboard linger features; do
  eval "wait \$p_$t"; r=$?; [ $r = 0 ] || bad=1
  echo "$t: exit $r"; grep -iE 'fail|✗|✘' "$OUT/$t.txt"; tail -1 "$OUT/$t.txt"
done
wait $s || bad=1; echo "snapshots: $(ls "$OUT/shots" | wc -l | tr -d ' ')"; echo "details: $OUT"
exit $bad
