#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Vellum"
BUILD_DIR="$ROOT_DIR/tmp/build"
APP_BUNDLE="$BUILD_DIR/${APP_NAME}.app"
INSTALL_PATH="/Applications/${APP_NAME}.app"

SKIP_BUILD=0
NO_INSTALL=0
CUSTOM_OUT=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --skip-build)
            SKIP_BUILD=1
            shift
            ;;
        --no-install)
            NO_INSTALL=1
            shift
            ;;
        -o|--output)
            CUSTOM_OUT="${2:-}"
            shift 2
            ;;
        -h|--help)
            cat <<'HELP'
Usage: ./scripts/package_dmg.sh [options]

Builds a 100% self-contained Vellum.app (with embedded DocLayoutYOLO.mlmodelc),
atomically installs to /Applications/Vellum.app, and packages a distributable DMG.

Options:
  --skip-build     Use already-built tmp/build/Vellum.app (fast ~3s install + DMG)
  --no-install     Package DMG only without replacing /Applications/Vellum.app
  -o, --output     Custom output .dmg path (default: tmp/build/Vellum-<version>-macOS-arm64.dmg)
  -h, --help       Show this help message

Default packaging also updates Vellum.dmg in the primary checkout's root.
HELP
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            exit 1
            ;;
    esac
done

if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
    echo "Warning: Run WITHOUT sudo so your login Keychain signing certificate is used and .build stays owned by $(logname 2>/dev/null || echo 'your user')." >&2
fi

cd "$ROOT_DIR"

if [[ "$SKIP_BUILD" -eq 0 ]]; then
    if [[ "$NO_INSTALL" -eq 1 ]]; then
        bash "$ROOT_DIR/scripts/build_app.sh" --skip-install
    else
        bash "$ROOT_DIR/scripts/build_app.sh"
    fi
fi

if [[ ! -d "$APP_BUNDLE" ]]; then
    echo "Error: $APP_BUNDLE not found. Run without --skip-build first." >&2
    exit 1
fi

if [[ ! -x "$APP_BUNDLE/Contents/MacOS/${APP_NAME}" ]]; then
    echo "Error: missing executable inside $APP_BUNDLE/Contents/MacOS/${APP_NAME}" >&2
    exit 1
fi
if [[ ! -d "$APP_BUNDLE/Contents/Resources/DocLayoutYOLO.mlmodelc" ]]; then
    echo "Error: missing bundled CoreML model inside $APP_BUNDLE/Contents/Resources/DocLayoutYOLO.mlmodelc" >&2
    exit 1
fi

VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP_BUNDLE/Contents/Info.plist" 2>/dev/null || echo "2.16.0")"
ARCH="$(uname -m)"
DMG_PATH="${CUSTOM_OUT:-$BUILD_DIR/${APP_NAME}-${VERSION}-macOS-${ARCH}.dmg}"
LATEST_DMG=""
if [[ -z "$CUSTOM_OUT" ]]; then
    PRIMARY_CHECKOUT="$ROOT_DIR"
    if IFS= read -r -d '' entry < <(git -C "$ROOT_DIR" worktree list --porcelain -z 2>/dev/null); then
        PRIMARY_CHECKOUT="${entry#worktree }"
    fi
    LATEST_DMG="$PRIMARY_CHECKOUT/${APP_NAME}.dmg"
fi

SIGN_IDENTITY="${VELLUM_SIGN_IDENTITY:-human-in-loop Local Code Signing}"
if ! security find-identity -v -p codesigning 2>/dev/null | grep -qF "\"$SIGN_IDENTITY\""; then
    SIGN_IDENTITY="-"
fi

echo "==> [DMG 1/3] Staging clean signed ${APP_NAME}.app (${VERSION}) + /Applications link..."
DMG_STAGE="/tmp/${APP_NAME}_dmg_stage.$$"
LATEST_STAGE=""
rm -rf "$DMG_STAGE"
mkdir -p "$DMG_STAGE" "$(dirname "$DMG_PATH")"

cleanup() {
    rm -rf "$DMG_STAGE"
    if [[ -n "$LATEST_STAGE" ]]; then rm -rf "$LATEST_STAGE"; fi
}
trap cleanup EXIT

ditto --noextattr --norsrc "$APP_BUNDLE" "$DMG_STAGE/${APP_NAME}.app"
find "$DMG_STAGE/${APP_NAME}.app" -name "._*" -delete
xattr -cr "$DMG_STAGE/${APP_NAME}.app"
cat > "$DMG_STAGE/appex.entitlements" <<'ENT'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.security.app-sandbox</key>
    <true/>
    <key>com.apple.security.files.user-selected.read-only</key>
    <true/>
