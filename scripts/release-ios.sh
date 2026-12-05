#!/bin/zsh
# Archives the iOS app and uploads it to App Store Connect (TestFlight "Internal" gets it
# automatically after Apple's processing, ~5–15 min). Same version and build number as the
# Mac release from the same commit; run it from a clean, pushed main.
#
#   VERSION=0.1.9 scripts/release-ios.sh            # archive + upload
#   VERSION=0.1.9 scripts/release-ios.sh --no-archive  # upload the existing archive again
#
# Signs and uploads with an App Store Connect API key, so it needs no Xcode sign-in and works
# while the Xcode account's session has expired (docs/setup.md §2c, 🔑):
#   ~/.config/farhand/appstore-upload.env      ASC_KEY_ID=…  ASC_ISSUER_ID=…   (mode 0600)
#   ~/.appstoreconnect/private_keys/AuthKey_<ASC_KEY_ID>.p8                    (mode 0600)
# Cloud signing with the team's distribution certificate needs an Admin-role key.
set -euo pipefail

ROOT=${0:A:h:h}
: ${VERSION:?set VERSION, e.g. VERSION=0.1.9}
TEAM=${DEVELOPMENT_TEAM:-WM5L4JJN9A}
ENV_FILE=${FARHAND_ASC_ENV:-$HOME/.config/farhand/appstore-upload.env}
[[ -r $ENV_FILE ]] || { echo "missing $ENV_FILE (App Store Connect API key IDs)"; exit 1; }
source "$ENV_FILE"
: ${ASC_KEY_ID:?ASC_KEY_ID missing in $ENV_FILE} ${ASC_ISSUER_ID:?ASC_ISSUER_ID missing in $ENV_FILE}
KEY=$HOME/.appstoreconnect/private_keys/AuthKey_$ASC_KEY_ID.p8
[[ -r $KEY ]] || { echo "missing $KEY"; exit 1; }
AUTH=(-allowProvisioningUpdates -authenticationKeyPath "$KEY" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")

cd "$ROOT/apple"
ARCHIVE=.build/Farhand-iOS.xcarchive
if [[ ${1:-} != --no-archive ]]; then
  [[ -z $(git status --porcelain) ]] || { echo "the tree isn't clean"; exit 1; }
  # Only main, exactly as pushed: a clean checkout of a pull request must never be uploaded.
  git fetch --quiet origin main || { echo "could not fetch origin/main"; exit 1; }
  [[ $(git symbolic-ref --quiet --short HEAD) == main && $(git rev-parse HEAD) == $(git rev-parse refs/remotes/origin/main) ]] \
    || { echo "release from a clean, pushed main (HEAD must be origin/main)"; exit 1; }
  BUILD=$(git rev-list --count HEAD)
  echo "==> Archive $VERSION ($BUILD)"
  SPM=$PWD/.build/ios-release-packages   # this release's own package checkouts, not shared DerivedData
  xcodegen generate --quiet
  mkdir -p Farhand.xcodeproj/project.xcworkspace/xcshareddata/swiftpm
  cp Package.resolved Farhand.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
  rm -rf "$ARCHIVE"
  xcodebuild -project Farhand.xcodeproj -scheme FarhandiOS -configuration Release -archivePath "$ARCHIVE" \
    -destination 'generic/platform=iOS' -onlyUsePackageVersionsFromResolvedFile archive \
    -clonedSourcePackagesDirPath "$SPM" \
    DEVELOPMENT_TEAM=$TEAM MARKETING_VERSION=$VERSION CURRENT_PROJECT_VERSION=$BUILD "${AUTH[@]}" -quiet
  # Same pin and binary-checksum check as the Mac release, on the packages this archive used.
  "$ROOT/scripts/release-mac.sh" --check-packages "$SPM" || { echo "package pins or checksums differ"; exit 1; }
fi

echo "==> Upload to App Store Connect"
OPTS=$(mktemp -t farhand-export).plist
trap 'rm -f "$OPTS"' EXIT
cat > "$OPTS" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>upload</string>
  <key>teamID</key><string>$TEAM</string>
  <key>signingStyle</key><string>automatic</string>
</dict></plist>
EOF
rm -rf .build/ios-export
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath .build/ios-export -exportOptionsPlist "$OPTS" "${AUTH[@]}"
echo "Uploaded $VERSION. TestFlight Internal gets it after processing (~5–15 min)."
