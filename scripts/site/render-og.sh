#!/usr/bin/env bash
# Renders the social preview image (1200×630) to site/assets/og.png.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="${1:-$HERE/../../site/assets/og.png}"
"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless=new --disable-gpu --hide-scrollbars \
  --force-device-scale-factor=1 --window-size=1200,630 --screenshot="$OUT" "file://$HERE/og.html" 2>/dev/null
echo "$OUT"
