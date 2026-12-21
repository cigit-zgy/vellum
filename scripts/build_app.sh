#!/usr/bin/env bash
set -euo pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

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
# Stage iconset in /tmp to avoid iCloud FileProvider xattrs breaking iconutil
ICON_TMP="/tmp/${APP_NAME}_icon_work.$$"
ICONSET="$ICON_TMP/AppIcon.iconset"
rm -rf "$ICON_TMP" "$BUILD_DIR/icon_work"
mkdir -p "$ICONSET"
cleanup_icon_tmp() {
    rm -rf "$ICON_TMP"
}
trap cleanup_icon_tmp EXIT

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
    for size in 16 32 128 256 512; do
        rsvg-convert -w "$size" -h "$size" "$ICON_TMP/AppIcon.svg" -o "$ICONSET/icon_${size}x${size}.png"
        size2=$((size * 2))
        rsvg-convert -w "$size2" -h "$size2" "$ICON_TMP/AppIcon.svg" -o "$ICONSET/icon_${size}x${size}@2x.png"
    done
else
    echo "    rsvg-convert not in PATH; rendering vector AppIcon via native macOS CoreGraphics..."
    cat > "$ICON_TMP/render_icon.swift" <<'SWIFT'
import AppKit
import CoreGraphics

func rgba(_ hex: UInt32, _ a: CGFloat = 1.0) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255.0,
        green: CGFloat((hex >> 8) & 0xFF) / 255.0,
        blue: CGFloat(hex & 0xFF) / 255.0,
        alpha: a
    )
}

