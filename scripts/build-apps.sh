#!/usr/bin/env bash
# Builds the Mac and iOS apps from the CLI without signing and fails on any
# compiler/build warning. Signed builds: see scripts/release-mac.sh and docs/setup.md.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DD="${DERIVED_DATA:-$ROOT/apple/.build/DerivedData}"
cd "$ROOT/apple"
command -v xcodegen >/dev/null || { echo "xcodegen missing: brew install xcodegen"; exit 1; }
xcodegen generate --quiet
# The generated project is gitignored, so install the committed app-level SwiftPM pins
# (apple/Package.resolved) and build only from them (F-14).
RESOLVED="Farhand.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
mkdir -p "$(dirname "$RESOLVED")"
cp Package.resolved "$RESOLVED"

build() { # scheme destination
  local log="$DD/$1.log"
  mkdir -p "$DD"
  if ! xcodebuild -project Farhand.xcodeproj -scheme "$1" -configuration "${CONFIGURATION:-Debug}" \
       -destination "$2" -derivedDataPath "$DD" -onlyUsePackageVersionsFromResolvedFile -packageAuthorizationProvider netrc CODE_SIGNING_ALLOWED=NO build > "$log" 2>&1; then
    grep -E "error:" "$log" | sort -u | head -30; echo "build failed: $log"; exit 1
  fi
  # The AppIntents metadata tool prints a "warning:" log line for apps without App Intents; it is not a build diagnostic.
  local warns
  warns=$(grep -E "warning:" "$log" | grep -v appintentsmetadataprocessor | sort -u || true)
  if [ -n "$warns" ]; then echo "$warns"; echo "$1 has warnings: $log"; exit 1; fi
  echo "$1: OK (0 warnings)"
}

build FarhandMac "platform=macOS"
build FarhandiOS "generic/platform=iOS Simulator"
cmp -s Package.resolved "$RESOLVED" || { echo "the build changed $RESOLVED; update apple/Package.resolved deliberately"; exit 1; }
