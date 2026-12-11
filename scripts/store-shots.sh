#!/bin/zsh
# App Store screenshots for every required device size, and the App Review video.
#
#   scripts/store-shots.sh [--no-video] [--no-build]
#
# Real captures of the Debug iOS app in fresh Simulators, driven by the UI test
# FarhandStoreShots against a staged headless host (ManualHostTests with
# FARHAND_DEMO_FRAME = scripts/site/demo-desktop.png, a fictional desktop) on a local
# `wrangler dev`. Nothing from this Mac's screen and nothing in production is touched.
# No test VM needed.
#
# Output (gitignored): docs/evidence/app-store/<timestamp>/
#   iphone-6.9/  iphone-6.3/  ipad-13/   NN-name.jpg, checked against Apple's accepted sizes
#   review-video.mov                     the pairing-and-session flow, slowed down
#   logs/
#
# Env: FARHAND_SHOTS_PORT (8797), FARHAND_SHOTS_IPHONE_LARGE ("iPhone 18 Pro Max"),
#      FARHAND_SHOTS_IPHONE ("iPhone 18 Pro"), FARHAND_SHOTS_IPAD ("iPad Pro 13-inch (M5)").
#      Names are Simulator device types: `xcrun simctl list devicetypes`.
set -uo pipefail

ROOT=${0:A:h:h}
PORT=${FARHAND_SHOTS_PORT:-8797}
OUT="$ROOT/docs/evidence/app-store/$(date +%Y%m%d-%H%M%S)"
LOGS="$OUT/logs"
DD="$ROOT/apple/.build/StoreShotsDD"   # on this volume, not the system disk
FRAME="$ROOT/scripts/site/demo-desktop.png"
VIDEO=1; BUILD=1
for a in "$@"; do
  case "$a" in
    --no-video) VIDEO=0 ;;
    --no-build) BUILD=0 ;;
    *) sed -n 2,20p "$0"; exit 2 ;;
  esac
done

# Size label | device type | accepted pixel sizes (portrait and landscape), from
# https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications
DEVICES=(
  "iphone-6.9|${FARHAND_SHOTS_IPHONE_LARGE:-iPhone 18 Pro Max}|1320x2868 2868x1320 1290x2796 2796x1290 1260x2736 2736x1260"
  "iphone-6.3|${FARHAND_SHOTS_IPHONE:-iPhone 18 Pro}|1206x2622 2622x1206 1179x2556 2556x1179"
  "ipad-13|${FARHAND_SHOTS_IPAD:-iPad Pro 13-inch (M5)}|2064x2752 2752x2064 2048x2732 2732x2048"
)

say() { print -P "%B==>%b $*"; }
die() { print -P "%F{red}✗ $*%f"; exit 1; }

WRANGLER=""; HOSTPID=""; STATE=""; SIMS=()
teardown() {
  [[ -n "$HOSTPID" ]] && { touch "$OUT/host/stop" 2>/dev/null; sleep 1; kill "$HOSTPID" 2>/dev/null; }
  [[ -n "$WRANGLER" ]] && kill "$WRANGLER" 2>/dev/null
  pkill -f "wrangler dev --port $PORT --ip 127.0.0.1" 2>/dev/null
  for u in $SIMS; do xcrun simctl shutdown "$u" >/dev/null 2>&1; xcrun simctl delete "$u" >/dev/null 2>&1; done
  [[ "$STATE" == "${TMPDIR:-/tmp}"*farhand-shots-state.* ]] && rm -rf "$STATE"
}
trap teardown EXIT
trap 'exit 130' INT TERM

mkdir -p "$LOGS"
[[ -f "$FRAME" ]] || die "missing $FRAME (scripts/site/render-demo-desktop.sh)"
for d in $DEVICES; do
  IFS='|' read -r _ type _ <<< "$d"
  xcrun simctl list devicetypes | grep -qF "$type (" || die "no Simulator device type \"$type\" (set the FARHAND_SHOTS_* variables)"
done

