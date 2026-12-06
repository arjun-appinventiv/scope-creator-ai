#!/usr/bin/env bash
# Wraps build/MotionLab.app in a compressed disk image: build/MotionLab.dmg
set -euo pipefail
cd "$(dirname "$0")/.."
[[ -d build/MotionLab.app ]] || scripts/build-app.sh
STAGING="$(mktemp -d)"
cp -R build/MotionLab.app "$STAGING/"
ln -s /Applications "$STAGING/Applications"
rm -f build/MotionLab.dmg
hdiutil create -volname "MotionLab" -srcfolder "$STAGING" -ov -format UDZO build/MotionLab.dmg
rm -rf "$STAGING"
echo "==> Done: build/MotionLab.dmg"
