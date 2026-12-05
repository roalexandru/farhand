#!/bin/zsh
# On-demand end-to-end tests against the real apps, on this Mac only (not part of test-all).
#
# The Farhand Mac host runs in the test VM (FarhandVM, see its README), next to
# FarhandE2EAgent (apple/E2E), which watches the Mac and plays the person at it. Clients:
#   mac  apple/E2E/Tests/FarhandVMTests: FarhandCore in this process (pairing with a wrong
#        and a right code, video, pointer, keyboard, ⌘⌥Esc, clipboard, files, "Allow file
#        transfer" off, terminal, resolution, End, ⌃⌥⌘., revoke)
#   probe  FarhandVMProbeTests, same process: security and exploratory checks (invite reuse,
#        unpaired and revoked devices, Pause, hostile input and file names, 32 MB file,
#        second session, host restart)
#   sleep  FarhandVMDisplaySleepTests: a session started with the display asleep, then also
#        locked, shows the screen with no input (locks the VM; runs last, the VM restart
#        afterwards signs it back in)
#   ios  the iOS app in the Simulator, driven by XCUITest (apple/Apps/iOSUITests)
# Everything talks to a local `wrangler dev`, never production.
#
#   scripts/e2e-vm.sh run [--suite all|mac|probe|ios|loss|sleep] [--no-build] [--keep-up]
#   scripts/e2e-vm.sh up        # VM + Worker + tunnel + install, then wait; Ctrl-C stops the
#                               # Worker and tunnel, the VM keeps running (FarhandVM/vm.sh stop)
#   scripts/e2e-vm.sh status
#
# Env: FARHAND_VM_DIR (/Volumes/BotDisk/FarhandVM), FARHAND_E2E_PORT (8787),
#      FARHAND_E2E_SIMULATOR ("iPhone 18 Pro").
# Logs and results: docs/evidence/e2e/<timestamp>/ (gitignored).
set -uo pipefail

ROOT=${0:A:h:h}
VMDIR=${FARHAND_VM_DIR:-/Volumes/BotDisk/FarhandVM}
PORT=${FARHAND_E2E_PORT:-8787}
APORT=8790
SIM=${FARHAND_E2E_SIMULATOR:-"iPhone 18 Pro"}
VMSH="$VMDIR/vm.sh"
KEY="$VMDIR/keys/id_ed25519"
SSHO=(-i "$KEY" -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$VMDIR/keys/known_hosts" -o LogLevel=ERROR -o ConnectTimeout=5)
OUT="$ROOT/docs/evidence/e2e/$(date +%Y%m%d-%H%M%S)"
APP="$ROOT/apple/.build/DerivedData/Build/Products/Debug/Farhand.app"
AGENT_BIN="$ROOT/apple/E2E/.build/release/FarhandE2EAgent"
REMOTE=/Users/Shared/farhand-e2e

SUITE=all; BUILD=1; KEEP=0; CMD=${1:-help}; shift 2>/dev/null || true
while (( $# )); do
  case "$1" in
    --suite) SUITE=$2; shift ;;
    --no-build) BUILD=0 ;;
    --keep-up) KEEP=1 ;;
    *) echo "unknown option $1"; exit 2 ;;
  esac
  shift
done

say()  { print -P "%B==>%b $*"; }
die()  { print -P "%F{red}✗ $*%f"; exit 1; }
vm()   { "$VMSH" ssh "$@"; }
asuser() { vm "launchctl asuser 501 sudo -u tester $*"; }

STARTED_VM=0; WRANGLER=""; TUNNEL=""; STATE=""
teardown() {
  [[ -n "$TUNNEL" ]] && kill "$TUNNEL" 2>/dev/null
  pkill -f "ssh.*-L $APORT:127.0.0.1:$APORT" 2>/dev/null
  [[ -n "$WRANGLER" ]] && kill "$WRANGLER" 2>/dev/null
  pkill -f "wrangler dev --port $PORT --ip 127.0.0.1" 2>/dev/null
  [[ "$STATE" == "${TMPDIR:-/tmp}"*farhand-e2e-state.* ]] && rm -rf "$STATE"
  if (( STARTED_VM && ! KEEP )); then say "Stopping the VM"; "$VMSH" stop >/dev/null; fi
}

build() {
  say "Building the apps (scripts/build-apps.sh)"
  "$ROOT/scripts/build-apps.sh" > "$OUT/build-apps.log" 2>&1 || die "app build failed: $OUT/build-apps.log"
  say "Building FarhandE2EAgent"
  swift build --package-path "$ROOT/apple/E2E" -c release --product FarhandE2EAgent > "$OUT/agent-build.log" 2>&1 \
    || die "agent build failed: $OUT/agent-build.log"
}

