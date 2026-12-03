#!/usr/bin/env bash
# Render every problem and solution in the bank through the app's math page and list
# anything that doesn't come out as math (KaTeX errors, raw LaTeX left in the text).
#   ./scripts/check-math.sh                      checks ../pipeline/dist/problems.sqlite
#   ./scripts/check-math.sh path/to/bank.sqlite
# Needs Node.js (brew install node). Set SHOW=200 to list more examples per kind.
set -euo pipefail
cd "$(dirname "$0")/.."
command -v node >/dev/null || { echo "Needs Node.js: brew install node"; exit 1; }
[ -f Resources/MathView/vendor/katex.min.js ] || ./scripts/fetch-katex.sh
[ -d scripts/mathcheck/node_modules/jsdom ] || (cd scripts/mathcheck && npm install --silent)
node scripts/mathcheck/check.js "${1:-../pipeline/dist/problems.sqlite}"