func renderIcon(px: Int, to path: String) throws {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    let nsCtx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = nsCtx
    let ctx = nsCtx.cgContext
    let s = CGFloat(px) / 1024.0
    ctx.translateBy(x: 0, y: CGFloat(px))
    ctx.scaleBy(x: s, y: -s)
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!

    let basePath = CGPath(roundedRect: CGRect(x: 64, y: 64, width: 896, height: 896), cornerWidth: 205, cornerHeight: 205, transform: nil)
    ctx.saveGState()
    ctx.addPath(basePath)
    ctx.clip()
    let bgGrad = CGGradient(colorsSpace: cs, colors: [rgba(0x27323F), rgba(0x1A222C), rgba(0x11171E)] as CFArray, locations: [0.0, 0.55, 1.0])!
    ctx.drawLinearGradient(bgGrad, start: CGPoint(x: 64, y: 64), end: CGPoint(x: 960, y: 960), options: [])
    ctx.restoreGState()

    ctx.addPath(CGPath(roundedRect: CGRect(x: 66, y: 66, width: 892, height: 892), cornerWidth: 203, cornerHeight: 203, transform: nil))
    ctx.setStrokeColor(rgba(0xFFFFFF, 0.10))
    ctx.setLineWidth(4)
    ctx.strokePath()

    ctx.saveGState()
    ctx.translateBy(x: 520, y: 514)
    ctx.rotate(by: -3.0 * .pi / 180.0)
    ctx.translateBy(x: -520, y: -514)
    ctx.addPath(CGPath(roundedRect: CGRect(x: 272, y: 198, width: 496, height: 632), cornerWidth: 34, cornerHeight: 34, transform: nil))
    ctx.setFillColor(rgba(0xD5C6A5, 0.22))
    ctx.fillPath()
    ctx.restoreGState()

    let sheet = CGMutablePath()
    sheet.move(to: CGPoint(x: 276, y: 184))
    sheet.addLine(to: CGPoint(x: 628, y: 184))
    sheet.addLine(to: CGPoint(x: 764, y: 320))
    sheet.addArc(tangent1End: CGPoint(x: 764, y: 840), tangent2End: CGPoint(x: 728, y: 840), radius: 36)
    sheet.addArc(tangent1End: CGPoint(x: 240, y: 840), tangent2End: CGPoint(x: 240, y: 804), radius: 36)
    sheet.addArc(tangent1End: CGPoint(x: 240, y: 184), tangent2End: CGPoint(x: 276, y: 184), radius: 36)
    sheet.closeSubpath()

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -18 * s), blur: 36 * s, color: rgba(0x000000, 0.42))
    ctx.addPath(sheet)
    ctx.setFillColor(rgba(0xF6EEDB))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(sheet)
    ctx.clip()
    let paperGrad = CGGradient(colorsSpace: cs, colors: [rgba(0xFBF6EA), rgba(0xEFE4CA)] as CFArray, locations: [0.0, 1.0])!
    ctx.drawLinearGradient(paperGrad, start: CGPoint(x: 240, y: 184), end: CGPoint(x: 360, y: 840), options: [])
    ctx.restoreGState()

    let fold = CGMutablePath()
    fold.move(to: CGPoint(x: 628, y: 184))
    fold.addArc(tangent1End: CGPoint(x: 628, y: 320), tangent2End: CGPoint(x: 662, y: 320), radius: 34)
    fold.addLine(to: CGPoint(x: 764, y: 320))
    fold.closeSubpath()
    ctx.saveGState()
    ctx.addPath(fold)
    ctx.clip()
    let foldGrad = CGGradient(colorsSpace: cs, colors: [rgba(0xDFD0AE), rgba(0xF6EEDB)] as CFArray, locations: [0.0, 1.0])!
    ctx.drawLinearGradient(foldGrad, start: CGPoint(x: 628, y: 320), end: CGPoint(x: 764, y: 184), options: [])
    ctx.restoreGState()

    let rib = CGMutablePath()
    rib.move(to: CGPoint(x: 332, y: 184))
    rib.addLine(to: CGPoint(x: 404, y: 184))
    rib.addLine(to: CGPoint(x: 404, y: 376))
    rib.addLine(to: CGPoint(x: 368, y: 346))
    rib.addLine(to: CGPoint(x: 332, y: 376))
    rib.closeSubpath()
    ctx.saveGState()
    ctx.addPath(rib)
    ctx.clip()
    let ribGrad = CGGradient(colorsSpace: cs, colors: [rgba(0xD97B43), rgba(0xB85629)] as CFArray, locations: [0.0, 1.0])!
    ctx.drawLinearGradient(ribGrad, start: CGPoint(x: 368, y: 184), end: CGPoint(x: 368, y: 376), options: [])
    ctx.restoreGState()

    let lines: [(CGRect, CGFloat, UInt32, CGFloat)] = [
        (CGRect(x: 332, y: 430, width: 320, height: 22), 11, 0x3B4654, 0.72),
        (CGRect(x: 332, y: 484, width: 356, height: 16), 8, 0x5A6674, 0.46),
        (CGRect(x: 332, y: 524, width: 330, height: 16), 8, 0x5A6674, 0.46),
        (CGRect(x: 332, y: 564, width: 290, height: 16), 8, 0x5A6674, 0.46),
    ]
    for (r, rad, col, alpha) in lines {
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: rad, cornerHeight: rad, transform: nil))
        ctx.setFillColor(rgba(col, alpha))
        ctx.fillPath()
    }

    ctx.addEllipse(in: CGRect(x: 622 - 56, y: 706 - 56, width: 112, height: 112))
    ctx.setFillColor(rgba(0x23303E))
    ctx.fillPath()

    ctx.move(to: CGPoint(x: 596, y: 686))
    ctx.addLine(to: CGPoint(x: 622, y: 734))
    ctx.addLine(to: CGPoint(x: 648, y: 686))
    ctx.setStrokeColor(rgba(0xF6EEDB))
    ctx.setLineWidth(14)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.strokePath()

    NSGraphicsContext.restoreGraphicsState()
    let png = rep.representation(using: .png, properties: [:])!
    try png.write(to: URL(fileURLWithPath: path))
}

let outDir = CommandLine.arguments[1]
for base in [16, 32, 128, 256, 512] {
    try renderIcon(px: base, to: "\(outDir)/icon_\(base)x\(base).png")
    try renderIcon(px: base * 2, to: "\(outDir)/icon_\(base)x\(base)@2x.png")
}
SWIFT
    swift "$ICON_TMP/render_icon.swift" "$ICONSET"
fi

