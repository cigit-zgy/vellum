#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${VELLUM_VERSION:-1.0.0}"
BUILD_NUMBER="${VELLUM_BUILD:-1}"
UNIVERSAL="${VELLUM_UNIVERSAL:-1}"
ARCH_LABEL="universal"
if [[ "$UNIVERSAL" != "1" ]]; then
    ARCH_LABEL="$(uname -m)"
fi

DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$ROOT_DIR/build/Vellum.app"
ZIP_NAME="Vellum-v${VERSION}-macos-${ARCH_LABEL}.zip"
DMG_NAME="Vellum-v${VERSION}-macos-${ARCH_LABEL}.dmg"
DMG_STAGE="$ROOT_DIR/build/dmg_stage"

cd "$ROOT_DIR"
rm -rf "$DIST_DIR" "$DMG_STAGE"
mkdir -p "$DIST_DIR" "$DMG_STAGE"

VELLUM_INSTALL=0 VELLUM_UNIVERSAL="$UNIVERSAL" VELLUM_VERSION="$VERSION" VELLUM_BUILD="$BUILD_NUMBER" \
    "$ROOT_DIR/scripts/build_app.sh"

# Re-copy cleanly via ditto so archive never contains macOS Finder/iCloud extended attributes.
ditto --noextattr --norsrc "$APP_BUNDLE" "$DMG_STAGE/Vellum.app"
xattr -cr "$DMG_STAGE/Vellum.app"
codesign --force --deep --sign "${VELLUM_SIGN_IDENTITY:--}" "$DMG_STAGE/Vellum.app"
codesign --verify --deep --strict "$DMG_STAGE/Vellum.app"

echo "==> Packaging ZIP ($ZIP_NAME)..."
(cd "$DMG_STAGE" && ditto -c -k --sequesterRsrc --keepParent "Vellum.app" "$DIST_DIR/$ZIP_NAME")

echo "==> Packaging DMG ($DMG_NAME)..."
ln -s /Applications "$DMG_STAGE/Applications"
hdiutil create \
    -volname "Vellum ${VERSION}" \
    -srcfolder "$DMG_STAGE" \
    -ov -format UDZO \
    "$DIST_DIR/$DMG_NAME" >/dev/null

echo "==> Computing SHA256SUMS.txt..."
(cd "$DIST_DIR" && shasum -a 256 "$ZIP_NAME" "$DMG_NAME" > SHA256SUMS.txt)
cat "$DIST_DIR/SHA256SUMS.txt"
