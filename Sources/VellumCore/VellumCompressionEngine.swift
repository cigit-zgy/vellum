import Compression
import CoreGraphics
import Foundation
import ImageIO
@preconcurrency import PDFKit
import Quartz
import UniformTypeIdentifiers

// MARK: - Compression Profiles, Formats & Result Models

public enum PDFCompressionTier: String, CaseIterable, Identifiable, Sendable {
    case losslessStructure
    case journal300DPI
    case review150DPI
    case compact96DPI

    public var id: String { rawValue }

    public var targetDPI: Int? {
        switch self {
        case .losslessStructure: return nil
        case .journal300DPI: return 300
        case .review150DPI: return 150
        case .compact96DPI: return 96
        }
    }

    public var jpegQuality: Double {
        switch self {
        case .losslessStructure: return 1.0
        case .journal300DPI: return 0.88
        case .review150DPI: return 0.76
        case .compact96DPI: return 0.60
        }
    }

    public func label(english: Bool) -> String {
        switch self {
        case .losslessStructure:
            return english ? "Lossless Structure Optimization" : "纯无损结构优化（零像素损耗）"
        case .journal300DPI:
            return english ? "Journal Submission (300 DPI)" : "期刊投稿级（300 DPI 印刷标准）"
        case .review150DPI:
            return english ? "Peer Review & Email (150 DPI)" : "审稿与传阅（150 DPI 均衡瘦身）"
        case .compact96DPI:
            return english ? "Maximum Shrink (96 DPI)" : "极致轻量（96 DPI 快速预览）"
        }
    }
}

public enum AssetCompressionFormat: String, CaseIterable, Identifiable, Sendable {
    case pngQuantized8Bit
    case tiffLZW
    case pngLossless
    case jpeg
    case heic
    case pdfFigure

    public var id: String { rawValue }

    public var preferredExtension: String {
        switch self {
        case .pngQuantized8Bit, .pngLossless: return "png"
        case .tiffLZW: return "tiff"
        case .jpeg: return "jpg"
        case .heic: return "heic"
        case .pdfFigure: return "pdf"
        }
    }

    public var allowedExtensions: Set<String> {
        switch self {
        case .pngQuantized8Bit, .pngLossless: return ["png"]
        case .tiffLZW: return ["tif", "tiff"]
        case .jpeg: return ["jpg", "jpeg"]
        case .heic: return ["heic"]
        case .pdfFigure: return ["pdf"]
        }
    }

    public var contentType: UTType {
        switch self {
        case .pngQuantized8Bit, .pngLossless: return .png
        case .tiffLZW: return .tiff
        case .jpeg: return .jpeg
        case .heic: return .heic
        case .pdfFigure: return .pdf
        }
    }

    public var supportsQualitySlider: Bool {
        self == .jpeg || self == .heic
    }

    public func label(english: Bool) -> String {
        switch self {
        case .pngQuantized8Bit:
            return english ? "PNG Smart 8-bit RGBA (TinyPNG-grade)" : "PNG 智能 8-bit RGBA 量化（直降 60%+）"
        case .tiffLZW:
            return english ? "TIFF Lossless LZW (Journal Standard)" : "TIFF 无损 LZW 压缩（期刊原图通用）"
        case .pngLossless:
            return english ? "PNG 32-bit Lossless" : "PNG 32-bit 纯无损重编码"
        case .jpeg:
            return english ? "JPEG High Compatibility" : "JPEG 高兼容有损压缩"
        case .heic:
            return english ? "HEIC Hardware Accelerated" : "HEIC 硬件高压缩比（比 JPEG 小约 45%）"
        case .pdfFigure:
            return english ? "Single-Page 300 DPI Figure PDF" : "单页 300 DPI 期刊插图 PDF"
        }
    }
}

public enum AssetDimensionCap: Int, CaseIterable, Identifiable, Sendable {
    case original = 8192
    case px4096 = 4096
    case px2400 = 2400
    case px1600 = 1600

    public var id: Int { rawValue }

    public func label(english: Bool) -> String {
        switch self {
        case .original: return english ? "Original Dimensions (<= 8192 px)" : "保持原尺寸（上限 8192 px）"
        case .px4096: return "4096 px (4K)"
        case .px2400: return "2400 px (8 in @ 300 DPI)"
        case .px1600: return "1600 px"
        }
    }
}

public enum VellumArchiveFormat: String, CaseIterable, Identifiable, Sendable {
    case none
    case zip
    case tarGz
    case tarXz

    public var id: String { rawValue }

    public var fileSuffix: String {
        switch self {
        case .none: return ""
        case .zip: return "zip"
        case .tarGz: return "tar.gz"
        case .tarXz: return "tar.xz"
        }
    }

    public var allowedExtensions: Set<String> {
        switch self {
        case .none: return []
        case .zip: return ["zip"]
        case .tarGz: return ["gz", "tgz"]
        case .tarXz: return ["xz", "txz"]
        }
    }

    public var contentType: UTType {
        switch self {
        case .none: return .data
        case .zip: return .zip
        case .tarGz: return .gzip
        case .tarXz: return UTType(filenameExtension: "xz") ?? .archive
        }
    }