# Ad-hoc signatures, applied at every install (also with --no-build: anything else that
# rebuilt DerivedData, such as test-all, leaves the app unsigned). The VM's TCC grants
# match these identifiers (FarhandVM/tcc); without them Farhand asks for permissions again.
sign() {
  codesign --force --deep -s - --entitlements "$ROOT/apple/Apps/Mac/Farhand.entitlements" "$APP" > "$OUT/sign.log" 2>&1 \
    && codesign -f -s - -i ai.pmnotes.farhand.e2e-agent "$AGENT_BIN" >> "$OUT/sign.log" 2>&1 \
    && [[ "$(codesign -dv "$APP" 2>&1)" == *"Identifier=ai.pmnotes.farhand.mac"* ]] \
    || die "signing failed: $OUT/sign.log"
}

vm_up() {
  if ! "$VMSH" status | grep -q running; then
    say "Starting the VM"
    "$VMSH" start > /dev/null; STARTED_VM=1
  fi
  for _ in {1..90}; do vm true 2>/dev/null && break; sleep 2; done
  vm true || die "no SSH into the VM"
  # Wait for tester's GUI session (auto-login).
  for _ in {1..60}; do vm "pgrep -u tester -x Dock" >/dev/null 2>&1 && break; sleep 2; done
  # A VM stopped while locked (the sleep suite locks it) auto-logs in locked next time
  # (loginwindow autoLoginUserScreenLocked). Clear that and reboot once: no password typed.
  if vm 'ioreg -n Root -d1 | grep -q "\"CGSSessionScreenIsLocked\"=Yes"'; then
    say "VM session is locked: clearing autoLoginUserScreenLocked and rebooting"
    vm 'defaults write /Library/Preferences/com.apple.loginwindow autoLoginUserScreenLocked -bool false; shutdown -r now' || true
    sleep 20
    for _ in {1..90}; do vm true 2>/dev/null && break; sleep 2; done
    for _ in {1..60}; do vm "pgrep -u tester -x Dock" >/dev/null 2>&1 && break; sleep 2; done
    vm 'ioreg -n Root -d1 | grep -q "\"CGSSessionScreenIsLocked\"=Yes"' && die "the VM's session is still locked"
  fi
}

install() {
  [[ -d "$APP" && -x "$AGENT_BIN" ]] || die "nothing built yet (run without --no-build)"
  sign
  local IP=$("$VMDIR/fvm" ip "$VMDIR/vm")
  say "Installing Farhand and the agent in the VM ($IP)"
  vm "pkill -x Farhand; launchctl bootout gui/501/ai.pmnotes.farhand.e2e-agent 2>/dev/null; mkdir -p $REMOTE; chmod 777 $REMOTE; true"
  rsync -a --delete -e "ssh ${SSHO[*]}" "$APP" root@"$IP":/Applications/ || die "copying the app failed"
  rsync -a -e "ssh ${SSHO[*]}" "$AGENT_BIN" root@"$IP":"$REMOTE"/FarhandE2EAgent || die "copying the agent failed"
  cat > "$OUT/agent.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>ai.pmnotes.farhand.e2e-agent</string>
<key>ProgramArguments</key><array><string>$REMOTE/FarhandE2EAgent</string></array>
<key>StandardOutPath</key><string>$REMOTE/agent.log</string>
<key>StandardErrorPath</key><string>$REMOTE/agent.log</string>
<key>ProcessType</key><string>Interactive</string>
</dict></plist>
EOF
  rsync -a -e "ssh ${SSHO[*]}" "$OUT/agent.plist" root@"$IP":"$REMOTE"/agent.plist
  vm "xattr -cr /Applications/Farhand.app $REMOTE/FarhandE2EAgent; chown root:wheel $REMOTE/agent.plist"
  # Settings of the VM's Farhand: the local Worker, no telemetry, file transfer on.
  local D="defaults write ai.pmnotes.farhand.mac"
  asuser "$D apiBase -string http://localhost:$PORT/api/v1"
  asuser "$D telemetry.enabled -bool false"
  asuser "$D host.allowFileTransfer -bool true"
  # No windows restored at login, and no other app holding key focus during the tests.
  asuser "defaults write -g NSQuitAlwaysKeepsWindows -bool false"
  vm "pkill -x TextEdit; true"
  vm "launchctl bootstrap gui/501 $REMOTE/agent.plist; launchctl kickstart -k gui/501/ai.pmnotes.farhand.e2e-agent" \
    || die "agent didn't start"
  asuser "open -g /Applications/Farhand.app"
}