xattr -cr "$ICONSET" 2>/dev/null || true
if ! iconutil -c icns "$ICONSET" -o "$ICON_TMP/AppIcon.icns" 2>/dev/null || [[ ! -s "$ICON_TMP/AppIcon.icns" ]]; then
    echo "    iconutil unavailable or rejected iconset; packing standard PNG-backed Apple icns via Python stdlib..."
    python3 - "$ICONSET" "$ICON_TMP/AppIcon.icns" <<'PY'
import os, struct, sys
iconset, out_path = sys.argv[1], sys.argv[2]
slots = [
    (b"icp4", "icon_16x16.png"),
    (b"icp5", "icon_32x32.png"),
    (b"icp6", "icon_32x32@2x.png"),
    (b"ic07", "icon_128x128.png"),
    (b"ic08", "icon_256x256.png"),
    (b"ic09", "icon_512x512.png"),
    (b"ic10", "icon_512x512@2x.png"),
    (b"ic11", "icon_16x16@2x.png"),
    (b"ic12", "icon_32x32@2x.png"),
    (b"ic13", "icon_128x128@2x.png"),
    (b"ic14", "icon_256x256@2x.png"),
]
chunks = []
for ostype, fname in slots:
    fpath = os.path.join(iconset, fname)
    if not os.path.isfile(fpath):
        raise SystemExit(f"Missing icon PNG: {fpath}")
    with open(fpath, "rb") as f:
        data = f.read()
    chunks.append(struct.pack(">4sI", ostype, 8 + len(data)) + data)
body = b"".join(chunks)
with open(out_path, "wb") as f:
    f.write(struct.pack(">4sI", b"icns", 8 + len(body)) + body)
PY
fi

if [[ ! -s "$ICON_TMP/AppIcon.icns" ]]; then
    echo "Error: failed to generate AppIcon.icns" >&2
    exit 1
fi

echo "==> [3/4] Assembling ${APP_NAME}.app bundle & Quick Look PlugIns..."
rm -rf "$APP_BUNDLE"
mkdir -p \
    "$APP_BUNDLE/Contents/MacOS" \
    "$APP_BUNDLE/Contents/PlugIns/VellumQuickLookPreview.appex/Contents/MacOS" \
    "$APP_BUNDLE/Contents/PlugIns/VellumQuickLookThumbnail.appex/Contents/MacOS" \
    "$APP_BUNDLE/Contents/Resources/zh-Hans.lproj" \
    "$APP_BUNDLE/Contents/Resources/en.lproj"
cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/${APP_NAME}"
chmod +x "$APP_BUNDLE/Contents/MacOS/${APP_NAME}"

echo "    Compiling native Finder Quick Look Preview & Thumbnail extensions (.appex)..."
QL_SHARED_SOURCES=(
    "$ROOT_DIR/Sources/VellumCore/VellumFileSafety.swift"
    "$ROOT_DIR/Sources/VellumCore/ScientificAssetInspector.swift"
    "$ROOT_DIR/Sources/VellumCore/PSDQuickLookRenderer.swift"
)

APPEX_TARGET="$(uname -m)-apple-macos14.0"

swiftc -swift-version 6 -O -target "$APPEX_TARGET" -parse-as-library -application-extension \
    "${QL_SHARED_SOURCES[@]}" \
    "$ROOT_DIR/Sources/VellumQuickLookPreview/VellumPSDPreviewProvider.swift" \
    -framework Foundation -framework CoreGraphics -framework ImageIO -framework PDFKit \
    -framework QuickLookUI -framework UniformTypeIdentifiers \
    -Xlinker -e -Xlinker _NSExtensionMain \
    -o "$APP_BUNDLE/Contents/PlugIns/VellumQuickLookPreview.appex/Contents/MacOS/VellumQuickLookPreview"

swiftc -swift-version 6 -O -target "$APPEX_TARGET" -parse-as-library -application-extension \
    "${QL_SHARED_SOURCES[@]}" \
    "$ROOT_DIR/Sources/VellumQuickLookThumbnail/VellumPSDThumbnailProvider.swift" \
    -framework Foundation -framework CoreGraphics -framework ImageIO -framework PDFKit \
    -framework QuickLookThumbnailing -framework UniformTypeIdentifiers \
    -Xlinker -e -Xlinker _NSExtensionMain \
    -o "$APP_BUNDLE/Contents/PlugIns/VellumQuickLookThumbnail.appex/Contents/MacOS/VellumQuickLookThumbnail"

