#!/usr/bin/env bash
# Downloads KaTeX + markdown-it into Resources/MathView/vendor so math renders offline.
set -euo pipefail
cd "$(dirname "$0")/../Resources/MathView"
mkdir -p vendor && cd vendor
tmp=$(mktemp -d)
curl -sSL https://registry.npmjs.org/katex/-/katex-0.16.11.tgz | tar xz -C "$tmp"
cp "$tmp/package/dist/katex.min.js" "$tmp/package/dist/katex.min.css" .
cp "$tmp/package/dist/contrib/auto-render.min.js" .
rm -rf fonts && cp -R "$tmp/package/dist/fonts" fonts
curl -sSL https://registry.npmjs.org/markdown-it/-/markdown-it-14.1.0.tgz | tar xz -C "$tmp"
cp "$tmp/package/dist/markdown-it.min.js" .
rm -rf "$tmp"
echo "vendor ready: $(ls | tr '\n' ' ')"
