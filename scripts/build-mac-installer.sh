#!/bin/bash
# Builds, signs, notarizes and packages the TapLogin macOS companion.
#
# Needs: Xcode 15+, XcodeGen, a paid Apple Developer account with
#   - a "Developer ID Application" certificate (signs the app)
#   - a "Developer ID Installer" certificate (signs the .pkg)
#   - a notarytool keychain profile:  xcrun notarytool store-credentials TapLoginNotary
#
# Usage:  TEAM_ID=ABCDE12345 ./scripts/build-mac-installer.sh
set -euo pipefail

: "${TEAM_ID:?Set TEAM_ID to your Apple Developer Team ID}"
NOTARY_PROFILE="${NOTARY_PROFILE:-TapLoginNotary}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="$ROOT/build"
VERSION="$(grep 'MARKETING_VERSION' "$ROOT/project.yml" | head -1 | sed 's/.*"\(.*\)".*/\1/')"

rm -rf "$BUILD"
mkdir -p "$BUILD"
cd "$ROOT"

echo "==> Generating Xcode project"
xcodegen generate

echo "==> Archiving (universal: x86_64 + arm64)"
xcodebuild -project TapLogin.xcodeproj -scheme TapLoginMac -configuration Release \
  -archivePath "$BUILD/TapLoginMac.xcarchive" \
  DEVELOPMENT_TEAM="$TEAM_ID" ARCHS="x86_64 arm64" ONLY_ACTIVE_ARCH=NO \
  archive

cat > "$BUILD/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>developer-id</string>
  <key>teamID</key><string>$TEAM_ID</string>
  <key>signingStyle</key><string>automatic</string>
</dict></plist>
PLIST

echo "==> Exporting Developer ID-signed app"
xcodebuild -exportArchive -archivePath "$BUILD/TapLoginMac.xcarchive" \
  -exportOptionsPlist "$BUILD/ExportOptions.plist" -exportPath "$BUILD/export"

APP="$BUILD/export/TapLogin.app"
codesign --verify --deep --strict --verbose=2 "$APP"
lipo -archs "$APP/Contents/MacOS/TapLogin"

echo "==> Building installer package"
pkgbuild --component "$APP" --install-location /Applications \
  --identifier com.taplogin.mac.pkg --version "$VERSION" \
  "$BUILD/TapLogin-unsigned.pkg"
INSTALLER_ID="$(security find-identity -v | grep 'Developer ID Installer' | head -1 | sed 's/.*"\(.*\)"/\1/')"
productsign --sign "$INSTALLER_ID" "$BUILD/TapLogin-unsigned.pkg" "$BUILD/TapLogin-$VERSION.pkg"

echo "==> Notarizing (takes a few minutes)"
xcrun notarytool submit "$BUILD/TapLogin-$VERSION.pkg" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$BUILD/TapLogin-$VERSION.pkg"
spctl --assess --type install -vv "$BUILD/TapLogin-$VERSION.pkg"

echo "Done: $BUILD/TapLogin-$VERSION.pkg"