chmod +x \
    "$APP_BUNDLE/Contents/PlugIns/VellumQuickLookPreview.appex/Contents/MacOS/VellumQuickLookPreview" \
    "$APP_BUNDLE/Contents/PlugIns/VellumQuickLookThumbnail.appex/Contents/MacOS/VellumQuickLookThumbnail"

cat > "$APP_BUNDLE/Contents/PlugIns/VellumQuickLookPreview.appex/Contents/Info.plist" <<'QL_PREV_PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>Vellum PSD Quick Look Preview</string>
    <key>CFBundleExecutable</key>
    <string>VellumQuickLookPreview</string>
    <key>CFBundleIdentifier</key>
    <string>local.vellum.pdfreader.QuickLookPreview</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>VellumQuickLookPreview</string>
    <key>CFBundlePackageType</key>
    <string>XPC!</string>
    <key>CFBundleShortVersionString</key>
    <string>2.16.0</string>
    <key>CFBundleSupportedPlatforms</key>
    <array>
        <string>MacOSX</string>
    </array>
    <key>CFBundleVersion</key>
    <string>28</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>UTImportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>com.adobe.photoshop-image</string>
            <key>UTTypeDescription</key>
            <string>Adobe Photoshop Document</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.composite-content</string>
                <string>public.data</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>psd</string>
                    <string>PSD</string>
                </array>
                <key>public.mime-type</key>
                <array>
                    <string>image/vnd.adobe.photoshop</string>
                </array>
            </dict>
        </dict>
    </array>
    <key>NSExtension</key>
    <dict>
        <key>com.apple.showsInExtensionsManager</key>
        <true/>
        <key>NSExtensionAttributes</key>
        <dict>
            <key>QLIsDataBasedPreview</key>
            <true/>
            <key>QLSupportedContentTypes</key>
            <array>
                <string>com.adobe.photoshop-image</string>
            </array>
            <key>QLSupportsSearchableItems</key>
            <false/>
        </dict>
        <key>NSExtensionPointIdentifier</key>
        <string>com.apple.quicklook.preview</string>
        <key>NSExtensionPrincipalClass</key>
        <string>VellumPSDPreviewProvider</string>
    </dict>
</dict>
</plist>
QL_PREV_PLIST

cat > "$APP_BUNDLE/Contents/PlugIns/VellumQuickLookThumbnail.appex/Contents/Info.plist" <<'QL_THUMB_PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>Vellum PSD Quick Look Thumbnail</string>
    <key>CFBundleExecutable</key>
    <string>VellumQuickLookThumbnail</string>
    <key>CFBundleIdentifier</key>
    <string>local.vellum.pdfreader.QuickLookThumbnail</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>VellumQuickLookThumbnail</string>
    <key>CFBundlePackageType</key>
    <string>XPC!</string>
    <key>CFBundleShortVersionString</key>
    <string>2.16.0</string>
    <key>CFBundleSupportedPlatforms</key>
    <array>
        <string>MacOSX</string>
    </array>
    <key>CFBundleVersion</key>
    <string>28</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>UTImportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>com.adobe.photoshop-image</string>
            <key>UTTypeDescription</key>
            <string>Adobe Photoshop Document</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.composite-content</string>
                <string>public.data</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>psd</string>
                    <string>PSD</string>
                </array>
                <key>public.mime-type</key>
                <array>
                    <string>image/vnd.adobe.photoshop</string>
                </array>
            </dict>
        </dict>
    </array>
    <key>NSExtension</key>
    <dict>
        <key>com.apple.showsInExtensionsManager</key>
        <true/>
        <key>NSExtensionAttributes</key>
        <dict>
            <key>QLSupportedContentTypes</key>
            <array>
                <string>com.adobe.photoshop-image</string>
            </array>
            <key>QLThumbnailMinimumDimension</key>
            <integer>0</integer>
        </dict>
        <key>NSExtensionPointIdentifier</key>
        <string>com.apple.quicklook.thumbnail</string>
        <key>NSExtensionPrincipalClass</key>
        <string>VellumPSDThumbnailProvider</string>
    </dict>
