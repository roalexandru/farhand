#!/usr/bin/env bash
# Runs every automated check: protocol vectors, worker tests + typecheck,
# Swift package tests, and zero-warning app builds. Exit code != 0 on any failure.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LOG="${TMPDIR:-/tmp}/farhand-test-all"
mkdir -p "$LOG"
pass() { printf '  \033[32m✔\033[0m %s\n' "$1"; }
fail() { printf '  \033[31m✘\033[0m %s (log: %s)\n' "$1" "$2"; exit 1; }

echo "Secrets"
command -v gitleaks >/dev/null || fail "gitleaks not installed (brew install gitleaks)" "-"
# Every commit on every branch, then files not committed yet (changed or new, not ignored).
{ (cd "$ROOT" && gitleaks git --log-opts="--all" --no-banner --redact .) \
  && (cd "$ROOT" && git ls-files -z -m -o --exclude-standard | while IFS= read -r -d '' f; do
        [ -f "$f" ] && { gitleaks dir --no-banner --redact --config .gitleaks.toml "$f" || exit 1; }; done); } \
  > "$LOG/gitleaks.log" 2>&1 && pass "no secrets in history or working tree (gitleaks)" || fail "gitleaks found a possible secret" "$LOG/gitleaks.log"

echo "Protocol vectors"
(cd "$ROOT/protocol/tools" && npm run --silent verify) > "$LOG/vectors.log" 2>&1 && pass "$(tail -1 "$LOG/vectors.log")" || fail "vectors" "$LOG/vectors.log"

echo "Worker"
(cd "$ROOT/worker" && npx tsc --noEmit) > "$LOG/tsc.log" 2>&1 && pass "typecheck clean" || fail "typecheck" "$LOG/tsc.log"
(cd "$ROOT/worker" && npx vitest run) > "$LOG/worker.log" 2>&1 && pass "$(grep -E 'Tests +[0-9]+ passed' "$LOG/worker.log" | tr -s ' ')" || fail "worker tests" "$LOG/worker.log"

echo "Swift packages"
for pkg in FarhandCore FarhandClient FarhandHost; do
  (cd "$ROOT/apple/Packages/$pkg" && swift build --build-tests && swift test --skip-build) > "$LOG/$pkg.log" 2>&1 || fail "$pkg tests" "$LOG/$pkg.log"
  warns=$( (grep -E '^/.*: warning:' "$LOG/$pkg.log" || true) | sort -u | wc -l | tr -d ' ')
  [ "$warns" = "0" ] || fail "$pkg has $warns warnings" "$LOG/$pkg.log"
  pass "$pkg: $(grep -E 'Executed [0-9]+ tests' "$LOG/$pkg.log" | tail -1 | sed 's/^[[:space:]]*//')"
done

echo "Swift ↔ Worker (wrangler dev, real WebSockets + D1 + Durable Objects)"
PORT=$((20000 + RANDOM % 20000))
(cd "$ROOT/worker" && { [ -f .dev.vars ] || echo "TOKEN_SECRET=$(openssl rand -hex 32)" > .dev.vars; } \
  && npx wrangler d1 migrations apply farhand --local > "$LOG/d1.log" 2>&1 \
  && exec npx wrangler dev --port "$PORT" --ip 127.0.0.1 > "$LOG/wrangler.log" 2>&1) &
WRANGLER=$!
trap 'kill $WRANGLER 2>/dev/null || true; pkill -f "wrangler dev --port $PORT" 2>/dev/null || true' EXIT
for _ in $(seq 1 60); do curl -fsS -X POST "http://127.0.0.1:$PORT/api/v1/auth/challenge" -d '{}' >/dev/null 2>&1 && break; sleep 0.5; done
(cd "$ROOT/apple/Packages/FarhandCore" && FARHAND_WORKER_URL="http://127.0.0.1:$PORT/api/v1" swift test --skip-build --filter LiveWorkerTests) > "$LOG/live.log" 2>&1 \
  && grep -q "Executed 1 test, with 0 failures" "$LOG/live.log" && ! grep -q "skipped" "$LOG/live.log" \
  && pass "pair + SAS + signed session + video + revoke: $(grep -o 'METRIC.*' "$LOG/live.log" | tr '\n' ' ')" \
  || fail "live worker test" "$LOG/live.log"

echo "Release checks"
"$ROOT/scripts/release-mac.sh" --self-test > "$LOG/release-selftest.log" 2>&1 && pass "release-mac self-test" || fail "release-mac self-test" "$LOG/release-selftest.log"

echo "Apps (unsigned, zero warnings)"
"$ROOT/scripts/build-apps.sh" > "$LOG/apps.log" 2>&1 && pass "FarhandMac + FarhandiOS built with 0 warnings" || fail "app builds" "$LOG/apps.log"
echo "All checks passed."