worker_up() {
  say "Local Worker on 127.0.0.1:$PORT"
  curl -fsS -o /dev/null -X POST "http://127.0.0.1:$PORT/api/v1/auth/challenge" -d '{}' 2>/dev/null \
    && die "port $PORT is already in use. Set FARHAND_SHOTS_PORT."
  STATE=$(mktemp -d "${TMPDIR:-/tmp}/farhand-shots-state.XXXXXX")
  (cd "$ROOT/worker" && { [ -f .dev.vars ] || echo "TOKEN_SECRET=$(openssl rand -hex 32)" > .dev.vars; } \
    && npx --no-install wrangler d1 migrations apply farhand --local --persist-to "$STATE" > "$LOGS/d1.log" 2>&1 \
    && exec npx --no-install wrangler dev --port "$PORT" --ip 127.0.0.1 --persist-to "$STATE" > "$LOGS/wrangler.log" 2>&1) &
  WRANGLER=$!
  for _ in {1..120}; do curl -fsS -o /dev/null -X POST "http://127.0.0.1:$PORT/api/v1/auth/challenge" -d '{}' 2>/dev/null && return; sleep 0.5; done
  die "wrangler dev didn't come up: $LOGS/wrangler.log"
}

# One headless host per device: its pairing window takes one device. Run straight from the
# built test bundle: a `swift test` here would load the package while xcodebuild resolves
# the same local package, and xcodebuild then fails with "not valid JSON".
host_up() {   # log name
  rm -rf "$OUT/host"; mkdir -p "$OUT/host"
  FARHAND_MANUAL_HOST="$OUT/host" FARHAND_WORKER_URL="http://127.0.0.1:$PORT/api/v1" FARHAND_DEMO_FRAME="$FRAME" \
    FARHAND_HOST_NAME="Studio Mac" FARHAND_MANUAL_SECONDS=900 \
    xcrun xctest -XCTest FarhandHostTests.ManualHostTests "$HOSTTESTS" > "$LOGS/host-$1.log" 2>&1 &
  HOSTPID=$!
  for _ in {1..600}; do [[ -s "$OUT/host/invite.txt" ]] && return; sleep 0.5; done
  die "the headless host wrote no invite: $LOGS/host-$1.log"
}
host_down() {
  touch "$OUT/host/stop"
  for _ in {1..20}; do kill -0 "$HOSTPID" 2>/dev/null || break; sleep 0.5; done
  kill "$HOSTPID" 2>/dev/null; HOSTPID=""
}

new_sim() {   # device type → $UDID, booted, dark, 9:41 status bar
  local u
  u=$(xcrun simctl create "Farhand Store Shots" "$1") || die "can't create a \"$1\" Simulator"
  SIMS+=("$u"); UDID=$u
  xcrun simctl boot "$u" >/dev/null 2>&1
  xcrun simctl bootstatus "$u" -b >/dev/null 2>&1
  xcrun simctl ui "$u" appearance dark
  # A fresh Simulator shows the keyboard's "slide to type" card the first time a keyboard
  # opens; it covers the session toolbar.
  xcrun simctl spawn "$u" defaults write com.apple.keyboard.preferences DidShowContinuousPathIntroduction -bool YES
  xcrun simctl status_bar "$u" override --time 9:41 --dataNetwork wifi --wifiMode active --wifiBars 3 \
    --cellularMode active --cellularBars 4 --batteryState discharging --batteryLevel 100
}

run_ui() {   # UDID, xcresult path, only-testing, slow(0/1)
  (cd "$ROOT/apple" && TEST_RUNNER_FARHAND_STORE_SHOTS="$OUT/host" TEST_RUNNER_FARHAND_STORE_SHOTS_SLOW="$4" \
    xcodebuild test-without-building -project Farhand.xcodeproj -scheme FarhandiOS -destination "id=$1" \
      -only-testing:"$3" -derivedDataPath "$DD" -collect-test-diagnostics never -resultBundlePath "$2")
}