    public func label(english: Bool) -> String {
        switch self {
        case .none: return english ? "Single File" : "单文件直出"
        case .zip: return "ZIP (.zip)"
        case .tarGz: return "TAR.GZ (.tar.gz)"
        case .tarXz: return "TAR.XZ (.tar.xz)"
        }
    }
}

public struct ArchiveEntryItem: Sendable, Equatable {
    public let filename: String
    public let data: Data
    public let modificationTime: Date

    public init(filename: String, data: Data, modificationTime: Date = Date()) {
        self.filename = filename
        self.data = data
        self.modificationTime = modificationTime
    }
}

public struct CompressionArtifactResult: Sendable, Equatable {
    public let data: Data
    public let suggestedFilename: String
    public let allowedExtensions: Set<String>
    public let contentType: UTType
    public let originalBytes: Int64
    public let compressedBytes: Int64

    public init(
        data: Data,
        suggestedFilename: String,
        allowedExtensions: Set<String>,
        contentType: UTType,
        originalBytes: Int64,
        compressedBytes: Int64
    ) {
        self.data = data
        self.suggestedFilename = suggestedFilename
        self.allowedExtensions = allowedExtensions
        self.contentType = contentType
        self.originalBytes = originalBytes
        self.compressedBytes = compressedBytes
    }

    public var savedBytes: Int64 {
        originalBytes - compressedBytes
    }

    public var savedPercent: Double {
        guard originalBytes > 0 else { return 0 }
        return Double(originalBytes - compressedBytes) * 100.0 / Double(originalBytes)
    }
}

// MARK: - Unified SSOT Compression & Archive Engine

public enum VellumCompressionEngine {
    // MARK: 1. PDF Tiered Compression

    public static func compressPDF(
        data originalData: Data,
        tier: PDFCompressionTier,
        stripIdentifyingMetadata: Bool = false
    ) -> Data? {
        guard VellumFileSafety.isValidPDFData(originalData),
              let doc = PDFDocument(data: originalData),
              doc.pageCount > 0 else {
            return nil
        }

        if stripIdentifyingMetadata {
            doc.documentAttributes = [
                PDFDocumentAttribute.authorAttribute: "",
                PDFDocumentAttribute.creatorAttribute: "",
                PDFDocumentAttribute.titleAttribute: "",
                PDFDocumentAttribute.subjectAttribute: "",
                PDFDocumentAttribute.keywordsAttribute: [String](),
            ]
        }

        var candidates: [Data] = []
        if !stripIdentifyingMetadata {
            candidates.append(originalData)
        }

        if let reserialized = doc.dataRepresentation(), VellumFileSafety.isValidPDFData(reserialized) {
            candidates.append(reserialized)
        }

        if let dpi = tier.targetDPI {
            if let qData = writePDFWithQuartzFilter(document: doc, targetDPI: dpi, jpegQuality: tier.jpegQuality),
               VellumFileSafety.isValidPDFData(qData) {
                candidates.append(qData)
            }
            if tier == .review150DPI || tier == .compact96DPI,
               let screenData = writePDFWithOptions(
                   document: doc,
                   options: [
                       PDFDocumentWriteOption.saveImagesAsJPEGOption: true,
                       PDFDocumentWriteOption.optimizeImagesForScreenOption: true,
                   ]
               ),
               VellumFileSafety.isValidPDFData(screenData) {
                candidates.append(screenData)
            }
        }

        return candidates.min(by: { $0.count < $1.count })
    }

    private static func writePDFWithQuartzFilter(
        document: PDFDocument,
        targetDPI: Int,
        jpegQuality: Double
    ) -> Data? {
        let clampedDPI = max(72, min(600, targetDPI))
        let clampedQ = max(0.25, min(0.98, jpegQuality))
        let filterProps: [AnyHashable: Any] = [
            "Domains": ["Applications": true, "Printing": true],
            "FilterData": [
                "ColorSettings": [
                    "ImageSettings": [
                        "ImageCompression": "ImageJPEGCompress",
                        "Quality": clampedQ,
                        "ImageScaleSettings": [
                            "ImageResolution": clampedDPI,
                            "ImageScaleFactor": 0.0,
                            "ImageScaleInterpolate": 3,
                        ],
                    ],
                ],
            ],
            "FilterType": 1,
            "Name": "VellumCompress\(clampedDPI)DPI",
        ]
        var options: [PDFDocumentWriteOption: Any] = [
            PDFDocumentWriteOption.saveImagesAsJPEGOption: true,
        ]
        if let filter = QuartzFilter(properties: filterProps) {
            options[PDFDocumentWriteOption(rawValue: "QuartzFilter")] = filter
        }
        return writePDFWithOptions(document: document, options: options)
    }

