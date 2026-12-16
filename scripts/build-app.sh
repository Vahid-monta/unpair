#!/bin/bash
# Builds Unpair with SwiftPM and wraps it into build/Unpair.app (ad-hoc signed) plus a zip.
# Needs only the Command Line Tools (no Xcode).
#
# Usage: scripts/build-app.sh [--no-zip]
# Env:   VERSION   marketing version (default: latest git tag without "v", else 0.1.0)
#        CONFIG    release (default) or debug
#        OUT_DIR   output directory (default: build)
#        ARCHS     space separated architectures (default: "arm64 x86_64", a universal app);
#                  set it empty to build only for this Mac
#        SWIFT_BUILD_FLAGS  extra flags for swift build (Homebrew passes --disable-sandbox)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

CONFIG="${CONFIG:-release}"
OUT_DIR="${OUT_DIR:-$ROOT/build}"
MAKE_ZIP=1
[[ "${1:-}" == "--no-zip" ]] && MAKE_ZIP=0

if [[ -z "${VERSION:-}" ]]; then
  VERSION="$(git describe --tags --abbrev=0 2>/dev/null | sed 's/^v//' || true)"
  VERSION="${VERSION:-0.1.0}"
fi
BUILD_NUMBER="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
ARCHS="${ARCHS-arm64 x86_64}"
ARCH_FLAGS=()
for arch in $ARCHS; do ARCH_FLAGS+=(--arch "$arch"); done

echo "==> swift build -c $CONFIG (version $VERSION, build $BUILD_NUMBER, archs: ${ARCHS:-native})"
# shellcheck disable=SC2086
swift build -c "$CONFIG" --product Unpair ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} ${SWIFT_BUILD_FLAGS:-}
# shellcheck disable=SC2086
BIN_DIR="$(swift build -c "$CONFIG" ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} ${SWIFT_BUILD_FLAGS:-} --show-bin-path)"
for arch in $ARCHS; do
  if ! lipo "$BIN_DIR/Unpair" -verify_arch "$arch"; then
    echo "error: $BIN_DIR/Unpair has no $arch slice ($(lipo -archs "$BIN_DIR/Unpair"))" >&2
    exit 1
  fi
done

APP="$OUT_DIR/Unpair.app"
echo "==> assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Unpair" "$APP/Contents/MacOS/Unpair"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD_NUMBER/" Resources/Info.plist > "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"
if [[ -f Resources/AppIcon.icns ]]; then
  cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
  /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist"
fi
plutil -lint "$APP/Contents/Info.plist" >/dev/null

echo "==> ad-hoc signing"
codesign --force --deep --sign - --timestamp=none "$APP"
codesign --verify --strict "$APP"

if [[ "$MAKE_ZIP" == 1 ]]; then
  ZIP="$OUT_DIR/Unpair-$VERSION.zip"
  rm -f "$ZIP"
  ditto -c -k --keepParent "$APP" "$ZIP"
  echo "==> $ZIP"
fi
echo "==> done: $APP ($(lipo -archs "$APP/Contents/MacOS/Unpair"))"
