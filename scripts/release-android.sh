#!/usr/bin/env bash
# Builds, checks and (with PUBLISH=1) publishes the Android app on farhand.pmnotes.ai (docs/android.md):
#   VERSION=0.1.20 scripts/release-android.sh            # build + check only
#   VERSION=0.1.20 PUBLISH=1 scripts/release-android.sh  # also upload to R2 (APK first, then android.json)
# Every run also builds the Google Play bundle (build type `play`: no self-updater), Farhand-<version>-<build>-play.aab
# in the same output folder, signed with the same key; it is uploaded to Play Console separately (docs/android.md).
# Run from a clean, pushed main with the same VERSION as the Apple releases. The build number is the commit count.
# 🔑 Needs the signing key (docs/setup.md, Android): /Volumes/BotDisk/Android/keys/release.properties (storeFile,
#    keyAlias) and its password in the login keychain (service farhand-android-signing), and for PUBLISH=1 the
#    Cloudflare login wrangler uses.
# The app installed from the website updates itself from downloads/android.json (data/Updater.kt). Every build must
# be signed with the same key forever, so the certificate is pinned in android/signing-cert.sha256.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
die() { echo "error: $*" >&2; exit 1; }
step() { echo; echo "== $*"; }

: "${VERSION:?set VERSION, e.g. VERSION=0.1.20}"
[[ "$VERSION" =~ ^[0-9]{1,4}\.[0-9]{1,4}\.[0-9]{1,4}$ ]] || die "VERSION must be x.y.z"
[ -f /Volumes/BotDisk/Android/env.sh ] && source /Volumes/BotDisk/Android/env.sh
export FARHAND_SIGNING_PROPERTIES="${FARHAND_SIGNING_PROPERTIES:-/Volumes/BotDisk/Android/keys/release.properties}"
[ -f "$FARHAND_SIGNING_PROPERTIES" ] || die "no signing properties at $FARHAND_SIGNING_PROPERTIES (docs/setup.md, Android 🔑)"
if [ -z "${FARHAND_SIGNING_PASSWORD:-}" ]; then
  FARHAND_SIGNING_PASSWORD=$(security find-generic-password -s farhand-android-signing -w 2>/dev/null) \
    || die "signing password not in the login keychain (service farhand-android-signing)"
  export FARHAND_SIGNING_PASSWORD
fi

step "Preflight"
if [ "${ALLOW_DIRTY:-}" != 1 ]; then
  [ -z "$(git -C "$ROOT" status --porcelain)" ] || die "working tree not clean"
  [ "$(git -C "$ROOT" symbolic-ref --short HEAD)" = main ] || die "release from main"
  git -C "$ROOT" fetch -q origin main
  [ "$(git -C "$ROOT" rev-parse HEAD)" = "$(git -C "$ROOT" rev-parse origin/main)" ] || die "HEAD is not origin/main"
fi
BUILD=$(git -C "$ROOT" rev-list --count HEAD)
# Play never accepts a versionCode at or below one it has seen, and it can't be undone. android/play-version-code
# records the highest code ever uploaded to Play; raise it by hand (and commit) after each Play upload.
PLAY_HIGHEST=$(tr -d ' \n' <"$ROOT/android/play-version-code" 2>/dev/null || true)
[[ "$PLAY_HIGHEST" =~ ^[0-9]+$ ]] || die "android/play-version-code is missing or not a number"
[ "$BUILD" -gt "$PLAY_HIGHEST" ] || die "build $BUILD is not greater than the highest Play versionCode ($PLAY_HIGHEST, android/play-version-code): Play would refuse the bundle"
OUT="$ROOT/android/build/release/$VERSION-$BUILD"
mkdir -p "$OUT"
LIVE="$OUT/android.live.json"
code=$(curl -sS -o "$LIVE" -w '%{http_code}' --max-time 30 "https://farhand.pmnotes.ai/downloads/android.json") || die "can't reach the server"
case "$code" in
  200) ;;
  404) echo '{"releases":[]}' >"$LIVE" ;;
  *) die "android.json answered $code" ;;
esac
python3 - "$LIVE" "$BUILD" "$VERSION" <<'PY' || die "build $BUILD / version $VERSION is not newer than what's live"
import json, sys
live = json.load(open(sys.argv[1]))
build, version = int(sys.argv[2]), sys.argv[3]
for r in live.get("releases", []):
    if int(r.get("build", 0)) >= build or r.get("version") == version:
        sys.exit(1)
PY

step "Build"
[ -f "$ROOT/android/local.properties" ] || echo "sdk.dir=$ANDROID_HOME" > "$ROOT/android/local.properties"
(cd "$ROOT/android" && ./gradlew --no-daemon -Pfarhand.versionName="$VERSION" -Pfarhand.versionCode="$BUILD" :core:test :app:assembleRelease :app:bundlePlay)
SRC="$ROOT/android/app/build/outputs/apk/release/app-release.apk"
[ -f "$SRC" ] || die "no APK at $SRC"
APK="$OUT/Farhand-$VERSION-$BUILD.apk"
cp "$SRC" "$APK"