worker_up() {
  say "Starting wrangler dev on 127.0.0.1:$PORT"
  curl -fsS -o /dev/null -X POST "http://127.0.0.1:$PORT/api/v1/auth/challenge" -d '{}' 2>/dev/null \
    && die "port $PORT is already in use (another wrangler dev?). Set FARHAND_E2E_PORT."
  # A fresh local D1/DO state per run: each run registers new test devices, and the Worker's
  # per-IP registration limit (10 an hour, all from 127.0.0.1 here) must not carry over
  # between runs. The limits themselves stay as in production.
  STATE=$(mktemp -d "${TMPDIR:-/tmp}/farhand-e2e-state.XXXXXX")
  (cd "$ROOT/worker" && { [ -f .dev.vars ] || echo "TOKEN_SECRET=$(openssl rand -hex 32)" > .dev.vars; } \
    && npx --no-install wrangler d1 migrations apply farhand --local --persist-to "$STATE" > "$OUT/d1.log" 2>&1 \
    && exec npx --no-install wrangler dev --port "$PORT" --ip 127.0.0.1 --persist-to "$STATE" > "$OUT/wrangler.log" 2>&1) &
  WRANGLER=$!
  for _ in {1..120}; do curl -fsS -o /dev/null -X POST "http://127.0.0.1:$PORT/api/v1/auth/challenge" -d '{}' 2>/dev/null && return; sleep 0.5; done
  die "wrangler dev didn't come up: $OUT/wrangler.log"
}

tunnel_up() {
  local IP=$("$VMDIR/fvm" ip "$VMDIR/vm")
  say "Tunnel: VM localhost:$PORT → Worker, localhost:$APORT → agent"
  lsof -nP -iTCP:$APORT -sTCP:LISTEN >/dev/null 2>&1 && die "port $APORT is in use on this Mac"
  # Reconnects when the link drops (a VM that has just booted can lose it once).
  ( while :; do
      ssh "${SSHO[@]}" -N -o ExitOnForwardFailure=yes -o ServerAliveInterval=10 \
        -R "$PORT:127.0.0.1:$PORT" -L "$APORT:127.0.0.1:$APORT" root@"$IP"
      print "tunnel dropped ($?), reconnecting"; sleep 1
    done ) >> "$OUT/tunnel.log" 2>&1 &
  TUNNEL=$!
  for _ in {1..60}; do
    curl -fsS -X POST "http://127.0.0.1:$APORT/health" -d '{}' > "$OUT/agent-health.json" 2>/dev/null && break
    sleep 1
  done
  grep -q '"axTrusted":true' "$OUT/agent-health.json" 2>/dev/null || die "agent not reachable or not trusted: $(cat "$OUT/agent-health.json" 2>/dev/null)"
  # Farhand signs in to the Worker through the tunnel; give it a moment, then clear prompts.
  for _ in {1..30}; do curl -fsS -X POST "http://127.0.0.1:$APORT/farhand" -d '{}' 2>/dev/null | grep -q '"running":true' && break; sleep 1; done
  curl -fsS -X POST "http://127.0.0.1:$APORT/prompts/allow" -d '{}' > "$OUT/prompts.json" 2>/dev/null
}

collect() {
  vm "cat $REMOTE/agent.log" > "$OUT/agent.log" 2>/dev/null
  "$VMSH" shot "$OUT/vm-final.png" 0.5 > /dev/null 2>&1
  vm "/usr/bin/log show --last 15m --style compact --predicate 'subsystem == \"ai.pmnotes.farhand\"'" > "$OUT/farhand-vm.log" 2>/dev/null
}

# Runs one XCTest class of FarhandVMTests against the VM.
swift_suite() { # name class
  say "$1"
  (cd "$ROOT/apple/E2E" && FARHAND_E2E_AGENT="http://127.0.0.1:$APORT" FARHAND_WORKER_URL="http://127.0.0.1:$PORT/api/v1" \
    swift test --filter "FarhandVMTests.$2/") > "$OUT/$2.log" 2>&1
  local rc=$?
  grep -E "^Test Case .*(passed|failed|skipped)|error:|METRIC|Executed" "$OUT/$2.log" | sed 's/^/   /'
  grep -q " skipped " "$OUT/$2.log" && rc=1
  return $rc
}
suite_mac()   { swift_suite "Mac client suite (FarhandVMTests)" FarhandVMTests; }
suite_probe() { swift_suite "Security and exploratory probes (FarhandVMProbeTests)" FarhandVMProbeTests; }
suite_sleep() { swift_suite "Display asleep and locked (FarhandVMDisplaySleepTests)" FarhandVMDisplaySleepTests; }
suite_loss()  { swift_suite "Video with packet loss (FarhandVMLossTests)" FarhandVMLossTests; }

