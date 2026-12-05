#!/usr/bin/env bash
# Deploys the Worker to Cloudflare from scratch or as an update. Needs `npx wrangler login`.
# - Creates the D1 database once and writes its id into wrangler.jsonc.
# - farhand.pmnotes.ai is a Workers custom domain: deploy creates its DNS record + cert.
# - Generates TOKEN_SECRET and TELEMETRY_SALT if they aren't set. TURN secrets are optional (STUN-only without them).
# Order: tests, then secrets (an existing Worker), schema, deploy. Nothing remote changes
# before the tests pass. Safe to re-run.
#
#   scripts/deploy-worker.sh                 # update
#   FIRST_DEPLOY=1 scripts/deploy-worker.sh  # the Worker doesn't exist yet
#   SET_TURN=1 scripts/deploy-worker.sh      # asks for the TURN key id and API token (not echoed)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT/worker"
# Dependencies exactly as locked, and wrangler only from them: `npx wrangler` on a checkout
# without node_modules would fetch whatever is newest and run it with the Cloudflare login.
npm ci --silent
WR="npx --no-install wrangler"
$WR whoami >/dev/null 2>&1 || { echo "Run: cd worker && npx --no-install wrangler login"; exit 1; }

d1_id() {
  $WR d1 list --json 2>/dev/null | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{try{const db=JSON.parse(s).find(d=>d.name==="farhand");process.stdout.write(db?db.uuid:"")}catch{}})'
}

echo "1/5 Tests"
# Without the TURN variables: a test run has no business seeing a production token.
env -u TURN_KEY_ID -u TURN_KEY_API_TOKEN npx --no-install vitest run --reporter=dot

echo "2/5 Secrets"
# A failed listing must never read as "no secrets": generating a new TOKEN_SECRET signs every
# device out, and a new TELEMETRY_SALT unlinks all past product data for good.
WORKER_EXISTS=1
if ! have=$($WR secret list --format json 2>/dev/null) \
   || ! printf '%s' "$have" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>process.exit(Array.isArray(JSON.parse(s))?0:1))' 2>/dev/null; then
  if [ "${FIRST_DEPLOY:-}" = 1 ]; then
    WORKER_EXISTS=0; have="[]"
    echo "    no Worker yet: secrets are set after the first deploy"
  else
    echo "    Couldn't list the Worker's secrets (network, login, or the Worker doesn't exist)."
    echo "    Nothing was changed. For the very first deploy run: FIRST_DEPLOY=1 $0"
    exit 1
  fi
fi
has_secret() { printf '%s' "$have" | grep -q "\"$1\""; }
put_secrets() {
  if ! has_secret TOKEN_SECRET; then
    openssl rand -base64 48 | tr -d '\n' | $WR secret put TOKEN_SECRET
    echo "    TOKEN_SECRET generated"
  fi
  # Pseudonymous analytics ids (docs/telemetry.md). Rotating it unlinks all past product data.
  if ! has_secret TELEMETRY_SALT; then
    openssl rand -base64 48 | tr -d '\n' | $WR secret put TELEMETRY_SALT
    echo "    TELEMETRY_SALT generated"
  fi
  local s v
  for s in TURN_KEY_ID TURN_KEY_API_TOKEN; do
    v="${!s:-}"
    if [ "${SET_TURN:-}" = 1 ] && [ -z "$v" ]; then
      # Typed here rather than passed as VAR=… on the command line, which shell history keeps.
      read -r -s -p "    $s: " v </dev/tty; echo
    fi
    if [ -n "$v" ] && { [ "${SET_TURN:-}" = 1 ] || ! has_secret "$s"; }; then
      printf '%s' "$v" | $WR secret put "$s"; echo "    $s set"
    elif ! has_secret "$s"; then
      echo "    $s not set: sessions use STUN only (no TURN relay). See docs/setup.md §1 step 3."
    fi
  done
}
[ "$WORKER_EXISTS" = 1 ] && put_secrets

echo "3/5 D1 database"
if grep -q '00000000-0000-0000-0000-000000000000' wrangler.jsonc; then
  id=$(d1_id)
  if [ -z "$id" ]; then $WR d1 create farhand >/dev/null; id=$(d1_id); fi
  [[ "$id" =~ ^[0-9a-f-]{36}$ ]] || { echo "Couldn't create or find the farhand D1 database"; exit 1; }
  sed -i '' "s/00000000-0000-0000-0000-000000000000/$id/" wrangler.jsonc
fi
echo "    farhand = $(grep -o '"database_id": "[^"]*"' wrangler.jsonc | cut -d'"' -f4)"
$WR d1 migrations apply farhand --remote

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

echo "5/5 Secrets (first deploy)"
if [ "$WORKER_EXISTS" = 0 ]; then put_secrets; else echo "    already set"; fi

echo "Smoke test"
for i in $(seq 1 30); do
  if curl -fsS -X POST https://farhand.pmnotes.ai/api/v1/auth/challenge -H 'content-type: application/json' -d '{}' 2>/dev/null; then
    echo; echo "Deployed: https://farhand.pmnotes.ai"; exit 0
  fi
  sleep 5   # a new custom domain's certificate can take a minute
done
echo "Deployed, but https://farhand.pmnotes.ai isn't answering yet (DNS/cert still provisioning?)."; exit 1
