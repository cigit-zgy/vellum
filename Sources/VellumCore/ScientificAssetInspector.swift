import CoreGraphics
import Foundation
import ImageIO

/// Scientific asset preflight metadata for PSD, SVG, TIFF, PNG, JPEG, and WebP figures.
public struct ScientificAssetMetadata: Equatable, Sendable {
    public let kind: VellumDocumentKind
    public let pixelWidth: Int?
    public let pixelHeight: Int?
    public let dpiX: Double?
    public let dpiY: Double?
    public let colorModel: String?
    public let bitDepth: Int?
    public let hasAlpha: Bool?
    public let fileSizeBytes: Int64
    public let svgViewBox: String?
    public let svgStrippedScriptCount: Int

    public init(
        kind: VellumDocumentKind,
        pixelWidth: Int?,
        pixelHeight: Int?,
        dpiX: Double?,
        dpiY: Double?,
        colorModel: String?,
        bitDepth: Int?,
        hasAlpha: Bool?,
        fileSizeBytes: Int64,
        svgViewBox: String? = nil,
        svgStrippedScriptCount: Int = 0
    ) {
        self.kind = kind
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.dpiX = dpiX
        self.dpiY = dpiY
        self.colorModel = colorModel
        self.bitDepth = bitDepth
        self.hasAlpha = hasAlpha
        self.fileSizeBytes = fileSizeBytes
        self.svgViewBox = svgViewBox
        self.svgStrippedScriptCount = svgStrippedScriptCount
    }

    /// Journals typically require vector (SVG/PDF) or >= 300 DPI raster figures for print submission.
    public var isJournalPrintReady: Bool {
        if kind == .svg || kind == .pdf { return true }
        guard let dx = dpiX, let dy = dpiY else { return false }
        return min(dx, dy) >= 299.5
    }
}

/// Pure inspector & SVG offline sanitizer for multi-format scientific assets (PSD / SVG / TIFF / PNG / JPEG / WebP).
///
/// Formal Invariants:
/// - `inspect(url:)` validates the file path fail-closed via `VellumFileSafety.validateDocumentURL`.
/// - `sanitizeSVGForOfflinePreview(_:)` strips all `<script>` blocks, inline `on*=` event attributes,
///   `javascript:` URIs, and `<foreignObject>` elements, and wraps output with a strict offline CSP
///   (`default-src 'none'; style-src 'unsafe-inline'; img-src data:;`).
public enum ScientificAssetInspector {
    public static func inspect(url: URL, allowedRoot: URL? = nil) throws -> ScientificAssetMetadata {
        let (safeURL, kind) = try VellumFileSafety.validateDocumentURL(url, allowedRoot: allowedRoot)
        let attrs = try? FileManager.default.attributesOfItem(atPath: safeURL.path)
        let fileSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0

        if kind == .svg {
            let raw = (try? String(contentsOf: safeURL, encoding: .utf8)) ?? ""
            let sanitized = sanitizeSVGForOfflinePreview(raw)
            let viewBox = extractSVGAttribute(named: "viewBox", from: raw)
            let widthVal = extractSVGDimension(named: "width", from: raw)
            let heightVal = extractSVGDimension(named: "height", from: raw)
            return ScientificAssetMetadata(
                kind: .svg,
                pixelWidth: widthVal,
                pixelHeight: heightVal,
                dpiX: nil,
                dpiY: nil,
                colorModel: "Vector (SVG)",
                bitDepth: nil,
                hasAlpha: true,
                fileSizeBytes: fileSize,
                svgViewBox: viewBox,
                svgStrippedScriptCount: sanitized.strippedCount
            )
        }

        guard let source = CGImageSourceCreateWithURL(safeURL as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return ScientificAssetMetadata(
                kind: kind,
                pixelWidth: nil,
                pixelHeight: nil,
                dpiX: nil,
                dpiY: nil,
                colorModel: nil,
                bitDepth: nil,
                hasAlpha: nil,
                fileSizeBytes: fileSize
            )
        }

        let pw = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue
        let ph = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
        let dpiX = (props[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue
        let dpiY = (props[kCGImagePropertyDPIHeight] as? NSNumber)?.doubleValue
        let model = props[kCGImagePropertyColorModel] as? String
        let depth = (props[kCGImagePropertyDepth] as? NSNumber)?.intValue
        let alpha = (props[kCGImagePropertyHasAlpha] as? NSNumber)?.boolValue

        return ScientificAssetMetadata(
            kind: kind,
            pixelWidth: pw,
            pixelHeight: ph,
            dpiX: dpiX,
            dpiY: dpiY,
            colorModel: model,
            bitDepth: depth,
            hasAlpha: alpha,
            fileSizeBytes: fileSize
        )
    }

    /// Loads a raster `CGImage` for PSD / TIFF / PNG / JPEG / WebP using ImageIO (`CGImageSource`).
    public static func loadRasterCGImage(from url: URL, allowedRoot: URL? = nil) throws -> CGImage? {
        let (safeURL, kind) = try VellumFileSafety.validateDocumentURL(url, allowedRoot: allowedRoot)
        guard kind == .psd || kind == .rasterImage else { return nil }
        guard let source = CGImageSourceCreateWithURL(safeURL as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceShouldAllowFloat: true
        ]
        return CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
    }

    /// Sanitizes raw SVG markup and embeds it in a strictly offline, zero-JS HTML container.
    public static func sanitizeSVGForOfflinePreview(
        _ rawSVG: String,
        isDarkBackground: Bool = false
    ) -> (html: String, strippedCount: Int) {
        var cleaned = rawSVG
        var stripped = 0

        let patterns = [
            #"(?is)<script\b[^>]*>.*?</script>"#,
            #"(?is)<foreignObject\b[^>]*>.*?</foreignObject>"#,
            #"(?i)\son[a-z]+\s*=\s*(\"[^\"]*\"|'[^']*'|[^\s>]+)"#,
            #"(?i)javascript\s*:"#
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: []) {
                let range = NSRange(cleaned.startIndex..., in: cleaned)
                let matches = regex.numberOfMatches(in: cleaned, options: [], range: range)
                if matches > 0 {
                    stripped += matches
                    cleaned = regex.stringByReplacingMatches(in: cleaned, options: [], range: range, withTemplate: "")
                }
            }
        }

        let bg = isDarkBackground ? "#1b1d21" : "#f5f5f7"
        let html = """
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:;">
        <style>
          html, body {
            margin: 0; padding: 24px; min-height: 100%; box-sizing: border-box;
            background: \(bg); display: flex; align-items: center; justify-content: center;
          }
          svg {
            max-width: 100%; height: auto; display: block;
            box-shadow: 0 8px 30px rgba(0,0,0,0.12);
            background: #ffffff;
          }
        </style>
        </head>
        <body>
        \(cleaned)
        </body>
        </html>
        """
        return (html, stripped)
    }

    private static func extractSVGAttribute(named name: String, from svg: String) -> String? {
        let pattern = #"(?i)\b"# + NSRegularExpression.escapedPattern(for: name) + #"\s*=\s*[\"']([^\"']+)[\"']"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []),
              let match = regex.firstMatch(in: svg, options: [], range: NSRange(svg.startIndex..., in: svg)),
              let range = Range(match.range(at: 1), in: svg) else {
            return nil
        }
        return String(svg[range]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractSVGDimension(named name: String, from svg: String) -> Int? {
        guard let raw = extractSVGAttribute(named: name, from: svg) else { return nil }
        let digits = raw.prefix { $0.isNumber || $0 == "." }
        guard let val = Double(digits), val > 0 else { return nil }
        return Int(val.rounded())
    }
}
