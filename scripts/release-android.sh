#!/usr/bin/env bash
# Builds the signed Android App Bundle for Google Play (docs/android.md).
# Run from a clean, pushed main with a new version, like the Apple releases:
#   VERSION=0.1.20 scripts/release-android.sh
# 🔑 Needs the upload key: FARHAND_UPLOAD_PROPERTIES (default /Volumes/BotDisk/Android/keys/upload.properties).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
: "${VERSION:?set VERSION, e.g. VERSION=0.1.20}"
[ -f /Volumes/BotDisk/Android/env.sh ] && source /Volumes/BotDisk/Android/env.sh
export FARHAND_UPLOAD_PROPERTIES="${FARHAND_UPLOAD_PROPERTIES:-/Volumes/BotDisk/Android/keys/upload.properties}"
[ -f "$FARHAND_UPLOAD_PROPERTIES" ] || { echo "no upload key properties at $FARHAND_UPLOAD_PROPERTIES"; exit 1; }
if [ "${ALLOW_DIRTY:-}" != 1 ]; then
  [ -z "$(git -C "$ROOT" status --porcelain)" ] || { echo "working tree not clean"; exit 1; }
  [ "$(git -C "$ROOT" symbolic-ref --short HEAD)" = main ] || { echo "release from main"; exit 1; }
fi
BUILD=$(git -C "$ROOT" rev-list --count HEAD)   # the build number is the commit count, as on the Apple side
[ -f "$ROOT/android/local.properties" ] || echo "sdk.dir=$ANDROID_HOME" > "$ROOT/android/local.properties"
(cd "$ROOT/android" && ./gradlew --no-daemon -Pfarhand.versionName="$VERSION" -Pfarhand.versionCode="$BUILD" :core:test :app:bundleRelease)
AAB="$ROOT/android/app/build/outputs/bundle/release/app-release.aab"
jarsigner -verify "$AAB" >/dev/null && echo "signed: $AAB ($VERSION, build $BUILD)"