    private static func writePDFWithOptions(
        document: PDFDocument,
        options: [PDFDocumentWriteOption: Any]
    ) -> Data? {
        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(".vellum-pdf-opt-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: tmpURL) }
        guard document.write(to: tmpURL, withOptions: options),
              let data = try? Data(contentsOf: tmpURL),
              VellumFileSafety.isValidPDFData(data) else {
            return nil
        }
        return data
    }

    // MARK: 2. Scientific Raster & PSD Figure Compression (PNG8 Quantizer, LZW-TIFF, HEIC, JPEG, PDF)

    public static func compressRasterOrPSDAsset(
        from url: URL,
        allowedRoot: URL? = nil,
        format: AssetCompressionFormat,
        dimensionCap: AssetDimensionCap = .original,
        quality: Double = 0.84
    ) throws -> Data? {
        let (safeURL, _) = try VellumFileSafety.validateDocumentURL(url, allowedRoot: allowedRoot)
        guard let cg = try ScientificAssetInspector.loadRasterCGImage(
            from: safeURL,
            allowedRoot: allowedRoot,
            maxPixelDimension: dimensionCap.rawValue
        ) else {
            return nil
        }
        let meta = try? ScientificAssetInspector.inspect(url: safeURL, allowedRoot: allowedRoot)
        let dpi = max(72.0, min(1200.0, meta?.dpiX ?? 300.0))
        let hasAlpha = meta?.hasAlpha ?? true
        return encodeCompressedCGImage(
            cg,
            format: format,
            dpi: dpi,
            quality: quality,
            hasAlpha: hasAlpha
        )
    }

    public static func encodeCompressedCGImage(
        _ cgImage: CGImage,
        format: AssetCompressionFormat,
        dpi: Double = 300.0,
        quality: Double = 0.84,
        hasAlpha: Bool = true
    ) -> Data? {
        guard cgImage.width > 0, cgImage.height > 0 else { return nil }
        let safeDPI = (dpi.isFinite && dpi >= 36.0) ? min(2400.0, dpi) : 300.0
        let safeQuality = (quality.isFinite) ? max(0.25, min(0.99, quality)) : 0.84

        switch format {
        case .pngQuantized8Bit:
            return IndexedPNG8Quantizer.encodeQuantizedPNG8(cgImage: cgImage, dpi: safeDPI)
                ?? encodeViaImageIO(cgImage: cgImage, utType: .png, dpi: safeDPI, properties: [:])

        case .pngLossless:
            return encodeViaImageIO(cgImage: cgImage, utType: .png, dpi: safeDPI, properties: [:])

        case .tiffLZW:
            let tiffDict: [CFString: Any] = [
                kCGImagePropertyTIFFCompression: 5, // 5 = LZW lossless
                kCGImagePropertyTIFFXResolution: safeDPI,
                kCGImagePropertyTIFFYResolution: safeDPI,
                kCGImagePropertyTIFFResolutionUnit: 2, // inches
            ]
            return encodeViaImageIO(
                cgImage: cgImage,
                utType: .tiff,
                dpi: safeDPI,
                properties: [kCGImagePropertyTIFFDictionary: tiffDict]
            )

        case .jpeg:
            let opaqueImage = hasAlpha ? flattenOntoWhite(cgImage) : cgImage
            return encodeViaImageIO(
                cgImage: opaqueImage ?? cgImage,
                utType: .jpeg,
                dpi: safeDPI,
                properties: [kCGImageDestinationLossyCompressionQuality: safeQuality]
            )

        case .heic:
            return encodeViaImageIO(
                cgImage: cgImage,
                utType: .heic,
                dpi: safeDPI,
                properties: [kCGImageDestinationLossyCompressionQuality: safeQuality]
            ) ?? encodeViaImageIO(
                cgImage: flattenOntoWhite(cgImage) ?? cgImage,
                utType: .jpeg,
                dpi: safeDPI,
                properties: [kCGImageDestinationLossyCompressionQuality: safeQuality]
            )

        case .pdfFigure:
            let ptW = max(18.0, CGFloat(cgImage.width) * 72.0 / CGFloat(safeDPI))
            let ptH = max(18.0, CGFloat(cgImage.height) * 72.0 / CGFloat(safeDPI))
            var mediaBox = CGRect(x: 0, y: 0, width: ptW, height: ptH)
            let pdfOut = NSMutableData()
            guard let consumer = CGDataConsumer(data: pdfOut as CFMutableData),
                  let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
                return nil
            }
            ctx.beginPDFPage(nil)
            ctx.interpolationQuality = .high
            ctx.draw(cgImage, in: mediaBox)
            ctx.endPDFPage()
            ctx.closePDF()
            let data = pdfOut as Data
            return VellumFileSafety.isValidPDFData(data) ? data : nil
        }
    }

