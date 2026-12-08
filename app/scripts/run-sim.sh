#!/usr/bin/env bash
# Build AIME Shuffler and open it in the iPhone or iPad Simulator on this Mac.
#   ./scripts/run-sim.sh          iPhone
#   ./scripts/run-sim.sh ipad     iPad
# No Apple developer team needed. Needs an iOS Simulator runtime
# (Xcode > Settings > Components, install iOS once).
set -uo pipefail
cd "$(dirname "$0")/.."

KIND="${1:-iphone}"
case "$KIND" in
  iphone) MATCH="iPhone" ;;
  ipad)   MATCH="iPad" ;;
  *) echo "Usage: $0 [iphone|ipad]"; exit 1 ;;
esac

git pull --ff-only || echo "(git pull skipped: local changes or no network)"
[ -f Resources/MathView/vendor/katex.min.js ] || ./scripts/fetch-katex.sh
BANK=../pipeline/dist/problems.sqlite
if [ -f "$BANK" ] && { [ ! -f Resources/Bank/problems.sqlite ] || [ "$BANK" -nt Resources/Bank/problems.sqlite ]; }; then
  echo "Copying the newest problem bank into the app"
  cp "$BANK" Resources/Bank/problems.sqlite
  [ -d ../pipeline/dist/assets ] && rm -rf Resources/Bank/assets && cp -R ../pipeline/dist/assets Resources/Bank/assets
  rm -rf build-sim/Build/Products/Debug-iphonesimulator/AIMEShuffler.app
fi
xcodegen -q || { echo "xcodegen failed (brew install xcodegen)"; exit 1; }

# Newest simulator of that kind: a booted one if there is one, else the last one listed
# (the list is grouped by iOS version, oldest first). Prefers Pro models.
LIST=$(xcrun simctl list devices available | grep -E "^\s+$MATCH")
LINE=$(echo "$LIST" | grep "(Booted)" | head -1)
[ -z "$LINE" ] && LINE=$(echo "$LIST" | grep " Pro" | tail -1)
[ -z "$LINE" ] && LINE=$(echo "$LIST" | tail -1)
UDID=$(echo "$LINE" | grep -oE '[0-9A-F]{8}-([0-9A-F]{4}-){3}[0-9A-F]{12}')
if [ -z "$UDID" ]; then
  echo "No $MATCH simulator found. In Xcode: Settings > Components, install an iOS runtime, then rerun."
  exit 1
fi
NAME=$(echo "$LINE" | sed -E 's/^ +//; s/ \(.*//')
echo "Using simulator: $NAME"

APP=build-sim/Build/Products/Debug-iphonesimulator/AIMEShuffler.app
rm -rf "$APP"   # a half-written app left by an interrupted build can't be installed
echo "Building… (the first build takes a few minutes)"
xcodebuild -project AIMEShuffler.xcodeproj -scheme AIMEShuffler -destination "id=$UDID" \
  -derivedDataPath build-sim CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO build > build-sim.log 2>&1
# ("-" = sign locally, the way Xcode's Run does; no Apple team or bundle ID of yours involved)
if ! grep -q "BUILD SUCCEEDED" build-sim.log; then
  echo "BUILD FAILED. The errors (paste these to Claude):"
  grep -E "error:" build-sim.log | sort -u | head -40
  echo "(full log: app/build-sim.log)"
  exit 1
fi

BUNDLE_ID=$(/usr/libexec/PlistBuddy -c "Print CFBundleIdentifier" "$APP/Info.plist" 2>/dev/null)
for p in "$APP"/PlugIns/*.appex; do
  [ -d "$p" ] || continue
  if ! /usr/libexec/PlistBuddy -c "Print CFBundleIdentifier" "$p/Info.plist" >/dev/null 2>&1; then
    echo "The built $(basename "$p") has no bundle ID. Run: rm -rf build-sim && ./scripts/run-sim.sh"; exit 1
  fi
done
if [ -z "$BUNDLE_ID" ]; then
  echo "The built app has no bundle ID. Run: rm -rf build-sim && ./scripts/run-sim.sh"; exit 1
fi
xcrun simctl boot "$UDID" 2>/dev/null || true   # already booted is fine
# Open the Simulator window by its app ID, wherever this Xcode keeps it.
open -b com.apple.iphonesimulator 2>/dev/null \
  || open -a Simulator 2>/dev/null \
  || echo "(Couldn't open the Simulator window; the app still installs. Open Xcode > Open Developer Tool > Simulator to see it.)"
xcrun simctl bootstatus "$UDID" -b > /dev/null
if ! xcrun simctl install "$UDID" "$APP"; then
  echo
  echo "Install failed. Bundles inside the app and their IDs (paste this to Claude):"
  find "$APP" \( -name "*.appex" -o -name "*.bundle" -o -name "*.framework" -o -name "*.app" \) -maxdepth 3 | while read -r b; do
    plist="$b/Info.plist"; [ -f "$plist" ] || plist="$b/Contents/Info.plist"
    echo "  ${b#$APP/}: $(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$plist" 2>&1 | head -1)"
  done
  exit 1
fi
xcrun simctl terminate "$UDID" "$BUNDLE_ID" 2>/dev/null || true
xcrun simctl launch "$UDID" "$BUNDLE_ID" > /dev/null && echo "Running on $NAME."
