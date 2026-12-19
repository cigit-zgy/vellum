#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Vellum"
BUILD_DIR="$ROOT_DIR/tmp/build"
APP_BUNDLE="$BUILD_DIR/${APP_NAME}.app"
INSTALL_PATH="/Applications/${APP_NAME}.app"
SKIP_INSTALL=0
if [[ "${1:-}" == "--skip-install" ]]; then SKIP_INSTALL=1; fi

cd "$ROOT_DIR"

# A stable signing identity keeps macOS privacy grants (Downloads, Documents) across rebuilds.
# Ad-hoc signatures change every build, so TCC treats each build as a new app and asks again.
SIGN_IDENTITY="${VELLUM_SIGN_IDENTITY:-human-in-loop Local Code Signing}"
if ! security find-identity -v -p codesigning | grep -qF "\"$SIGN_IDENTITY\""; then
    echo "Warning: signing identity '$SIGN_IDENTITY' not found; falling back to ad-hoc signing." >&2
    SIGN_IDENTITY="-"
fi

echo "==> [1/4] Compiling Release binary (SwiftPM)..."
# SwiftPM stamps the binary as built against the deployment target instead of the real SDK
# (LC_BUILD_VERSION "sdk 14.0"), which makes AppKit keep its pre-macOS-26 palette rather than the
# system colours Preview uses. Giving the linker the real SDK version opts the app into the
# current system design. "14.0" mirrors the package platform in Package.swift.
VELLUM_SDK_VERSION="$(xcrun --show-sdk-version)"
swift build --disable-sandbox -c release \
    -Xlinker -platform_version -Xlinker macos -Xlinker 14.0 -Xlinker "$VELLUM_SDK_VERSION"

BIN_PATH="$(swift build --disable-sandbox -c release --show-bin-path)/${APP_NAME}"
if [[ ! -x "$BIN_PATH" ]]; then
    echo "Error: compiled binary not found at $BIN_PATH" >&2
    exit 1
fi

echo "==> [2/4] Generating vector AppIcon.icns..."
ICON_TMP="$BUILD_DIR/icon_work"
ICONSET="$ICON_TMP/AppIcon.iconset"
rm -rf "$ICON_TMP"
mkdir -p "$ICONSET"

cat > "$ICON_TMP/AppIcon.svg" <<'SVG'
<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
  <defs>
    <linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0%" stop-color="#27323F"/>
      <stop offset="55%" stop-color="#1A222C"/>
      <stop offset="100%" stop-color="#11171E"/>
    </linearGradient>
    <linearGradient id="paper" x1="0" y1="0" x2="0.2" y2="1">
      <stop offset="0%" stop-color="#FBF6EA"/>
      <stop offset="100%" stop-color="#EFE4CA"/>
    </linearGradient>
    <linearGradient id="fold" x1="0" y1="1" x2="1" y2="0">
      <stop offset="0%" stop-color="#DFD0AE"/>
      <stop offset="100%" stop-color="#F6EEDB"/>
    </linearGradient>
    <linearGradient id="ribbon" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="#D97B43"/>
      <stop offset="100%" stop-color="#B85629"/>
    </linearGradient>
    <filter id="shadow" x="-15%" y="-10%" width="130%" height="130%">
      <feDropShadow dx="0" dy="18" stdDeviation="24" flood-color="#000000" flood-opacity="0.42"/>
    </filter>
  </defs>

  <!-- macOS squircle base -->
  <rect x="64" y="64" width="896" height="896" rx="205" fill="url(#bg)"/>
  <rect x="66" y="66" width="892" height="892" rx="203" fill="none" stroke="#FFFFFF" stroke-opacity="0.10" stroke-width="4"/>

  <!-- Subtle back page -->
  <rect x="272" y="198" width="496" height="632" rx="34" fill="#D5C6A5" fill-opacity="0.22" transform="rotate(-3 520 514)"/>

  <!-- Main vellum sheet with folded top-right corner -->
  <g filter="url(#shadow)">
    <path d="M 276 184 H 628 L 764 320 V 804 A 36 36 0 0 1 728 840 H 276 A 36 36 0 0 1 240 804 V 220 A 36 36 0 0 1 276 184 Z" fill="url(#paper)"/>
    <!-- Corner fold -->
    <path d="M 628 184 V 286 A 34 34 0 0 0 662 320 H 764 Z" fill="url(#fold)"/>
  </g>

  <!-- Bookmark ribbon -->
  <path d="M 332 184 H 404 V 376 L 368 346 L 332 376 Z" fill="url(#ribbon)"/>

  <!-- Crisp typographic lines + subtle V emblem -->
  <rect x="332" y="430" width="320" height="22" rx="11" fill="#3B4654" fill-opacity="0.72"/>
  <rect x="332" y="484" width="356" height="16" rx="8" fill="#5A6674" fill-opacity="0.46"/>
  <rect x="332" y="524" width="330" height="16" rx="8" fill="#5A6674" fill-opacity="0.46"/>
  <rect x="332" y="564" width="290" height="16" rx="8" fill="#5A6674" fill-opacity="0.46"/>

  <!-- Precision live-reload / anchor ring accent -->
  <circle cx="622" cy="706" r="56" fill="#23303E"/>
  <path d="M 596 686 L 622 734 L 648 686" fill="none" stroke="#F6EEDB" stroke-width="14" stroke-linecap="round" stroke-linejoin="round"/>
