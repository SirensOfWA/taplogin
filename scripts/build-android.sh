#!/usr/bin/env bash
# Builds the TapLogin Android app (debug APK) and optionally installs it.
#
#   ./scripts/build-android.sh --host links.example.com            # build only
#   ./scripts/build-android.sh --host links.example.com --install  # build and install over USB (adb)
#
# Needs JDK 17+ and the Android SDK (installing Android Studio gives you both;
# open the android/ folder in it once so it downloads the SDK). The first
# build downloads Gradle and the libraries, so it takes a few minutes.
set -euo pipefail

HOST=""
INSTALL=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --host) HOST="${2:-}"; shift 2 ;;
    --install) INSTALL=1; shift ;;
    -h|--help) sed -n '2,10p' "$0"; exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

fail() { echo "error: $*" >&2; exit 1; }

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT/android"

# Find a JDK: Android Studio's bundled one works if no other is installed.
if ! command -v java >/dev/null && [[ -z "${JAVA_HOME:-}" ]]; then
  for candidate in "/Applications/Android Studio.app/Contents/jbr/Contents/Home" "$HOME/android-studio/jbr" "/opt/android-studio/jbr"; do
    [[ -d "$candidate" ]] && export JAVA_HOME="$candidate" && break
  done
fi
command -v java >/dev/null || [[ -n "${JAVA_HOME:-}" ]] || fail "install JDK 17+ or Android Studio."

# Find the Android SDK.
if [[ ! -f local.properties ]]; then
  SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
  if [[ -z "$SDK" ]]; then
    for candidate in "$HOME/Library/Android/sdk" "$HOME/Android/Sdk" "${LOCALAPPDATA:-/nonexistent}/Android/Sdk"; do
      [[ -d "$candidate" ]] && SDK="$candidate" && break
    done
  fi
  [[ -n "$SDK" ]] || fail "Android SDK not found. Install Android Studio and open the android/ folder once, or set ANDROID_HOME."
  echo "sdk.dir=$SDK" > local.properties
fi

ARGS=()
[[ -n "$HOST" ]] && ARGS+=("-PTAPLOGIN_LINK_HOST=$HOST")

./gradlew ${ARGS[@]+"${ARGS[@]}"} :core:test :app:assembleDebug
APK="$ROOT/android/app/build/outputs/apk/debug/app-debug.apk"
mkdir -p "$ROOT/build"
cp "$APK" "$ROOT/build/TapLogin-debug.apk"
echo
echo "APK: $ROOT/build/TapLogin-debug.apk"

if [[ "$INSTALL" == 1 ]]; then
  ADB="$(command -v adb || true)"
  [[ -z "$ADB" && -f local.properties ]] && ADB="$(sed -n 's/^sdk.dir=//p' local.properties)/platform-tools/adb"
  [[ -x "$ADB" ]] || fail "adb not found; install Android SDK Platform-Tools."
  "$ADB" install -r "$ROOT/build/TapLogin-debug.apk"
  echo "Installed. Open TapLogin on the phone."
fi