# Attachments → NN-name.jpg (JPEG: App Store Connect refuses PNGs with an alpha channel).
export_shots() {   # xcresult, out dir, accepted sizes
  local tmp=$(mktemp -d)
  xcrun xcresulttool export attachments --path "$1" --output-path "$tmp" >/dev/null || die "can't export attachments from $1"
  mkdir -p "$2"
  python3 - "$tmp" "$2" <<'PY' || die "attachment manifest not understood ($tmp)"
import json, os, subprocess, sys
src, dst = sys.argv[1], sys.argv[2]
for test in json.load(open(os.path.join(src, "manifest.json"))):
    for a in test.get("attachments", []):
        name = a.get("suggestedHumanReadableName", "")
        base = name.split("_")[0] if name[:2].isdigit() else name.rsplit(".", 1)[0]
        if not base[:2].isdigit():
            continue
        subprocess.run(["sips", "-s", "format", "jpeg", "-s", "formatOptions", "95",
                        os.path.join(src, a["exportedFileName"]), "--out", os.path.join(dst, base + ".jpg")],
                       check=True, stdout=subprocess.DEVNULL)
PY
  rm -rf "$tmp"
  local n=0
  for f in "$2"/*.jpg(N); do
    local wh=$(sips -g pixelWidth -g pixelHeight "$f" | awk '/pixelWidth/{w=$2}/pixelHeight/{h=$2}END{print w"x"h}')
    [[ " $3 " == *" $wh "* ]] || die "${f:t} is $wh, not a size App Store Connect accepts here ($3)"
    n=$((n+1)); echo "   ${f:t}  $wh"
  done
  (( n >= 6 )) || die "only $n screenshots in $2"
}

if (( BUILD )); then
  say "Building the iOS app and UI tests for the Simulator"
  (cd "$ROOT/apple" && xcodegen generate --quiet \
    && mkdir -p Farhand.xcodeproj/project.xcworkspace/xcshareddata/swiftpm \
    && cp Package.resolved Farhand.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved \
    && xcodebuild build-for-testing -project Farhand.xcodeproj -scheme FarhandiOS -destination 'generic/platform=iOS Simulator' \
       -derivedDataPath "$DD" -onlyUsePackageVersionsFromResolvedFile -packageAuthorizationProvider netrc CODE_SIGNING_ALLOWED=NO) \
    > "$LOGS/build.log" 2>&1 || die "build failed: $LOGS/build.log"
fi
say "Building the headless host"
swift build --package-path "$ROOT/apple/Packages/FarhandHost" --build-tests > "$LOGS/host-build.log" 2>&1 \
  || die "host build failed: $LOGS/host-build.log"
HOSTTESTS="$(swift build --package-path "$ROOT/apple/Packages/FarhandHost" --show-bin-path)/FarhandHostTests.xctest"
[[ -d "$HOSTTESTS" ]] || die "no host test bundle at $HOSTTESTS"
worker_up

# One Simulator at a time (each takes a few GB on the system disk): the video is recorded
# on the first one right after its screenshots, and each is deleted when done.
review_video() {
  say "Review video (on this Simulator, slowed down)"
  xcrun simctl uninstall "$UDID" ai.pmnotes.farhand.ios >/dev/null 2>&1   # a fresh, unpaired app
  host_up video
  run_ui "$UDID" "$OUT/logs/video.xcresult" FarhandiOSUITests/FarhandStoreShots/testLiveFlow 1 > "$LOGS/video-test.log" 2>&1 &
  local test=$! rec=""
  # Record from the app's launch (the test writes host/launched), not the home screen.
  for _ in {1..600}; do [[ -e "$OUT/host/launched" ]] && break; kill -0 $test 2>/dev/null || break; sleep 0.2; done
  if [[ -e "$OUT/host/launched" ]]; then
    xcrun simctl io "$UDID" recordVideo --codec=h264 --force "$OUT/review-video.mov" > "$LOGS/video.log" 2>&1 &
    rec=$!
  fi
  # …and stop at the end of the flow (host/finished), before the app is torn down.
  while kill -0 $test 2>/dev/null && [[ ! -e "$OUT/host/finished" ]]; do sleep 0.2; done
  [[ -n "$rec" ]] && { kill -INT "$rec"; wait "$rec" 2>/dev/null; }
  wait $test
  local rc=$?
  host_down
  (( rc == 0 )) || die "video run failed: $LOGS/video-test.log"
  echo "   review-video.mov"
}

UDID=""
for d in $DEVICES; do
  IFS='|' read -r label type sizes <<< "$d"
  say "$label ($type)"
  new_sim "$type"
  host_up "$label"
  run_ui "$UDID" "$OUT/logs/$label.xcresult" FarhandiOSUITests/FarhandStoreShots 0 > "$LOGS/$label.log" 2>&1 \
    || die "UI test failed on $label: $LOGS/$label.log"
  host_down
  export_shots "$OUT/logs/$label.xcresult" "$OUT/$label" "$sizes"
  if (( VIDEO )); then review_video; VIDEO=0; fi
  xcrun simctl shutdown "$UDID" >/dev/null 2>&1; xcrun simctl delete "$UDID" >/dev/null 2>&1
  SIMS=(${SIMS:#$UDID})
done

say "Done: $OUT"
echo "Check every image before uploading: no Debug-only UI, nothing personal."
