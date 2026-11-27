#!/usr/bin/env bash
# Renders the staged desktop to a PNG for the headless host (FARHAND_DEMO_FRAME).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="${1:-$HERE/demo-desktop.png}"
"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless=new --disable-gpu --hide-scrollbars \
  --force-device-scale-factor=1 --window-size=1920,1080 --screenshot="$OUT" "file://$HERE/demo-desktop.html" 2>/dev/null
echo "$OUT"