</dict>
</plist>
ENT
for appex in "$DMG_STAGE/${APP_NAME}.app"/Contents/PlugIns/*.appex; do
    if [[ -d "$appex" ]]; then
        codesign --force --entitlements "$DMG_STAGE/appex.entitlements" --sign "$SIGN_IDENTITY" "$appex"
    fi
done
rm -f "$DMG_STAGE/appex.entitlements"
codesign --force --sign "$SIGN_IDENTITY" "$DMG_STAGE/${APP_NAME}.app"
codesign --verify --deep --strict "$DMG_STAGE/${APP_NAME}.app"

# If --skip-build was used and --no-install was not set, also sync /Applications/Vellum.app atomically
if [[ "$SKIP_BUILD" -eq 1 && "$NO_INSTALL" -eq 0 ]]; then
    echo "    Syncing signed ${APP_NAME}.app (${VERSION}) to ${INSTALL_PATH}..."
    STAGE_APP="/Applications/.${APP_NAME}.app.staging.$$"
    BACKUP_APP="/Applications/.${APP_NAME}.app.backup.$$"
    rm -rf "$STAGE_APP" "$BACKUP_APP"
    ditto --noextattr --norsrc "$DMG_STAGE/${APP_NAME}.app" "$STAGE_APP"
    if pgrep -x "$APP_NAME" >/dev/null 2>&1; then
        killall "$APP_NAME" 2>/dev/null || true
        sleep 0.3
    fi
    xattr -cr "$STAGE_APP" 2>/dev/null || true
    if [[ -e "$INSTALL_PATH" ]]; then mv "$INSTALL_PATH" "$BACKUP_APP"; fi
    if mv "$STAGE_APP" "$INSTALL_PATH"; then
        rm -rf "$BACKUP_APP"
        touch "$INSTALL_PATH"
        /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -R -f -trusted "$INSTALL_PATH" >/dev/null 2>&1 || true
        if command -v pluginkit >/dev/null 2>&1; then
            pluginkit -a "$INSTALL_PATH/Contents/PlugIns/VellumQuickLookPreview.appex" >/dev/null 2>&1 || true
            pluginkit -a "$INSTALL_PATH/Contents/PlugIns/VellumQuickLookThumbnail.appex" >/dev/null 2>&1 || true
            pluginkit -e use -i local.vellum.pdfreader.QuickLookPreview >/dev/null 2>&1 || true
            pluginkit -e use -i local.vellum.pdfreader.QuickLookThumbnail >/dev/null 2>&1 || true
        fi
        if command -v qlmanage >/dev/null 2>&1; then
            qlmanage -r >/dev/null 2>&1 || true
            qlmanage -r cache >/dev/null 2>&1 || true
        fi
    else
        [[ -e "$BACKUP_APP" ]] && mv "$BACKUP_APP" "$INSTALL_PATH"
        rm -rf "$STAGE_APP"
        exit 1
    fi
fi

ln -s /Applications "$DMG_STAGE/Applications"

echo "==> [DMG 2/3] Building compressed UDZO disk image..."
rm -f "$DMG_PATH"
hdiutil create \
    -volname "${APP_NAME} ${VERSION}" \
    -srcfolder "$DMG_STAGE" \
    -ov \
    -format UDZO \
    -imagekey zlib-level=9 \
    "$DMG_PATH"

if [[ "$SIGN_IDENTITY" != "-" ]]; then
    codesign --force --sign "$SIGN_IDENTITY" "$DMG_PATH"
fi

echo "==> [DMG 3/3] Verifying disk image..."
hdiutil verify "$DMG_PATH"
DMG_SIZE="$(du -sh "$DMG_PATH" | awk '{print $1}')"
DMG_SHA256="$(shasum -a 256 "$DMG_PATH" | awk '{print $1}')"
if [[ -n "$LATEST_DMG" ]]; then
    if [[ -d "$LATEST_DMG" ]]; then
        echo "Error: $LATEST_DMG is a directory." >&2
        exit 1
    fi
    mkdir -p "$PRIMARY_CHECKOUT/tmp"
    LATEST_STAGE="$(mktemp -d "$PRIMARY_CHECKOUT/tmp/.${APP_NAME}-dmg.XXXXXX")"
    cp "$DMG_PATH" "$LATEST_STAGE/latest.dmg"
    cmp "$DMG_PATH" "$LATEST_STAGE/latest.dmg"
    mv -fh "$LATEST_STAGE/latest.dmg" "$LATEST_DMG"
fi

echo ""
echo "============================================================"
echo "  Self-Contained DMG Ready!"
echo "  App    : $INSTALL_PATH (v${VERSION})"
echo "  DMG    : $DMG_PATH"
if [[ -n "$LATEST_DMG" ]]; then echo "  Latest : $LATEST_DMG"; fi
echo "  Size   : $DMG_SIZE (includes native DocLayoutYOLO.mlmodelc)"
echo "  SHA256 : $DMG_SHA256"
echo "============================================================"
