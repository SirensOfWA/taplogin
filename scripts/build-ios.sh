#!/usr/bin/env bash
# Builds the TapLogin iPhone app on a Mac and puts it on your iPhone in one step.
#
# Apple only lets an iPhone run an app signed with an Apple Developer
# account, so this has to run on a Mac with Xcode, signed in to your account
# (Xcode > Settings > Accounts). Core NFC and universal links need the paid
# Apple Developer Program; a free account can't sign this app.
#
# Usage (from the project folder):
#   ./scripts/build-ios.sh --team ABCDE12345 --host links.example.com
#       Builds and installs on the iPhone connected by cable (or on the same
#       Wi-Fi, if you've used it with Xcode before).
#   ./scripts/build-ios.sh --team ... --host ... --testflight
#       Archives and uploads to TestFlight, so you (and up to 100 testers)
#       install it from the TestFlight app.
#   ./scripts/build-ios.sh --team ... --host ... --adhoc
#       Archives and exports TapLogin.ipa for iPhones registered in your account.
#
# Options:
#   --team ID         Your 10-character Apple Developer Team ID (required).
#   --host DOMAIN     The domain that serves apple-app-site-association; the
#                     NFC tags link to https://DOMAIN/t/<computer ID> (required).
#   --bundle-id ID    App bundle ID (default com.taplogin.ios). Pick your own,
#                     e.g. com.yourname.taplogin, if Apple says it's taken.
#   --device UDID     Which connected iPhone to install on (default: the first).
set -euo pipefail

TEAM=""
HOST=""
BUNDLE_ID="com.taplogin.ios"
DEVICE=""
MODE="device"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --team) TEAM="${2:-}"; shift 2 ;;
    --host) HOST="${2:-}"; shift 2 ;;
    --bundle-id) BUNDLE_ID="${2:-}"; shift 2 ;;
    --device) DEVICE="${2:-}"; shift 2 ;;
    --testflight) MODE="testflight"; shift ;;
    --adhoc) MODE="adhoc"; shift ;;
    -h|--help) sed -n '2,30p' "$0"; exit 0 ;;
    *) echo "Unknown option: $1 (try --help)" >&2; exit 2 ;;
  esac
done

fail() { echo "error: $*" >&2; exit 1; }

[[ "$(uname)" == "Darwin" ]] || fail "run this on a Mac."
[[ "$TEAM" =~ ^[A-Z0-9]{10}$ ]] || fail "pass your Team ID with --team (10 letters/digits, from developer.apple.com > Membership)."
[[ -n "$HOST" && "$HOST" != "taplogin.example.com" ]] || fail "pass the domain you control with --host."
command -v xcodebuild >/dev/null || fail "Xcode isn't installed. Install it from the Mac App Store, open it once, then run this again."
if ! command -v xcodegen >/dev/null; then
  echo "XcodeGen (which creates the Xcode project) isn't installed."
  if command -v brew >/dev/null; then
    read -r -p "Install it now with Homebrew (brew install xcodegen)? [y/N] " answer
    [[ "$answer" =~ ^[Yy]$ ]] || fail "install XcodeGen, then run this again."
    brew install xcodegen
  else
    fail "install Homebrew (brew.sh) and run: brew install xcodegen"
  fi
fi

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
OUT="$ROOT/build/ios"
mkdir -p "$OUT"

echo "==> Generating TapLogin.xcodeproj"
xcodegen generate --quiet

SETTINGS=(
  DEVELOPMENT_TEAM="$TEAM"
  TAPLOGIN_LINK_HOST="$HOST"
  CODE_SIGN_STYLE=Automatic
)
BUILD_ARGS=(
  -project TapLogin.xcodeproj
  -scheme TapLogin
  -destination "generic/platform=iOS"
  -derivedDataPath "$OUT/DerivedData"
  -allowProvisioningUpdates
  "${SETTINGS[@]}"
)

# Bundle IDs are set per target in project.yml; patch a temporary copy if a custom one was given.
if [[ "$BUNDLE_ID" != "com.taplogin.ios" ]]; then
  sed -i '' "s/PRODUCT_BUNDLE_IDENTIFIER: com.taplogin.ios/PRODUCT_BUNDLE_IDENTIFIER: $BUNDLE_ID/" project.yml
  xcodegen generate --quiet
  echo "    (project.yml now uses bundle ID $BUNDLE_ID)"
fi

echo
echo "Reminder: https://$HOST/.well-known/apple-app-site-association must list $TEAM.$BUNDLE_ID"
echo "(template in docs/server/.well-known/), or tag taps won't open the app."
echo

case "$MODE" in
  device)
    echo "==> Building (Debug)"
    xcodebuild "${BUILD_ARGS[@]}" -configuration Debug build | tail -n 5
    APP="$OUT/DerivedData/Build/Products/Debug-iphoneos/TapLogin.app"
    [[ -d "$APP" ]] || fail "build finished but $APP is missing."

    if [[ -z "$DEVICE" ]]; then
      JSON="$OUT/devices.json"
      xcrun devicectl list devices --json-output "$JSON" >/dev/null
      DEVICE="$(/usr/bin/python3 - "$JSON" <<'PY'
import json, sys
devices = json.load(open(sys.argv[1])).get("result", {}).get("devices", [])
for d in devices:
    hw = d.get("hardwareProperties", {})
    conn = d.get("connectionProperties", {})
    if hw.get("platform") == "iOS" and conn.get("pairingState") == "paired":
        print(d.get("identifier", ""))
        break
PY
)"
    fi
    [[ -n "$DEVICE" ]] || fail "no paired iPhone found. Connect it by cable, unlock it, tap Trust, turn on Developer Mode (Settings > Privacy & Security), then run this again."

    echo "==> Installing on iPhone $DEVICE"
    xcrun devicectl device install app --device "$DEVICE" "$APP"
    echo
    echo "Done. Open TapLogin on the iPhone. If iOS says the developer isn't trusted, go to"
    echo "Settings > General > VPN & Device Management and trust your developer account."
    ;;

  testflight|adhoc)
    ARCHIVE="$OUT/TapLogin.xcarchive"
    echo "==> Archiving (Release)"
    xcodebuild "${BUILD_ARGS[@]}" -configuration Release -archivePath "$ARCHIVE" archive | tail -n 5

    PLIST="$OUT/ExportOptions.plist"
    if [[ "$MODE" == "testflight" ]]; then METHOD="app-store-connect"; DEST="upload"; else METHOD="release-testing"; DEST="export"; fi
    cat > "$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>$METHOD</string>
  <key>destination</key><string>$DEST</string>
  <key>teamID</key><string>$TEAM</string>
  <key>signingStyle</key><string>automatic</string>
</dict>
</plist>
PLIST

    echo "==> Exporting ($METHOD)"
    xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist "$PLIST" \
      -exportPath "$OUT/export" -allowProvisioningUpdates | tail -n 5
    if [[ "$MODE" == "testflight" ]]; then
      echo
      echo "Uploaded. In App Store Connect > TestFlight, wait for processing, then install from the TestFlight app."
      echo "(The first upload needs an app record for $BUNDLE_ID in App Store Connect; create it under My Apps.)"
    else
      echo
      echo "Exported: $OUT/export/TapLogin.ipa"
      echo "Install it on a registered iPhone with Apple Configurator, Finder, or:"
      echo "  xcrun devicectl device install app --device <UDID> \"$OUT/export/TapLogin.ipa\""
    fi
    ;;
esac