</svg>
SVG

if command -v rsvg-convert >/dev/null 2>&1; then
    for size in 16 32 64 128 256 512; do
        rsvg-convert -w "$size" -h "$size" "$ICON_TMP/AppIcon.svg" -o "$ICONSET/icon_${size}x${size}.png"
        size2=$((size * 2))
        rsvg-convert -w "$size2" -h "$size2" "$ICON_TMP/AppIcon.svg" -o "$ICONSET/icon_${size}x${size}@2x.png"
    done
    # iconutil expects exact standard slot filenames
    rm -f "$ICONSET/icon_64x64.png" "$ICONSET/icon_64x64@2x.png"
    iconutil -c icns "$ICONSET" -o "$ICON_TMP/AppIcon.icns"
else
    echo "Warning: rsvg-convert not found; skipping custom icon generation." >&2
fi

echo "==> [3/4] Assembling ${APP_NAME}.app bundle..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources/zh-Hans.lproj" "$APP_BUNDLE/Contents/Resources/en.lproj"
cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/${APP_NAME}"
chmod +x "$APP_BUNDLE/Contents/MacOS/${APP_NAME}"

cat > "$APP_BUNDLE/Contents/Resources/zh-Hans.lproj/InfoPlist.strings" <<'STR'
"CFBundleDisplayName" = "Vellum";
"CFBundleName" = "Vellum";
STR

cat > "$APP_BUNDLE/Contents/Resources/en.lproj/InfoPlist.strings" <<'STR'
"CFBundleDisplayName" = "Vellum";
"CFBundleName" = "Vellum";
STR

if [[ -f "$ICON_TMP/AppIcon.icns" ]]; then
    cp "$ICON_TMP/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi

if [[ -d "$ROOT_DIR/assets/DocLayoutYOLO.mlmodelc" ]]; then
    echo "    Bundling self-contained CoreML layout model (DocLayoutYOLO.mlmodelc)..."
    ditto --noextattr --norsrc "$ROOT_DIR/assets/DocLayoutYOLO.mlmodelc" "$APP_BUNDLE/Contents/Resources/DocLayoutYOLO.mlmodelc"
elif [[ -f "$ROOT_DIR/assets/DocLayoutYOLO.mlmodelc.tar.gz" ]]; then
    echo "    Extracting & bundling self-contained CoreML layout model (DocLayoutYOLO.mlmodelc.tar.gz)..."
    tar -xzf "$ROOT_DIR/assets/DocLayoutYOLO.mlmodelc.tar.gz" -C "$APP_BUNDLE/Contents/Resources"
else
    echo "Error: missing required CoreML model at $ROOT_DIR/assets/DocLayoutYOLO.mlmodelc(.tar.gz)" >&2
    exit 1
fi

