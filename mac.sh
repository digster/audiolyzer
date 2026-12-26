#!/bin/bash
# Convenience script for running Audiolyzer on this Mac.
set -euo pipefail

readonly APP_NAME="Audiolyzer"
readonly ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly BUILD_DIR="$ROOT/build"
readonly BUILT_APP="$BUILD_DIR/Build/Products/Release/$APP_NAME.app"
readonly INSTALLED_APP="/Applications/$APP_NAME.app"

usage() {
  echo "Usage: ./mac.sh install"
  echo
  echo "  install   Build $APP_NAME, sign it, put it in Applications and open it."
  echo "            Run it again to update. Your settings are kept."
}

fail() {
  echo "Error: $*" >&2
  exit 1
}

# Prints the fingerprint of the first usable signing certificate, or "-" for an
# ad-hoc signature when there is none.
signing_identity() {
  local identity
  identity="$(security find-identity -v -p codesigning | awk '/Apple Development|Developer ID Application/ { print $2; exit }')"
  echo "${identity:--}"
}

# Asks the running copy to exit, then waits for it. macOS restores normal sound
# as soon as the process is gone.
stop_running_app() {
  pkill -x "$APP_NAME" 2>/dev/null || return 0
  for _ in {1..50}; do
    pgrep -x "$APP_NAME" >/dev/null || return 0
    sleep 0.1
  done
  fail "$APP_NAME is still running. Quit it and try again."
}

# macOS can refuse to open an app for a moment after its old copy has quit.
open_app() {
  for _ in {1..10}; do
    open "$INSTALLED_APP" 2>/dev/null && return 0
    sleep 0.5
  done
  fail "$APP_NAME is installed but could not be opened. Open it from Applications."
}

install_app() {
  xcrun --find xcodebuild >/dev/null 2>&1 || fail "Xcode is needed to build $APP_NAME."

  local identity log="$BUILD_DIR/install.log"
  identity="$(signing_identity)"
  if [[ "$identity" == "-" ]]; then
    echo "No signing certificate found. macOS will ask for the audio permission again after every install."
  fi

  mkdir -p "$BUILD_DIR"
  echo "Building..."
  xcodebuild -project "$ROOT/$APP_NAME.xcodeproj" -scheme "$APP_NAME" -configuration Release \
    -destination "generic/platform=macOS" -derivedDataPath "$BUILD_DIR" \
    ONLY_ACTIVE_ARCH=YES ARCHS="$(uname -m)" CODE_SIGN_IDENTITY="$identity" \
    build >"$log" 2>&1 || { grep -E "error:" "$log" | sort -u >&2; fail "The build failed. Full log: $log"; }

  # Without this text macOS denies audio capture and never shows a prompt.
  plutil -extract NSAudioCaptureUsageDescription raw "$BUILT_APP/Contents/Info.plist" >/dev/null 2>&1 \
    || fail "The built app is missing its audio permission text."
  codesign --verify --strict "$BUILT_APP" || fail "The built app is not signed correctly."

  # Copy next to the old version first, so a failed copy never removes a working app.
  local staged="$INSTALLED_APP.new"
  rm -rf "$staged"
  ditto "$BUILT_APP" "$staged"
  stop_running_app
  rm -rf "$INSTALLED_APP"
  mv "$staged" "$INSTALLED_APP"

  open_app
  echo "Installed and opened $INSTALLED_APP"
}

case "${1:-}" in
  install) install_app ;;
  -h | --help) usage ;;
  *)
    usage >&2
    exit 64
    ;;
esac