suite_ios() {
  say "iOS client suite (Simulator: $SIM)"
  local UDID=$(xcrun simctl list devices available | grep -F "$SIM (" | head -1 | grep -oE '[0-9A-F-]{36}')
  [[ -n "$UDID" ]] || die "no simulator named $SIM"
  xcrun simctl boot "$UDID" 2>/dev/null
  xcrun simctl uninstall "$UDID" ai.pmnotes.farhand.ios 2>/dev/null
  # The result bundle is written on the home volume and moved afterwards; with it (and
  # diagnostics collection) on the external volume, xcodebuild sat ~9 min after the test.
  local XCR=$(mktemp -d)/ios.xcresult
  # Same pins as build-apps.sh; the UI test runs from the autocreated FarhandiOS scheme.
  # netrc, not the keychain, for package downloads: with this Mac locked, SwiftPM's keychain
  # lookup before fetching the WebRTC binary waited 10 h for a prompt nobody could see
  # (2026-11-30). The packages are public; no credentials are needed.
  # DerivedData stays on the home volume: a test run loads the app's frameworks from it,
  # and the Simulator blocks on files on an external volume (removable-volume access).
  (cd "$ROOT/apple" && xcodegen generate --quiet \
    && mkdir -p Farhand.xcodeproj/project.xcworkspace/xcshareddata/swiftpm \
    && cp Package.resolved Farhand.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved \
    && TEST_RUNNER_FARHAND_E2E_AGENT="http://127.0.0.1:$APORT" \
       xcodebuild test -project Farhand.xcodeproj -scheme FarhandiOS -destination "id=$UDID" \
       -only-testing:FarhandiOSUITests -derivedDataPath "$HOME/Library/Developer/Xcode/DerivedData/FarhandE2E" -onlyUsePackageVersionsFromResolvedFile -packageAuthorizationProvider netrc \
       -collect-test-diagnostics never -resultBundlePath "$XCR" CODE_SIGNING_ALLOWED=NO) > "$OUT/ios.log" 2>&1
  local rc=$?
  mv "$XCR" "$OUT/" 2>/dev/null
  grep -E "Test Case .*(passed|failed|skipped)|error:|^E2E |\*\* TEST" "$OUT/ios.log" | sed 's/^/   /'
  grep -qE "^Test Case .* skipped" "$OUT/ios.log" && rc=1
  return $rc
}

case "$CMD" in
  status)
    "$VMSH" status
    curl -fsS -X POST "http://127.0.0.1:$APORT/health" -d '{}' 2>/dev/null && echo || echo "agent: not forwarded"
    exit 0 ;;
  run|up) ;;
  *) sed -n 2,19p "$0"; exit 0 ;;
esac

mkdir -p "$OUT"
trap teardown EXIT
trap 'exit 130' INT TERM
(( BUILD )) && build
vm_up
worker_up
install
tunnel_up

if [[ "$CMD" == up ]]; then
  say "Up. Agent: http://127.0.0.1:$APORT  Worker: http://127.0.0.1:$PORT/api/v1  (Ctrl-C stops them; the VM keeps running)"
  KEEP=1; wait "$TUNNEL"; exit 0
fi

FAILED=()
if [[ "$SUITE" == all || "$SUITE" == mac ]]; then suite_mac || FAILED+=(mac); fi
if [[ "$SUITE" == all || "$SUITE" == probe ]]; then suite_probe || FAILED+=(probe); fi
if [[ "$SUITE" == all || "$SUITE" == ios ]]; then suite_ios || FAILED+=(ios); fi
if [[ "$SUITE" == all || "$SUITE" == loss ]]; then suite_loss || FAILED+=(loss); fi
# Last: it leaves the VM's session locked.
if [[ "$SUITE" == all || "$SUITE" == sleep ]]; then suite_sleep || FAILED+=(sleep); fi
collect
if (( ${#FAILED} )); then
  print -P "%F{red}✗ E2E failed: ${FAILED[*]}%f  (logs: $OUT)"; exit 1
fi
print -P "%F{green}✓ E2E passed ($SUITE)%f  (logs: $OUT)"
