#!/usr/bin/env bash
# Deploys the Worker to Cloudflare from scratch or as an update. Needs `npx wrangler login`.
# - Creates the D1 database once and writes its id into wrangler.jsonc.
# - farhand.pmnotes.ai is a Workers custom domain: deploy creates its DNS record + cert.
# - Generates TOKEN_SECRET and TELEMETRY_SALT if they aren't set. TURN secrets are optional (STUN-only without them).
# Safe to re-run.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT/worker"
WR="npx wrangler"
$WR whoami >/dev/null 2>&1 || { echo "Run: cd worker && npx wrangler login"; exit 1; }

d1_id() {
  $WR d1 list --json 2>/dev/null | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{try{const db=JSON.parse(s).find(d=>d.name==="farhand");process.stdout.write(db?db.uuid:"")}catch{}})'
}

echo "1/5 D1 database"
if grep -q '00000000-0000-0000-0000-000000000000' wrangler.jsonc; then
  id=$(d1_id)
  if [ -z "$id" ]; then $WR d1 create farhand >/dev/null; id=$(d1_id); fi
  [ -n "$id" ] || { echo "Couldn't create or find the farhand D1 database"; exit 1; }
  sed -i '' "s/00000000-0000-0000-0000-000000000000/$id/" wrangler.jsonc
fi
echo "    farhand = $(grep -o '"database_id": "[^"]*"' wrangler.jsonc | cut -d'"' -f4)"

echo "2/5 Schema"
$WR d1 migrations apply farhand --remote

echo "3/5 Tests"
npx vitest run --reporter=dot

echo "4/5 Deploy"
# Once a Sparkle feed is live, deploying a config without the UPDATES bucket would 404
# the feed: updates break, and release-mac.sh would mistake it for a first release.
if ! grep -Eq '^[[:space:]]*"r2_buckets"' wrangler.jsonc; then
  feed=$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 https://farhand.pmnotes.ai/appcast.xml || echo 000)
  if [ "$feed" = 200 ]; then
    echo "    The live Worker serves /appcast.xml, but r2_buckets is commented out in wrangler.jsonc."
    echo "    Deploying would break Mac updates. Uncomment it (docs/setup.md §2b) and re-run."
    exit 1
  fi
fi
$WR deploy

echo "5/5 Secrets"
have=$($WR secret list --format json 2>/dev/null || echo "[]")
if ! echo "$have" | grep -q '"TOKEN_SECRET"'; then
  openssl rand -base64 48 | tr -d '\n' | $WR secret put TOKEN_SECRET
  echo "    TOKEN_SECRET generated"
fi
# Pseudonymous analytics ids (docs/telemetry.md). Rotating it unlinks all past product data.
if ! echo "$have" | grep -q '"TELEMETRY_SALT"'; then
  openssl rand -base64 48 | tr -d '\n' | $WR secret put TELEMETRY_SALT
  echo "    TELEMETRY_SALT generated"
fi
for s in TURN_KEY_ID TURN_KEY_API_TOKEN; do
  if ! echo "$have" | grep -q "\"$s\""; then
    if [ -n "${!s:-}" ]; then printf '%s' "${!s}" | $WR secret put "$s"; echo "    $s set from environment"
    else echo "    $s not set: sessions use STUN only (no TURN relay). See docs/setup.md §1 step 3."; fi
  fi
done

echo "Smoke test"
for i in $(seq 1 30); do
  if curl -fsS -X POST https://farhand.pmnotes.ai/api/v1/auth/challenge -H 'content-type: application/json' -d '{}' 2>/dev/null; then
    echo; echo "Deployed: https://farhand.pmnotes.ai"; exit 0
  fi
  sleep 5   # a new custom domain's certificate can take a minute
done
echo "Deployed, but https://farhand.pmnotes.ai isn't answering yet (DNS/cert still provisioning?)."; exit 1