    private static func encodeViaImageIO(
        cgImage: CGImage,
        utType: UTType,
        dpi: Double,
        properties extraProps: [CFString: Any]
    ) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            out as CFMutableData,
            utType.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        var props: [CFString: Any] = [
            kCGImagePropertyDPIWidth: dpi,
            kCGImagePropertyDPIHeight: dpi,
        ]
        for (k, v) in extraProps { props[k] = v }
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    private static func flattenOntoWhite(_ image: CGImage) -> CGImage? {
        let w = image.width
        let h = image.height
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: w,
                  height: h,
                  bitsPerComponent: 8,
                  bytesPerRow: w * 4,
                  space: srgb,
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
              ) else {
            return nil
        }
        ctx.setFillColor(CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    // MARK: 3. SVG Lossless Vector Minifier

    private static let svgCommentRegex = try? NSRegularExpression(pattern: #"(?s)<!--.*?-->"#)
    private static let svgMetadataRegex = try? NSRegularExpression(pattern: #"(?is)<metadata\b[^>]*>.*?</metadata>"#)
    private static let svgEditorTagRegex = try? NSRegularExpression(pattern: #"(?is)<(?:sodipodi:namedview|inkscape:perspective)\b[^>]*(?:/>|>.*?</(?:sodipodi:namedview|inkscape:perspective)>)"#)
    private static let svgEditorAttrRegex = try? NSRegularExpression(pattern: #"\s+(?:inkscape|sodipodi):[a-zA-Z0-9_-]+\s*=\s*(?:\"[^\"]*\"|'[^']*')"#)
    private static let svgInterTagSpaceRegex = try? NSRegularExpression(pattern: #">\s+<"#)
    private static let svgGeomAttrRegex = try? NSRegularExpression(
        pattern: #"(\b(?:d|points|viewBox|transform|x|y|x1|y1|x2|y2|cx|cy|r|rx|ry|width|height|stroke-width)\s*=\s*\")([^\"]+)(\")"#
    )
    private static let svgLongFloatRegex = try? NSRegularExpression(pattern: #"(-?\d+\.\d{2,})"#)

    public static func minifySVG(_ rawSVG: String, coordinateDecimals: Int = 2) -> String {
        let clampedDecimals = max(1, min(5, coordinateDecimals))
        var s = rawSVG
        for regex in [svgCommentRegex, svgMetadataRegex, svgEditorTagRegex, svgEditorAttrRegex].compactMap({ $0 }) {
            let range = NSRange(s.startIndex..., in: s)
            s = regex.stringByReplacingMatches(in: s, range: range, withTemplate: "")
        }
        if let spaceRe = svgInterTagSpaceRegex {
            s = spaceRe.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "><")
        }
        if let attrRe = svgGeomAttrRegex, let floatRe = svgLongFloatRegex {
            let ns = s as NSString
            let matches = attrRe.matches(in: s, range: NSRange(location: 0, length: ns.length))
            if !matches.isEmpty {
                let mutable = NSMutableString(string: s)
                let scale = pow(10.0, Double(clampedDecimals))
                for m in matches.reversed() {
                    let valRange = m.range(at: 2)
                    let valStr = mutable.substring(with: valRange) as NSString
                    let fMatches = floatRe.matches(in: valStr as String, range: NSRange(location: 0, length: valStr.length))
                    guard !fMatches.isEmpty else { continue }
                    let subMut = NSMutableString(string: valStr)
                    for fm in fMatches.reversed() {
                        let tok = subMut.substring(with: fm.range)
                        if let v = Double(tok), v.isFinite {
                            let rounded = (v * scale).rounded() / scale
                            var formatted = String(format: "%.\(clampedDecimals)f", rounded)
                            while formatted.contains(".") && (formatted.hasSuffix("0") || formatted.hasSuffix(".")) {
                                let last = formatted.removeLast()
                                if last == "." { break }
                            }
                            if formatted == "-0" { formatted = "0" }
                            if formatted.count < tok.count {
                                subMut.replaceCharacters(in: fm.range, with: formatted)
                            }
                        }
                    }
                    mutable.replaceCharacters(in: valRange, with: subMut as String)
                }
                s = mutable as String
            }
        }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.localizedCaseInsensitiveContains("<svg"),
              trimmed.utf8.count <= rawSVG.utf8.count else {
            return rawSVG
        }
        return trimmed
    }

    // MARK: 4. Pure In-Process Archive Packager (.zip, .tar.gz, .tar.xz)

    /// Fail-closed entry filename sanitizer preventing Zip-Slip (`..`, leading `/`, control bytes) and deduplicating collisions.
    public static func sanitizeArchiveEntryName(_ rawName: String, usedNames: inout Set<String>) -> String {
        let lastComp = (rawName as NSString).lastPathComponent
        let cleanedScalars = lastComp.unicodeScalars.filter { scalar in
            scalar.value >= 0x20 && scalar != "/" && scalar != "\\" && scalar != ":"
        }
        var base = String(String.UnicodeScalarView(cleanedScalars))
            .replacingOccurrences(of: "..", with: "_")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        if base.isEmpty { base = "document.bin" }

        var candidate = base
        var counter = 2
        while !usedNames.insert(candidate.lowercased()).inserted {
            let ext = (base as NSString).pathExtension
            let stem = (base as NSString).deletingPathExtension
            candidate = ext.isEmpty ? "\(stem)-\(counter)" : "\(stem)-\(counter).\(ext)"
            counter += 1
        }
        return candidate
    }

    public static func buildArchive(
        entries rawEntries: [ArchiveEntryItem],
        format: VellumArchiveFormat
    ) -> Data? {
        guard !rawEntries.isEmpty else { return nil }
        var used: Set<String> = []
        let cleanEntries: [ArchiveEntryItem] = rawEntries.map { item in
            ArchiveEntryItem(
                filename: sanitizeArchiveEntryName(item.filename, usedNames: &used),
                data: item.data,
                modificationTime: item.modificationTime
            )
        }

        switch format {
        case .none:
            return cleanEntries.first?.data
        case .zip:
            return PureArchiveCodec.buildZIP(entries: cleanEntries)
        case .tarGz:
            guard let tar = PureArchiveCodec.buildUSTAR(entries: cleanEntries) else { return nil }
            return PureArchiveCodec.encodeGZIP(tar)
        case .tarXz:
            guard let tar = PureArchiveCodec.buildUSTAR(entries: cleanEntries) else { return nil }
            return PureArchiveCodec.encodeBuffer(tar, algorithm: COMPRESSION_LZMA)
        }
    }
}

// MARK: - Pure Swift 256-Color RGBA Median-Cut PNG8 Quantizer

private enum IndexedPNG8Quantizer {
    private struct ColorBox {
        var colors: [(r: Int, g: Int, b: Int, a: Int, count: Int)]

        var totalWeight: Int {
            colors.reduce(0) { $0 + $1.count }
        }

        func channelSpan() -> (axis: Int, span: Int) {
            guard let first = colors.first else { return (0, 0) }
            var minR = first.r, maxR = first.r
            var minG = first.g, maxG = first.g
            var minB = first.b, maxB = first.b
            var minA = first.a, maxA = first.a
            for c in colors {
                if c.r < minR { minR = c.r }; if c.r > maxR { maxR = c.r }
                if c.g < minG { minG = c.g }; if c.g > maxG { maxG = c.g }
                if c.b < minB { minB = c.b }; if c.b > maxB { maxB = c.b }
                if c.a < minA { minA = c.a }; if c.a > maxA { maxA = c.a }
            }
            let spans = [(0, maxR - minR), (1, maxG - minG), (2, maxB - minB), (3, maxA - minA)]
            return spans.max(by: { $0.1 < $1.1 }) ?? (0, 0)
        }

        func centroid() -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
            var sumR = 0, sumG = 0, sumB = 0, sumA = 0, total = 0
            for c in colors {
                sumR += c.r * c.count
                sumG += c.g * c.count
                sumB += c.b * c.count
                sumA += c.a * c.count
                total += c.count
            }
            guard total > 0 else { return (0, 0, 0, 255) }
            return (
                UInt8(min(255, max(0, (sumR + total / 2) / total))),
                UInt8(min(255, max(0, (sumG + total / 2) / total))),
                UInt8(min(255, max(0, (sumB + total / 2) / total))),
                UInt8(min(255, max(0, (sumA + total / 2) / total)))
            )
        }
    }

    static func encodeQuantizedPNG8(cgImage: CGImage, dpi: Double) -> Data? {
        let w = cgImage.width
        let h = cgImage.height
        let pixelCount = w * h
        guard w > 0, h > 0, pixelCount <= 67_108_864 else { return nil }

        // Extract non-premultiplied 8-bit sRGB RGBA pixels via straight-alpha unpremultiply from premultiplied buffer.
        var premul = [UInt8](repeating: 0, count: pixelCount * 4)
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: &premul,
                  width: w,
                  height: h,
                  bitsPerComponent: 8,
                  bytesPerRow: w * 4,
                  space: srgb,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
              ) else {
            return nil
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        // Unpremultiply & build 16-bit packed histogram (4 bits R, 4 bits G, 4 bits B, 4 bits A -> 65,536 buckets).
        var histCounts = [Int](repeating: 0, count: 65_536)
        var histR = [Int](repeating: 0, count: 65_536)
        var histG = [Int](repeating: 0, count: 65_536)
        var histB = [Int](repeating: 0, count: 65_536)
        var histA = [Int](repeating: 0, count: 65_536)
        var hasNonOpaque = false

        for i in 0..<pixelCount {
            let o = i * 4
            let a = Int(premul[o + 3])
            let r: Int
            let g: Int
            let b: Int
            if a == 0 {
                r = 0; g = 0; b = 0
                hasNonOpaque = true
            } else if a == 255 {
                r = Int(premul[o])
                g = Int(premul[o + 1])
                b = Int(premul[o + 2])
            } else {
                hasNonOpaque = true
                r = min(255, (Int(premul[o]) * 255 + a / 2) / a)
                g = min(255, (Int(premul[o + 1]) * 255 + a / 2) / a)
                b = min(255, (Int(premul[o + 2]) * 255 + a / 2) / a)
                premul[o] = UInt8(r)
                premul[o + 1] = UInt8(g)
                premul[o + 2] = UInt8(b)
            }
            let bucket = ((r >> 4) << 12) | ((g >> 4) << 8) | ((b >> 4) << 4) | (a >> 4)
            histCounts[bucket] += 1
            histR[bucket] += r
            histG[bucket] += g
            histB[bucket] += b
            histA[bucket] += a
        }

        var distinctColors: [(r: Int, g: Int, b: Int, a: Int, count: Int)] = []
        distinctColors.reserveCapacity(4096)
        for b in 0..<65_536 where histCounts[b] > 0 {
            let cnt = histCounts[b]
            distinctColors.append((
                r: (histR[b] + cnt / 2) / cnt,
                g: (histG[b] + cnt / 2) / cnt,
                b: (histB[b] + cnt / 2) / cnt,
                a: (histA[b] + cnt / 2) / cnt,
                count: cnt
            ))
        }
        guard !distinctColors.isEmpty else { return nil }

        // Median-cut split up to 256 palette entries.
        var boxes: [ColorBox] = [ColorBox(colors: distinctColors)]
        while boxes.count < 256 {
            var bestIdx = -1
            var bestScore = 0
            for (idx, box) in boxes.enumerated() where box.colors.count > 1 {
                let span = box.channelSpan().span
                if span > 0 {
                    let score = span * Int( Double(box.totalWeight).squareRoot() ) + span
                    if score > bestScore {
                        bestScore = score
                        bestIdx = idx
                    }
                }
            }
            guard bestIdx >= 0 else { break }
            var target = boxes.remove(at: bestIdx)
            let axis = target.channelSpan().axis
            target.colors.sort { lhs, rhs in
                switch axis {
                case 0: return lhs.r < rhs.r
                case 1: return lhs.g < rhs.g
                case 2: return lhs.b < rhs.b
                default: return lhs.a < rhs.a
                }
            }
            let halfWeight = target.totalWeight / 2
            var acc = 0
            var splitPos = 1
            for i in 0..<(target.colors.count - 1) {
                acc += target.colors[i].count
                splitPos = i + 1
                if acc >= halfWeight { break }
            }
            boxes.append(ColorBox(colors: Array(target.colors[0..<splitPos])))
            boxes.append(ColorBox(colors: Array(target.colors[splitPos..<target.colors.count])))
        }

        let palette = boxes.map { $0.centroid() }
        let palCount = palette.count

        // Fast 65,536-entry LUT mapping each 4-4-4-4 RGBA bucket to its nearest Euclidean palette entry.
        var bucketLUT = [UInt8](repeating: 0, count: 65_536)
        for b in 0..<65_536 where histCounts[b] > 0 {
            let cnt = histCounts[b]
            let cr = (histR[b] + cnt / 2) / cnt
            let cg = (histG[b] + cnt / 2) / cnt
            let cb = (histB[b] + cnt / 2) / cnt
            let ca = (histA[b] + cnt / 2) / cnt
            var bestIdx = 0
            var bestDist = Int.max
            for pIdx in 0..<palCount {
                let p = palette[pIdx]
                let dr = cr - Int(p.r)
                let dg = cg - Int(p.g)
                let db = cb - Int(p.b)
                let da = (ca - Int(p.a)) * 2
                let d = dr * dr + dg * dg + db * db + da * da
                if d < bestDist {
                    bestDist = d
                    bestIdx = pIdx
                    if d == 0 { break }
                }
            }
            bucketLUT[b] = UInt8(bestIdx)
        }

        // Build PNG scanlines using PNG filter type 0 (None) or 2 (Up) — adaptive per row for high RLE/Deflate ratio!
        let rowStride = w + 1
        var rawScanlines = [UInt8](repeating: 0, count: h * rowStride)
        var prevRow = [UInt8](repeating: 0, count: w)
        var currRow = [UInt8](repeating: 0, count: w)

        for y in 0..<h {
            let rowPixelBase = y * w * 4
            for x in 0..<w {
                let o = rowPixelBase + x * 4
                let a = Int(premul[o + 3])
                let r = a == 0 ? 0 : Int(premul[o])
                let g = a == 0 ? 0 : Int(premul[o + 1])
                let b = a == 0 ? 0 : Int(premul[o + 2])
                let bucket = ((r >> 4) << 12) | ((g >> 4) << 8) | ((b >> 4) << 4) | (a >> 4)
                currRow[x] = bucketLUT[bucket]
            }

            // Heuristic: compare repeated/zero runs between Filter 0 (None) and Filter 2 (Up).
            var zeroCountUp = 0
            for x in 0..<w where currRow[x] == prevRow[x] { zeroCountUp += 1 }
            let outBase = y * rowStride
            if y > 0 && zeroCountUp > w / 2 {
                rawScanlines[outBase] = 2 // Filter: Up
                for x in 0..<w {
                    rawScanlines[outBase + 1 + x] = currRow[x] &- prevRow[x]
                }
            } else {
                rawScanlines[outBase] = 0 // Filter: None
                for x in 0..<w {
                    rawScanlines[outBase + 1 + x] = currRow[x]
                }
            }
            swap(&prevRow, &currRow)
        }

        let scanlineData = Data(rawScanlines)
        guard let zlibStream = PureArchiveCodec.encodeRFC1950Zlib(scanlineData) else { return nil }

        // Assemble PNG chunks: Signature + IHDR + pHYs + PLTE + (optional tRNS) + IDAT + IEND
        var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

        func appendChunk(_ type: [UInt8], payload: Data) {
            var lenBE = UInt32(payload.count).bigEndian
            withUnsafeBytes(of: &lenBE) { png.append(contentsOf: $0) }
            png.append(contentsOf: type)
            png.append(payload)
            var crcInput = Data(type)
            crcInput.append(payload)
            var crcBE = PureArchiveCodec.crc32(crcInput).bigEndian
            withUnsafeBytes(of: &crcBE) { png.append(contentsOf: $0) }
        }

        var ihdr = Data()
        var wBE = UInt32(w).bigEndian
        var hBE = UInt32(h).bigEndian
        withUnsafeBytes(of: &wBE) { ihdr.append(contentsOf: $0) }
        withUnsafeBytes(of: &hBE) { ihdr.append(contentsOf: $0) }
        ihdr.append(contentsOf: [8, 3, 0, 0, 0]) // 8-bit indexed color
        appendChunk([0x49, 0x48, 0x44, 0x52], payload: ihdr)

        let ppm = UInt32(max(1, Int((dpi / 0.0254).rounded())))
        var phys = Data()
        var ppmBE = ppm.bigEndian
        withUnsafeBytes(of: &ppmBE) { phys.append(contentsOf: $0) }
        withUnsafeBytes(of: &ppmBE) { phys.append(contentsOf: $0) }
        phys.append(1)
        appendChunk([0x70, 0x48, 0x59, 0x73], payload: phys)

        var plte = Data(capacity: palCount * 3)
        for p in palette {
            plte.append(p.r)
            plte.append(p.g)
            plte.append(p.b)
        }
        appendChunk([0x50, 0x4C, 0x54, 0x45], payload: plte)

        if hasNonOpaque || palette.contains(where: { $0.a < 255 }) {
            var trns = Data(capacity: palCount)
            for p in palette { trns.append(p.a) }
            appendChunk([0x74, 0x52, 0x4E, 0x53], payload: trns)
        }

        appendChunk([0x49, 0x44, 0x41, 0x54], payload: zlibStream)
        appendChunk([0x49, 0x45, 0x4E, 0x44], payload: Data())
        return png
    }
}

// MARK: - Pure In-Process PKZIP, POSIX USTAR, RFC 1950 Zlib, RFC 1952 GZIP & XZ Codec

enum PureArchiveCodec {
    private static let crc32Table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 {
            c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
        }
        return c
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        data.withUnsafeBytes { buf in
            guard let ptr = buf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            for i in 0..<buf.count {
                let idx = Int((crc ^ UInt32(ptr[i])) & 0xFF)
                crc = crc32Table[idx] ^ (crc >> 8)
            }
        }
        return crc ^ 0xFFFF_FFFF
    }

    static func adler32(_ data: Data) -> UInt32 {
        let mod: UInt32 = 65_521
        var s1: UInt32 = 1
        var s2: UInt32 = 0
        data.withUnsafeBytes { buf in
            guard let ptr = buf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            var i = 0
            let n = buf.count
            while i < n {
                let chunkEnd = min(n, i + 5552)
                while i < chunkEnd {
                    s1 &+= UInt32(ptr[i])
                    s2 &+= s1
                    i += 1
                }
                s1 %= mod
                s2 %= mod
            }
        }
        return (s2 << 16) | s1
    }

    /// Raw buffer compression via Apple's native `<Compression>` framework (`COMPRESSION_ZLIB` = raw RFC 1951 Deflate, `COMPRESSION_LZMA` = XZ stream).
    static func encodeBuffer(_ input: Data, algorithm: compression_algorithm) -> Data? {
        if input.isEmpty && algorithm == COMPRESSION_ZLIB {
            // Valid empty RFC 1951 Deflate block (`0x03, 0x00`)
            return Data([0x03, 0x00])
        }
        let dstCap = max(4096, input.count + (input.count / 8) + 1024)
        var dst = Data(count: dstCap)
        let written: Int = input.withUnsafeBytes { srcBuf in
            dst.withUnsafeMutableBytes { dstBuf in
                guard let srcPtr = srcBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                      let dstPtr = dstBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                    return 0
                }
                return compression_encode_buffer(dstPtr, dstCap, srcPtr, srcBuf.count, nil, algorithm)
            }
        }
        guard written > 0 else { return nil }
        dst.count = written
        return dst
    }

    static func encodeRFC1950Zlib(_ input: Data) -> Data? {
        guard let rawDeflate = encodeBuffer(input, algorithm: COMPRESSION_ZLIB) else { return nil }
        var out = Data(capacity: rawDeflate.count + 6)
        out.append(contentsOf: [0x78, 0x9C]) // Standard Zlib header (32K window, default level)
        out.append(rawDeflate)
        var adlerBE = adler32(input).bigEndian
        withUnsafeBytes(of: &adlerBE) { out.append(contentsOf: $0) }
        return out
    }

    static func encodeGZIP(_ input: Data) -> Data? {
        guard let rawDeflate = encodeBuffer(input, algorithm: COMPRESSION_ZLIB) else { return nil }
        var out = Data(capacity: rawDeflate.count + 18)
        // RFC 1952 10-byte GZIP header: ID1=0x1f, ID2=0x8b, CM=8 (Deflate), FLG=0, MTIME=0 (4B), XFL=0, OS=3 (Unix)
        out.append(contentsOf: [0x1F, 0x8B, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03])
        out.append(rawDeflate)
        var crcLE = crc32(input).littleEndian
        var lenLE = UInt32(truncatingIfNeeded: input.count).littleEndian
        withUnsafeBytes(of: &crcLE) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &lenLE) { out.append(contentsOf: $0) }
        return out
    }

    private static func dosDateTime(for date: Date) -> (time: UInt16, date: UInt16) {
        let cal = Calendar(identifier: .gregorian)
        let comps = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max(1980, min(2107, comps.year ?? 2026)) - 1980
        let month = max(1, min(12, comps.month ?? 1))
        let day = max(1, min(31, comps.day ?? 1))
        let hour = max(0, min(23, comps.hour ?? 0))
        let minute = max(0, min(59, comps.minute ?? 0))
        let second = max(0, min(59, comps.second ?? 0)) / 2
        let dosTime = UInt16((hour << 11) | (minute << 5) | second)
        let dosDate = UInt16((year << 9) | (month << 5) | day)
        return (dosTime, dosDate)
    }

    static func buildZIP(entries: [ArchiveEntryItem]) -> Data? {
        guard entries.count <= 65_535 else { return nil }
        var out = Data()
        var centralDir = Data()

        func appendLE16(_ v: UInt16, to buf: inout Data) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { buf.append(contentsOf: $0) }
        }
        func appendLE32(_ v: UInt32, to buf: inout Data) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { buf.append(contentsOf: $0) }
        }

        for entry in entries {
            guard entry.data.count <= Int(UInt32.max) - 1024,
                  out.count <= Int(UInt32.max) - entry.data.count - 1024 else {
                return nil
            }
            let nameBytes = Data(entry.filename.utf8)
            let crc = crc32(entry.data)
            let deflated = encodeBuffer(entry.data, algorithm: COMPRESSION_ZLIB)
            let useDeflate = deflated != nil && deflated!.count < entry.data.count
            let method: UInt16 = useDeflate ? 8 : 0
            let payload = useDeflate ? deflated! : entry.data
            let (dosTime, dosDate) = dosDateTime(for: entry.modificationTime)
            let localOffset = UInt32(out.count)

            // Local file header (0x04034b50)
            appendLE32(0x0403_4B50, to: &out)
            appendLE16(20, to: &out)       // Version needed (2.0)
            appendLE16(0x0800, to: &out)   // Bit 11 = UTF-8 filename
            appendLE16(method, to: &out)
            appendLE16(dosTime, to: &out)
            appendLE16(dosDate, to: &out)
            appendLE32(crc, to: &out)
            appendLE32(UInt32(payload.count), to: &out)
            appendLE32(UInt32(entry.data.count), to: &out)
            appendLE16(UInt16(nameBytes.count), to: &out)
            appendLE16(0, to: &out)
            out.append(nameBytes)
            out.append(payload)

            // Central directory file header (0x02014b50)
            appendLE32(0x0201_4B50, to: &centralDir)
            appendLE16(0x0314, to: &centralDir) // Made by Unix (3), version 2.0 (20)
            appendLE16(20, to: &centralDir)
            appendLE16(0x0800, to: &centralDir)
            appendLE16(method, to: &centralDir)
            appendLE16(dosTime, to: &centralDir)
            appendLE16(dosDate, to: &centralDir)
            appendLE32(crc, to: &centralDir)
            appendLE32(UInt32(payload.count), to: &centralDir)
            appendLE32(UInt32(entry.data.count), to: &centralDir)
            appendLE16(UInt16(nameBytes.count), to: &centralDir)
            appendLE16(0, to: &centralDir) // Extra len
            appendLE16(0, to: &centralDir) // Comment len
            appendLE16(0, to: &centralDir) // Disk start
            appendLE16(0, to: &centralDir) // Internal attrs
            appendLE32(0o100644 << 16, to: &centralDir) // Unix -rw-r--r--
            appendLE32(localOffset, to: &centralDir)
            centralDir.append(nameBytes)
        }

        let cdOffset = UInt32(out.count)
        let cdSize = UInt32(centralDir.count)
        out.append(centralDir)

        // End of central directory record (0x06054b50)
        appendLE32(0x0605_4B50, to: &out)
        appendLE16(0, to: &out)
        appendLE16(0, to: &out)
        appendLE16(UInt16(entries.count), to: &out)
        appendLE16(UInt16(entries.count), to: &out)
        appendLE32(cdSize, to: &out)
        appendLE32(cdOffset, to: &out)
        appendLE16(0, to: &out)
        return out
    }

