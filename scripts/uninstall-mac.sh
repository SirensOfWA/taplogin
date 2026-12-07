#!/bin/bash
# Removes the TapLogin macOS companion and everything it stored for the
# current user. Password login is unaffected (TapLogin never changes it).
#
# Usage:  ./scripts/uninstall-mac.sh        (asks before deleting)
set -euo pipefail

APP="/Applications/TapLogin.app"
CONTAINER="${HOME:?}/Library/Containers/com.taplogin.mac"

echo "This removes:"
echo "  $APP"
echo "  $CONTAINER (paired phones, history, settings)"
echo "  Keychain items for service com.taplogin.mac (this Mac's TapLogin identity)"
read -r -p "Continue? [y/N] " answer
[[ "$answer" == "y" || "$answer" == "Y" ]] || { echo "Cancelled."; exit 0; }

osascript -e 'tell application "TapLogin" to quit' >/dev/null 2>&1 || true
pkill -x TapLogin >/dev/null 2>&1 || true
sleep 1

# "Open TapLogin at login" is an SMAppService registration owned by the app
# bundle; macOS drops it when the app is deleted, so nothing else to remove.

while security delete-generic-password -s com.taplogin.mac >/dev/null 2>&1; do :; done

if [[ -d "$APP" ]]; then
  if [[ -w "/Applications" ]]; then rm -rf "$APP"; else sudo rm -rf "$APP"; fi
fi
if [[ -d "$CONTAINER" ]]; then rm -rf "$CONTAINER"; fi
pkgutil --forget com.taplogin.mac.pkg >/dev/null 2>&1 || true

echo "TapLogin removed. On each phone, remove this computer in TapLogin › Security & Devices."