cat > "$APP_BUNDLE/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>zh-Hans</string>
        <string>en</string>
    </array>
    <key>CFBundleDisplayName</key>
    <string>Vellum</string>
    <key>CFBundleExecutable</key>
    <string>Vellum</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>local.vellum.pdfreader</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Vellum</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>2.16.0</string>
    <key>CFBundleVersion</key>
    <string>27</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticGraphicsSwitching</key>
    <true/>
    <key>UTExportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>local.vellum.reader-tab</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.data</string>
            </array>
        </dict>
    </array>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key>
            <string>local.vellum.sync</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>vellum</string>
            </array>
        </dict>
    </array>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>
            <string>PDF Document</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>com.adobe.pdf</string>
            </array>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>pdf</string>
            </array>
        </dict>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Scientific Figures &amp; Assets (PSD/SVG/TIFF/PNG/JPEG)</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>com.adobe.photoshop-image</string>
                <string>public.svg-image</string>
                <string>public.tiff</string>
                <string>public.png</string>
                <string>public.jpeg</string>
                <string>org.webmproject.webp</string>
            </array>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>psd</string>
                <string>svg</string>
                <string>tif</string>
                <string>tiff</string>
                <string>png</string>
                <string>jpg</string>
                <string>jpeg</string>
                <string>webp</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
PLIST

# The bundle is signed once, in the staging copy below. This project lives in an iCloud-synced
# folder, where FileProvider attaches Finder attributes to a new .app within about a second and
# codesign rejects them ("resource fork, Finder information, or similar detritus not allowed").

SIGN_STAGE="/tmp/${APP_NAME}_sign_stage.$$"
rm -rf "$SIGN_STAGE"
mkdir -p "$SIGN_STAGE"
ditto --noextattr --norsrc "$APP_BUNDLE" "$SIGN_STAGE/${APP_NAME}.app"
find "$SIGN_STAGE/${APP_NAME}.app" -name "._*" -delete
xattr -cr "$SIGN_STAGE/${APP_NAME}.app"
codesign --force --deep --sign "$SIGN_IDENTITY" "$SIGN_STAGE/${APP_NAME}.app"
codesign --verify --deep --strict "$SIGN_STAGE/${APP_NAME}.app"
rm -rf "$APP_BUNDLE"
ditto --noextattr --norsrc "$SIGN_STAGE/${APP_NAME}.app" "$APP_BUNDLE"
rm -rf "$SIGN_STAGE"
test -x "$APP_BUNDLE/Contents/MacOS/${APP_NAME}"

if [[ "$SKIP_INSTALL" -eq 1 ]]; then
    echo "==> [4/4] Signed self-contained bundle ready at $APP_BUNDLE (--skip-install)"
    exit 0
fi

echo "==> [4/4] Staging & atomically installing to $INSTALL_PATH..."
STAGE_PATH="/Applications/.${APP_NAME}.app.staging.$$"
BACKUP_PATH="/Applications/.${APP_NAME}.app.backup.$$"
rm -rf "$STAGE_PATH" "$BACKUP_PATH"

cleanup_staging() {
    rm -rf "$STAGE_PATH"
}
trap cleanup_staging EXIT

ditto --noextattr --norsrc "$APP_BUNDLE" "$STAGE_PATH"
xattr -cr "$STAGE_PATH"
codesign --force --deep --sign "$SIGN_IDENTITY" "$STAGE_PATH"
codesign --verify --deep --strict "$STAGE_PATH"
test -x "$STAGE_PATH/Contents/MacOS/${APP_NAME}"

if [[ -e "$INSTALL_PATH" ]]; then
    mv "$INSTALL_PATH" "$BACKUP_PATH"
fi

if mv "$STAGE_PATH" "$INSTALL_PATH"; then
    rm -rf "$BACKUP_PATH"
else
    echo "Install swap failed; restoring previous $INSTALL_PATH" >&2
    if [[ -e "$BACKUP_PATH" ]]; then
        mv "$BACKUP_PATH" "$INSTALL_PATH"
    fi
    exit 1
fi

echo "Done! Atomically installed at $INSTALL_PATH"