    static func buildUSTAR(entries: [ArchiveEntryItem]) -> Data? {
        var out = Data()

        func writeOctal(_ value: Int64, width: Int, into header: inout [UInt8], offset: Int) {
            let digits = width - 1
            let str = String(max(0, value), radix: 8)
            let padded = String(repeating: "0", count: max(0, digits - str.count)) + str.suffix(digits)
            let bytes = Array(padded.utf8)
            for i in 0..<min(digits, bytes.count) {
                header[offset + i] = bytes[i]
            }
            header[offset + digits] = 0
        }

        for entry in entries {
            var header = [UInt8](repeating: 0, count: 512)
            let nameUTF8 = Array(entry.filename.utf8.prefix(100))
            for i in 0..<nameUTF8.count { header[i] = nameUTF8[i] }

            writeOctal(0o000644, width: 8, into: &header, offset: 100) // mode
            writeOctal(0, width: 8, into: &header, offset: 108)        // uid
            writeOctal(0, width: 8, into: &header, offset: 116)        // gid
            writeOctal(Int64(entry.data.count), width: 12, into: &header, offset: 124) // size
            writeOctal(Int64(max(0, entry.modificationTime.timeIntervalSince1970)), width: 12, into: &header, offset: 136) // mtime

            // Checksum field (148..<156) filled with ASCII spaces during checksum calculation
            for i in 148..<156 { header[i] = 0x20 }
            header[156] = 0x30 // '0' regular file

            let ustarMagic = Array("ustar".utf8)
            for i in 0..<ustarMagic.count { header[257 + i] = ustarMagic[i] }
            header[263] = 0x30
            header[264] = 0x30

            let sum = header.reduce(0) { $0 + Int64($1) }
            writeOctal(sum, width: 7, into: &header, offset: 148)
            header[155] = 0x20

            out.append(contentsOf: header)
            out.append(entry.data)
            let rem = entry.data.count % 512
            if rem != 0 {
                out.append(Data(repeating: 0, count: 512 - rem))
            }
        }

        // Two 512-byte zero EOF blocks per POSIX tar specification
        out.append(Data(repeating: 0, count: 1024))
        return out
    }
}
