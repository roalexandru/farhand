#!/usr/bin/env bash
# Copies the iPhone app's session metrics log (first frame, recovery, stats, end) off a
# USB/Wi-Fi-paired device and prints it. Usage: scripts/pull-iphone-metrics.sh [device-udid]
set -euo pipefail
DEV="${1:-$(xcrun devicectl list devices 2>/dev/null | awk '/iPhone/ && /available|connected/ {print $3; exit}')}"
[ -n "$DEV" ] || { echo "No paired iPhone found; pass its UDID."; exit 1; }
OUT="${TMPDIR:-/tmp}/farhand-metrics.jsonl"
xcrun devicectl device copy from --device "$DEV" --domain-type appDataContainer \
  --domain-identifier ai.pmnotes.farhand.ios \
  --source "Library/Application Support/Farhand/metrics.jsonl" --destination "$OUT" >/dev/null
cat "$OUT"