step "Check signature"
APKSIGNER=$(ls -d "$ANDROID_HOME"/build-tools/*/apksigner | sort -V | tail -1)
"$APKSIGNER" verify --min-sdk-version 26 "$APK" || die "signature does not verify"
CERT=$("$APKSIGNER" verify --print-certs "$APK" | sed -n 's/^Signer #1 certificate SHA-256 digest: //p' | head -1)
[[ "$CERT" =~ ^[0-9a-f]{64}$ ]] || die "could not read the signing certificate"
PIN="$ROOT/android/signing-cert.sha256"
if [ -f "$PIN" ]; then
  [ "$CERT" = "$(tr -d ' \n' <"$PIN")" ] || die "signed with $CERT, but android/signing-cert.sha256 pins another certificate"
else
  echo "$CERT" >"$PIN"
  echo "First release: pinned the certificate in android/signing-cert.sha256. Commit it."
fi
AAPT=$(ls -d "$ANDROID_HOME"/build-tools/*/aapt2 | sort -V | tail -1)
BADGING=$("$AAPT" dump badging "$APK")
grep -q "package: name='ai.pmnotes.farhand.android' versionCode='$BUILD' versionName='$VERSION'" <<<"$BADGING" \
  || die "APK has the wrong package, versionCode or versionName"
grep -q "application-debuggable" <<<"$BADGING" && die "APK is debuggable"
echo "signed by $CERT"

step "Check the Play bundle"
AAB_SRC="$ROOT/android/app/build/outputs/bundle/play/app-play.aab"
[ -f "$AAB_SRC" ] || die "no Play bundle at $AAB_SRC"
AAB="$OUT/Farhand-$VERSION-$BUILD-play.aab"
cp "$AAB_SRC" "$AAB"
jarsigner -verify "$AAB" >/dev/null || die "Play bundle signature does not verify"
AAB_CERT=$(keytool -printcert -jarfile "$AAB" | sed -n 's/^[[:space:]]*SHA256: //p' | head -1 | tr -d ':' | tr 'A-F' 'a-f')
[ "$AAB_CERT" = "$CERT" ] || die "Play bundle is signed by $AAB_CERT, not $CERT"
MANIFEST=$(unzip -p "$AAB" base/manifest/AndroidManifest.xml | LC_ALL=C tr -c '[:print:]' '\n')
grep -q "REQUEST_INSTALL_PACKAGES" <<<"$MANIFEST" && die "Play bundle still asks for REQUEST_INSTALL_PACKAGES"
grep -q "InstallResultReceiver" <<<"$MANIFEST" && die "Play bundle still has the self-updater's receiver"
echo "Play bundle: $AAB"

step "Release list"
BYTES=$(stat -f %z "$APK" 2>/dev/null || stat -c %s "$APK")
SHA=$(shasum -a 256 "$APK" | cut -d' ' -f1)
python3 - "$LIVE" "$OUT/android.json" "$VERSION" "$BUILD" "$(basename "$APK")" "$SHA" "$BYTES" <<'PY' || die "could not write android.json"
import json, sys, datetime
live = json.load(open(sys.argv[1]))
version, build, apk, sha, size = sys.argv[3], int(sys.argv[4]), sys.argv[5], sys.argv[6], int(sys.argv[7])
entry = {"version": version, "build": build, "apk": apk, "sha256": sha, "bytes": size, "min_sdk": 26,
         "date": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%d")}
releases = [entry] + [r for r in live.get("releases", []) if r.get("build") != build][:19]
json.dump({"latest": entry, "releases": releases}, open(sys.argv[2], "w"), indent=2)
PY
cat "$OUT/android.json"

# The APK first, then the list, so the list never names a file that isn't there yet.
UPLOADS=(
  "downloads/$(basename "$APK")|$APK|application/vnd.android.package-archive"
  "downloads/android.json|$OUT/android.json|application/json"
)
if [ "${PUBLISH:-}" = 1 ]; then
  step "Publish"
  (cd "$ROOT/worker" && npm ci --silent) || die "npm ci failed in worker/"
  for u in "${UPLOADS[@]}"; do
    IFS='|' read -r key file type <<<"$u"
    (cd "$ROOT/worker" && npx --no-install wrangler r2 object put "farhand-updates/$key" --file "$file" --content-type "$type" --remote) \
      || die "upload of $key failed"
  done
  for u in "${UPLOADS[@]}"; do
    IFS='|' read -r key file type <<<"$u"
    live=$(curl -sS --max-time 120 "https://farhand.pmnotes.ai/$key" | shasum -a 256 | cut -d' ' -f1)
    [ "$live" = "$(shasum -a 256 "$file" | cut -d' ' -f1)" ] || die "https://farhand.pmnotes.ai/$key does not match the local file"
    echo "live: https://farhand.pmnotes.ai/$key"
  done
  loc=$(curl -sS -o /dev/null -w '%{redirect_url}' "https://farhand.pmnotes.ai/downloads/latest.apk")
  [ "$loc" = "https://farhand.pmnotes.ai/downloads/$(basename "$APK")" ] || die "latest.apk redirects to '$loc' (Worker not deployed?)"
  echo "Published Android $VERSION ($BUILD)."
else
  echo
  echo "Publish with PUBLISH=1."
fi
echo "Release ready: $APK"
echo "Play bundle:   $AAB (upload in Play Console, or with the Play Developer API)"