</dict>
</plist>
QL_THUMB_PLIST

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
    <string>28</string>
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
    <key>UTImportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>com.adobe.photoshop-image</string>
            <key>UTTypeDescription</key>
            <string>Adobe Photoshop Document</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.composite-content</string>
                <string>public.data</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>psd</string>
                    <string>PSD</string>
                </array>
                <key>public.mime-type</key>
                <array>
                    <string>image/vnd.adobe.photoshop</string>
                </array>
            </dict>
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

# Sign nested Quick Look .appex bundles individually with App Sandbox entitlements FIRST,
# then sign the outer Vellum.app WITHOUT --deep so inner .appex entitlements remain intact.
sign_vellum_bundle() {
    local target_app="$1"
    local ent_file="$2"
    find "$target_app" -name "._*" -delete
    xattr -cr "$target_app"
    for appex in "$target_app"/Contents/PlugIns/*.appex; do
        if [[ -d "$appex" ]]; then
            codesign --force --entitlements "$ent_file" --sign "$SIGN_IDENTITY" "$appex"
        fi
    done
    codesign --force --sign "$SIGN_IDENTITY" "$target_app"
    codesign --verify --deep --strict "$target_app"
}

SIGN_STAGE="/tmp/${APP_NAME}_sign_stage.$$"
rm -rf "$SIGN_STAGE"
mkdir -p "$SIGN_STAGE"
cat > "$SIGN_STAGE/appex.entitlements" <<'ENT'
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

ditto --noextattr --norsrc "$APP_BUNDLE" "$SIGN_STAGE/${APP_NAME}.app"
sign_vellum_bundle "$SIGN_STAGE/${APP_NAME}.app" "$SIGN_STAGE/appex.entitlements"
rm -rf "$APP_BUNDLE"
ditto --noextattr --norsrc "$SIGN_STAGE/${APP_NAME}.app" "$APP_BUNDLE"
xattr -cr "$APP_BUNDLE" 2>/dev/null || true
rm -rf "$SIGN_STAGE"
test -x "$APP_BUNDLE/Contents/MacOS/${APP_NAME}"

if [[ "$SKIP_INSTALL" -eq 1 ]]; then
    echo "==> [4/4] Signed self-contained bundle ready at $APP_BUNDLE (--skip-install)"
    exit 0
fi

echo "==> [4/4] Staging & atomically installing to $INSTALL_PATH..."
STAGE_PATH="/Applications/.${APP_NAME}.app.staging.$$"
BACKUP_PATH="/Applications/.${APP_NAME}.app.backup.$$"
ENT_STAGE="/tmp/${APP_NAME}_appex_ent.$$"
rm -rf "$STAGE_PATH" "$BACKUP_PATH" "$ENT_STAGE"

cleanup_staging() {
    rm -rf "$STAGE_PATH" "$ICON_TMP" "$ENT_STAGE"
}
trap cleanup_staging EXIT

cat > "$ENT_STAGE" <<'ENT'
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

ditto --noextattr --norsrc "$APP_BUNDLE" "$STAGE_PATH"
sign_vellum_bundle "$STAGE_PATH" "$ENT_STAGE"
test -x "$STAGE_PATH/Contents/MacOS/${APP_NAME}"

if pgrep -x "$APP_NAME" >/dev/null 2>&1; then
    echo "    Stopping running ${APP_NAME} instance so updated binary takes effect..."
    killall "$APP_NAME" 2>/dev/null || true
    for _ in 1 2 3 4 5; do
        pgrep -x "$APP_NAME" >/dev/null 2>&1 || break
        sleep 0.2
    done
fi

if [[ -e "$INSTALL_PATH" ]]; then
    mv "$INSTALL_PATH" "$BACKUP_PATH"
fi

if mv "$STAGE_PATH" "$INSTALL_PATH"; then
    rm -rf "$BACKUP_PATH"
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
    echo "Install swap failed; restoring previous $INSTALL_PATH" >&2
    if [[ -e "$BACKUP_PATH" ]]; then
        mv "$BACKUP_PATH" "$INSTALL_PATH"
    fi
    exit 1
fi

echo "Done! Atomically installed at $INSTALL_PATH (with Finder Quick Look Preview & Thumbnail extensions)"
