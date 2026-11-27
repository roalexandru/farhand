#!/usr/bin/env bash
# Signed, notarized Mac release + Sparkle appcast entry.
# Needs (docs/setup.md): DEVELOPMENT_TEAM, a "Developer ID Application" certificate in
# the login keychain, a notarytool keychain profile named "farhand-notary", and the
# Sparkle EdDSA key in the keychain (generate_keys). Nothing secret lives in the repo.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
: "${DEVELOPMENT_TEAM:?set DEVELOPMENT_TEAM to your Apple team id}"
: "${SPARKLE_PUBLIC_KEY:?set SPARKLE_PUBLIC_KEY (from Sparkle generate_keys)}"
VERSION="${VERSION:?set VERSION, e.g. 0.1.0}"
BUILD="${BUILD:-$(date +%Y%m%d%H%M)}"
OUT="$ROOT/apple/.build/release/$VERSION"
mkdir -p "$OUT"
cd "$ROOT/apple"
xcodegen generate --quiet

xcodebuild -project Farhand.xcodeproj -scheme FarhandMac -configuration Release \
  -archivePath "$OUT/Farhand.xcarchive" archive \
  DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Developer ID Application" \
  MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD" SPARKLE_PUBLIC_KEY="$SPARKLE_PUBLIC_KEY" \
  OTHER_CODE_SIGN_FLAGS="--timestamp --options=runtime"

cat > "$OUT/export.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>developer-id</string>
  <key>teamID</key><string>$DEVELOPMENT_TEAM</string>
  <key>signingStyle</key><string>manual</string>
</dict></plist>
PLIST
xcodebuild -exportArchive -archivePath "$OUT/Farhand.xcarchive" -exportOptionsPlist "$OUT/export.plist" -exportPath "$OUT/export"

APP="$OUT/export/Farhand.app"
ZIP="$OUT/Farhand-$VERSION.zip"
ditto -c -k --keepParent "$APP" "$ZIP"
xcrun notarytool submit "$ZIP" --keychain-profile farhand-notary --wait
xcrun stapler staple "$APP"
rm "$ZIP" && ditto -c -k --keepParent "$APP" "$ZIP"
spctl --assess --type execute -v "$APP"

# Sparkle: sign the update and print the appcast item (upload ZIP + appcast.xml to farhand.pmnotes.ai).
SPARKLE_BIN=$(find "$ROOT/apple/.build/DerivedData" ~/Library/Developer/Xcode/DerivedData -path '*Sparkle*/bin/sign_update' -type f 2>/dev/null | head -1)
[ -n "$SPARKLE_BIN" ] && "$SPARKLE_BIN" "$ZIP" || echo "sign_update not found; run it from Sparkle's release tools"
echo "Release ready: $ZIP"
