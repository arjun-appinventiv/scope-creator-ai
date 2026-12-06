#!/usr/bin/env bash
# Builds build/MotionLab.app from the Swift package (no Xcode project needed).
#
#   scripts/build-app.sh                      # release build, ad-hoc signed
#   UNIVERSAL=1 scripts/build-app.sh          # arm64 + x86_64
#   SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" scripts/build-app.sh
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${CONFIG:-release}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
ARCH_FLAGS=()
if [[ "${UNIVERSAL:-0}" == "1" ]]; then
  ARCH_FLAGS=(--arch arm64 --arch x86_64)
fi

echo "==> Building ($CONFIG)"
swift build -c "$CONFIG" --product MotionLab ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"}
BIN_DIR="$(swift build -c "$CONFIG" --product MotionLab ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} --show-bin-path)"

APP="build/MotionLab.app"
echo "==> Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/MotionLab" "$APP/Contents/MacOS/MotionLab"
cp Packaging/Info.plist "$APP/Contents/Info.plist"
if [[ -f Packaging/AppIcon.icns ]]; then
  cp Packaging/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
  /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist" || true
fi

echo "==> Signing with identity: $SIGN_IDENTITY"
codesign --force --options runtime --timestamp=none \
  --entitlements Packaging/MotionLab.entitlements \
  --sign "$SIGN_IDENTITY" "$APP"
codesign --verify --strict --verbose=2 "$APP"

echo "==> Done: $APP"
echo "    Run it with: open $APP"
