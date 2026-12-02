#!/usr/bin/env bash
# Pull, build and open AIME Shuffler on this Mac (no Apple developer team needed).
# Only opens the app when the build succeeds; otherwise prints the errors.
set -uo pipefail
cd "$(dirname "$0")/.."

git pull --ff-only || echo "(git pull skipped: local changes or no network)"
[ -f Resources/MathView/vendor/katex.min.js ] || ./scripts/fetch-katex.sh
[ -f Resources/Bank/problems.sqlite ] || cp ../pipeline/dist/problems.sqlite Resources/Bank/ 2>/dev/null || true
xcodegen -q || { echo "xcodegen failed (brew install xcodegen)"; exit 1; }

echo "Building… (the first build takes a few minutes)"
xcodebuild -project AIMEShuffler.xcodeproj -scheme AIMEShuffler -destination 'platform=macOS' \
  -derivedDataPath build CODE_SIGNING_ALLOWED=NO build > build.log 2>&1
if grep -q "BUILD SUCCEEDED" build.log; then
  echo "Build succeeded. Opening the app."
  pkill -x AIMEShuffler 2>/dev/null; sleep 0.5
  open build/Build/Products/Debug/AIMEShuffler.app
else
  echo "BUILD FAILED. The errors (paste these to Claude):"
  grep -E "error:" build.log | sort -u | head -40
  echo "(full log: app/build.log)"
  exit 1
fi
