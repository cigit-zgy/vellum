import CoreGraphics
import Foundation
import ImageIO

/// Pure viewport fit-scale and zoom clamping algebra for scientific graphic assets (PSD / SVG / TIFF / PNG).
public enum ScientificAssetViewportGeometry {
    public static let minZoom: CGFloat = 0.05
    public static let maxZoom: CGFloat = 16.0

    public static func clampedZoom(_ raw: CGFloat) -> CGFloat {
        guard raw.isFinite, raw > 0 else { return 1.0 }
        return min(maxZoom, max(minZoom, raw))
    }

    /// Computes the scale factor that fits `imageSize` inside `viewportSize` with `padding` on each side.
    /// Never upscales small assets above `1.0` so 1:1 pixel fidelity is preserved by default.
    public static func fitScale(
        imageSize: CGSize,
        viewportSize: CGSize,
        padding: CGFloat = 48
    ) -> CGFloat {
        guard imageSize.width.isFinite, imageSize.height.isFinite,
              viewportSize.width.isFinite, viewportSize.height.isFinite,
              imageSize.width > 0, imageSize.height > 0 else {
            return 1.0
        }
        let availW = max(64, viewportSize.width - padding * 2)
        let availH = max(64, viewportSize.height - padding * 2)
        let ratio = min(availW / imageSize.width, availH / imageSize.height)
        return clampedZoom(min(1.0, ratio))
    }

    public static func displaySize(imageSize: CGSize, scale: CGFloat) -> CGSize {
        let s = clampedZoom(scale)
        let w = (imageSize.width.isFinite && imageSize.width > 0) ? max(32, imageSize.width * s) : 64
        let h = (imageSize.height.isFinite && imageSize.height > 0) ? max(32, imageSize.height * s) : 64
        return CGSize(width: w, height: h)
    }
}

/// Fail-closed binary parser for Adobe Photoshop (`.psd` `8BPS` v1) headers, `8BIM` resources,
/// and Layer Info signed layer-count transparency semantics.
public struct PSDHeaderInfo: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public let channels: Int
    public let bitDepth: Int
    public let colorModeCode: UInt16
    public let dpiX: Double?
    public let dpiY: Double?
    public let hasNamedAlphaChannels: Bool
    public let layerSectionLength: Int
    public let signedLayerCount: Int16?
    public let imageDataOffset: Int?
    public let iccProfileData: Data?

    public var baseChannelCount: Int {
        switch colorModeCode {
        case 0, 1, 2, 8: return 1
        case 3, 9: return 3
        case 4: return 4
        default: return max(1, channels)
        }
    }

    public var colorModelName: String {
        switch colorModeCode {
        case 0: return "Bitmap"
        case 1: return "Gray"
        case 2: return "Indexed"
        case 3: return "RGB"
        case 4: return "CMYK"
        case 7: return "Multichannel"
        case 8: return "Duotone"
        case 9: return "Lab"
        default: return "PSD(\(colorModeCode))"
        }
    }

    /// Adobe Photoshop File Format Specification (Layer Info -> Layer count):
    /// - When `layerCount < 0`, the first extra channel in the merged composite IS true document transparency.
    /// - When `layerCount >= 0`, the merged composite is opaque and extra channels are saved selections / spot masks.
    /// - For flattened PSDs (`layerSectionLength == 0`), extra channels are transparency unless named alpha channels exist.
    public var compositeHasTransparency: Bool {
        guard channels > baseChannelCount else { return false }
        if layerSectionLength > 0, let count = signedLayerCount {
            return count < 0
        }
        return !hasNamedAlphaChannels
    }

    /// True when the PSD contains extra selection/mask/spot channels on an opaque merged composite.
    /// macOS ImageIO erroneously premultiplies the first extra channel as alpha in this case, erasing the subject.
    public var hasOpaqueCompositeWithExtraChannels: Bool {
        channels > baseChannelCount && !compositeHasTransparency
    }

    public var hasAlpha: Bool {
        compositeHasTransparency
    }

    public static func parse(from data: Data) -> PSDHeaderInfo? {
        // Adobe PSD v1 header is 26 bytes: "8BPS" (4) + version=1 (2) + reserved (6) + channels (2) + height (4) + width (4) + depth (2) + mode (2)
        guard data.count >= 26 else { return nil }
        guard data[0] == 0x38, data[1] == 0x42, data[2] == 0x50, data[3] == 0x53 else { return nil }

        func readU16(_ offset: Int) -> UInt16 {
            (UInt16(data[offset]) << 8) | UInt16(data[offset + 1])
        }
        func readU32(_ offset: Int) -> UInt32 {
            (UInt32(data[offset]) << 24)
                | (UInt32(data[offset + 1]) << 16)
                | (UInt32(data[offset + 2]) << 8)
                | UInt32(data[offset + 3])
        }

        let version = readU16(4)
        guard version == 1 else { return nil }
        let channels = Int(readU16(12))
        let height = Int(readU32(14))
        let width = Int(readU32(18))
        let depth = Int(readU16(22))
        let colorMode = readU16(24)
        guard width > 0, height > 0, channels > 0, depth > 0 else { return nil }

        var dpiX: Double?
        var dpiY: Double?
        var hasNamedAlpha = false
        var iccData: Data?
        var layerSectionLen = 0
        var signedLayerCount: Int16?
        var imageDataOffset: Int?

        if data.count >= 30 {
            let colorDataLen = Int(readU32(26))
            let resLenOffset = 30 + colorDataLen
            if colorDataLen >= 0, resLenOffset + 4 <= data.count {
                let resSectionLen = Int(readU32(resLenOffset))
                let resStart = resLenOffset + 4
                let resEnd = min(data.count, resStart + max(0, resSectionLen))
                var cursor = resStart
                while cursor + 12 <= resEnd {
                    let is8BIM = data[cursor] == 0x38 && data[cursor + 1] == 0x42 && data[cursor + 2] == 0x49 && data[cursor + 3] == 0x4D
                    guard is8BIM else { break }
                    let resourceID = readU16(cursor + 4)
                    let nameLen = Int(data[cursor + 6])
                    let paddedNameBytes = (1 + nameLen) + (((1 + nameLen) % 2 == 0) ? 0 : 1)
                    let sizeOffset = cursor + 6 + paddedNameBytes
                    guard sizeOffset + 4 <= resEnd else { break }
                    let blockSize = Int(readU32(sizeOffset))
                    let payloadStart = sizeOffset + 4
                    guard blockSize >= 0, payloadStart + blockSize <= resEnd else { break }

                    switch resourceID {
                    case 0x03ED where blockSize >= 16:
                        let hFixed = Double(readU32(payloadStart)) / 65536.0
                        let hUnit = readU16(payloadStart + 4)
                        let vFixed = Double(readU32(payloadStart + 8)) / 65536.0
                        let vUnit = readU16(payloadStart + 12)
                        let hDPI = (hUnit == 2) ? (hFixed * 2.54) : hFixed
                        let vDPI = (vUnit == 2) ? (vFixed * 2.54) : vFixed
                        if hDPI > 0, hDPI.isFinite { dpiX = hDPI }
                        if vDPI > 0, vDPI.isFinite { dpiY = vDPI }
                    case 0x03EE, 0x0415, 0x041D:
                        if blockSize > 0 { hasNamedAlpha = true }
                    case 0x040F where blockSize > 0 && blockSize <= 4_194_304:
                        iccData = data.subdata(in: payloadStart..<(payloadStart + blockSize))
                    default:
                        break
                    }
                    let paddedPayload = blockSize + (blockSize % 2)
                    cursor = payloadStart + paddedPayload
                }

                let layerLenOffset = resStart + max(0, resSectionLen)
                if layerLenOffset + 4 <= data.count {
                    layerSectionLen = Int(readU32(layerLenOffset))
                    let layerBodyStart = layerLenOffset + 4
                    if layerSectionLen >= 6, layerBodyStart + 6 <= data.count {
                        let layerInfoLen = Int(readU32(layerBodyStart))
                        if layerInfoLen >= 2 {
                            signedLayerCount = Int16(bitPattern: readU16(layerBodyStart + 4))
                        }
                    }
                    let candidateImgOffset = layerBodyStart + max(0, layerSectionLen)
                    if candidateImgOffset + 2 <= data.count {
                        imageDataOffset = candidateImgOffset
                    }
                }
            }
        }

        return PSDHeaderInfo(
            width: width,
            height: height,
            channels: channels,
            bitDepth: depth,
            colorModeCode: colorMode,
            dpiX: dpiX,
            dpiY: dpiY,
            hasNamedAlphaChannels: hasNamedAlpha,
            layerSectionLength: layerSectionLen,
            signedLayerCount: signedLayerCount,
            imageDataOffset: imageDataOffset,
            iccProfileData: iccData
        )
    }
}

/// Fail-closed, bounds-checked native Adobe PSD v1 composite decoder (Raw & PackBits RLE, 8/16-bit RGB / Gray / CMYK).
/// Correctly honors Photoshop's signed `layerCount` so saved selection/cutout alpha channels never erase opaque subjects.
public enum PSDCompositeDecoder {
    private static let maxPixels: Int64 = 100_000_000

    public static func decode(data: Data, header: PSDHeaderInfo) -> CGImage? {
        guard let imgOffset = header.imageDataOffset,
              imgOffset + 2 <= data.count,
              header.width > 0, header.height > 0,
              Int64(header.width) * Int64(header.height) <= maxPixels,
              header.bitDepth == 8 || header.bitDepth == 16,
              header.colorModeCode == 1 || header.colorModeCode == 3 || header.colorModeCode == 4 else {
            return nil
        }

        let w = header.width
        let h = header.height
        let bytesPerSample = header.bitDepth / 8
        let rowByteLen = w * bytesPerSample
        let baseCh = header.baseChannelCount
        let useAlpha = header.compositeHasTransparency && header.channels > baseCh
        let neededPlanes = baseCh + (useAlpha ? 1 : 0)
        guard header.channels >= neededPlanes else { return nil }

        let compression = (UInt16(data[imgOffset]) << 8) | UInt16(data[imgOffset + 1])
        guard compression == 0 || compression == 1 else { return nil }

        guard let planes = decodePlanes8Bit(
            data: data,
            startOffset: imgOffset + 2,
            totalChannels: header.channels,
            neededPlanes: neededPlanes,
            width: w,
            height: h,
            bytesPerSample: bytesPerSample,
            rowByteLen: rowByteLen,
            isRLE: compression == 1
        ) else {
            return nil
        }

        let pixelCount = w * h
        switch header.colorModeCode {
        case 3: // RGB
            var rgba = Data(count: pixelCount * 4)
            rgba.withUnsafeMutableBytes { rawOut in
                guard let dst = rawOut.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                let r = planes[0]
                let g = planes[1]
                let b = planes[2]
                let a = useAlpha ? planes[3] : nil
                for i in 0..<pixelCount {
                    let o = i * 4
                    dst[o] = r[i]
                    dst[o + 1] = g[i]
                    dst[o + 2] = b[i]
                    dst[o + 3] = a?[i] ?? 255
                }
            }
            let iccSpace = header.iccProfileData.flatMap { CGColorSpace(iccData: $0 as CFData) }
            let colorSpace = (iccSpace?.model == .rgb ? iccSpace : nil) ?? CGColorSpace(name: CGColorSpace.sRGB)!
            let alphaInfo: CGImageAlphaInfo = useAlpha ? .last : .noneSkipLast
            guard let provider = CGDataProvider(data: rgba as CFData) else { return nil }
            return CGImage(
                width: w,
                height: h,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: w * 4,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: alphaInfo.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
            )

        case 1: // Grayscale
            var rgba = Data(count: pixelCount * 4)
            rgba.withUnsafeMutableBytes { rawOut in
                guard let dst = rawOut.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                let gray = planes[0]
                let a = useAlpha ? planes[1] : nil
                for i in 0..<pixelCount {
                    let o = i * 4
                    let v = gray[i]
                    dst[o] = v
                    dst[o + 1] = v
                    dst[o + 2] = v
                    dst[o + 3] = a?[i] ?? 255
                }
            }
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
            let alphaInfo: CGImageAlphaInfo = useAlpha ? .last : .noneSkipLast
            guard let provider = CGDataProvider(data: rgba as CFData) else { return nil }
            return CGImage(
                width: w,
                height: h,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: w * 4,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: alphaInfo.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
            )

        case 4: // CMYK (Adobe PSD stores inverted 0=100% ink, 255=0% ink)
            var cmyk = Data(count: pixelCount * 4)
            cmyk.withUnsafeMutableBytes { rawOut in
                guard let dst = rawOut.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                let c = planes[0]
                let m = planes[1]
                let y = planes[2]
                let k = planes[3]
                for i in 0..<pixelCount {
                    let o = i * 4
                    dst[o] = 255 &- c[i]
                    dst[o + 1] = 255 &- m[i]
                    dst[o + 2] = 255 &- y[i]
                    dst[o + 3] = 255 &- k[i]
                }
            }
            let iccSpace = header.iccProfileData.flatMap { CGColorSpace(iccData: $0 as CFData) }
            let colorSpace = (iccSpace?.model == .cmyk ? iccSpace : nil) ?? CGColorSpace(name: CGColorSpace.genericCMYK)!
            guard let provider = CGDataProvider(data: cmyk as CFData) else { return nil }
            return CGImage(
                width: w,
                height: h,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: w * 4,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
            )

        default:
            return nil
        }
    }

    private static func decodePlanes8Bit(
        data: Data,
        startOffset: Int,
        totalChannels: Int,
        neededPlanes: Int,
        width: Int,
        height: Int,
        bytesPerSample: Int,
        rowByteLen: Int,
        isRLE: Bool
    ) -> [[UInt8]]? {
        let pixelCount = width * height
        var planes: [[UInt8]] = []
        planes.reserveCapacity(neededPlanes)

        return data.withUnsafeBytes { rawBuf -> [[UInt8]]? in
            guard let base = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
            let totalLen = rawBuf.count

            if !isRLE {
                let planeBytes = rowByteLen * height
                let requiredEnd = startOffset + neededPlanes * planeBytes
                guard requiredEnd <= totalLen else { return nil }
                for c in 0..<neededPlanes {
                    var plane = [UInt8](repeating: 0, count: pixelCount)
                    let pStart = startOffset + c * planeBytes
                    if bytesPerSample == 1 {
                        for i in 0..<pixelCount { plane[i] = base[pStart + i] }
                    } else {
                        for i in 0..<pixelCount { plane[i] = base[pStart + i * 2] }
                    }
                    planes.append(plane)
                }
                return planes
            }

            let rowTableEntries = totalChannels * height
            let rowTableBytes = rowTableEntries * 2
            guard startOffset + rowTableBytes <= totalLen else { return nil }

            var cursor = startOffset + rowTableBytes
            var rowScratch = [UInt8](repeating: 0, count: rowByteLen)

            for c in 0..<neededPlanes {
                var plane = [UInt8](repeating: 0, count: pixelCount)
                for y in 0..<height {
                    let tablePos = startOffset + (c * height + y) * 2
                    let rleLen = (Int(base[tablePos]) << 8) | Int(base[tablePos + 1])
                    let rleEnd = cursor + rleLen
                    guard rleEnd <= totalLen else { return nil }

                    var src = cursor
                    var dst = 0
                    while src < rleEnd && dst < rowByteLen {
                        let headerByte = Int8(bitPattern: base[src])
                        src += 1
                        if headerByte >= 0 {
                            let runLen = Int(headerByte) + 1
                            guard src + runLen <= rleEnd else { break }
                            let copyCount = min(runLen, rowByteLen - dst)
                            for k in 0..<copyCount {
                                rowScratch[dst + k] = base[src + k]
                            }
                            src += runLen
                            dst += copyCount
                        } else if headerByte != -128 {
                            let runLen = 1 - Int(headerByte)
                            guard src < rleEnd else { break }
                            let val = base[src]
                            src += 1
                            let fillCount = min(runLen, rowByteLen - dst)
                            for k in 0..<fillCount {
                                rowScratch[dst + k] = val
                            }
                            dst += fillCount
                        }
                    }
                    cursor = rleEnd

                    let rowOutBase = y * width
                    if bytesPerSample == 1 {
                        for x in 0..<width { plane[rowOutBase + x] = rowScratch[x] }
                    } else {
                        for x in 0..<width { plane[rowOutBase + x] = rowScratch[x * 2] }
                    }
                }
                planes.append(plane)
            }
            return planes
        }
    }
}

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

    public var isJournalPrintReady: Bool {
        if kind == .svg || kind == .pdf { return true }
        guard let dx = dpiX, let dy = dpiY else { return false }
        return min(dx, dy) >= 299.5
    }
}

/// Pure inspector, display-safe sRGB normalizer & precompiled SVG offline sanitizer for scientific assets (PSD / SVG / TIFF / PNG / JPEG / WebP).
public enum ScientificAssetInspector {
    private static let maxPSDBytesForNativeDecode: Int64 = 256 * 1024 * 1024
    private static let dangerousSVGRegexes: [NSRegularExpression] = [
        #"(?is)<script\b[^>]*>.*?</script>"#,
        #"(?is)<foreignObject\b[^>]*>.*?</foreignObject>"#,
        #"(?is)<(?:iframe|object|embed)\b[^>]*>(?:.*?</(?:iframe|object|embed)>)*"#,
        #"(?i)\son[a-z]+\s*=\s*(\"[^\"]*\"|'[^']*'|[^\s>]+)"#,
        #"(?i)javascript\s*:"#,
        #"(?i)data\s*:\s*text/html"#,
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    public static func inspect(url: URL, allowedRoot: URL? = nil) throws -> ScientificAssetMetadata {
        let (safeURL, kind) = try VellumFileSafety.validateDocumentURL(url, allowedRoot: allowedRoot)
        let attrs = try? FileManager.default.attributesOfItem(atPath: safeURL.path)
        let fileSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0

        if kind == .svg {
            let raw = (try? String(contentsOf: safeURL, encoding: .utf8)) ?? ""
            let sanitized = sanitizeSVGForOfflinePreview(raw)
            return ScientificAssetMetadata(
                kind: .svg,
                pixelWidth: extractSVGDimension(named: "width", from: raw),
                pixelHeight: extractSVGDimension(named: "height", from: raw),
                dpiX: nil,
                dpiY: nil,
                colorModel: "Vector (SVG)",
                bitDepth: nil,
                hasAlpha: true,
                fileSizeBytes: fileSize,
                svgViewBox: extractSVGAttribute(named: "viewBox", from: raw),
                svgStrippedScriptCount: sanitized.strippedCount
            )
        }

        let psdHeader: PSDHeaderInfo? = (kind == .psd) ? readPSDHeaderPrefix(from: safeURL) : nil
        let props: [CFString: Any]? = {
            guard let source = CGImageSourceCreateWithURL(safeURL as CFURL, nil) else { return nil }
            return CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        }()

        let tiffDict = props?[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let rawWidth = (props?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? psdHeader?.width
        let rawHeight = (props?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? psdHeader?.height
        let orientation = (props?[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let swapsAxes = (5...8).contains(orientation)
        let finalWidth = swapsAxes ? rawHeight : rawWidth
        let finalHeight = swapsAxes ? rawWidth : rawHeight

        let dpiX = (props?[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue
            ?? (tiffDict?[kCGImagePropertyTIFFXResolution] as? NSNumber)?.doubleValue
            ?? psdHeader?.dpiX
        let dpiY = (props?[kCGImagePropertyDPIHeight] as? NSNumber)?.doubleValue
            ?? (tiffDict?[kCGImagePropertyTIFFYResolution] as? NSNumber)?.doubleValue
            ?? psdHeader?.dpiY

        let resolvedAlpha: Bool? = (kind == .psd ? psdHeader?.compositeHasTransparency : nil)
            ?? (props?[kCGImagePropertyHasAlpha] as? NSNumber)?.boolValue
            ?? psdHeader?.hasAlpha

        return ScientificAssetMetadata(
            kind: kind,
            pixelWidth: finalWidth,
            pixelHeight: finalHeight,
            dpiX: dpiX,
            dpiY: dpiY,
            colorModel: (props?[kCGImagePropertyColorModel] as? String) ?? psdHeader?.colorModelName,
            bitDepth: (props?[kCGImagePropertyDepth] as? NSNumber)?.intValue ?? psdHeader?.bitDepth,
            hasAlpha: resolvedAlpha,
            fileSizeBytes: fileSize
        )
    }

    /// Multi-stage fail-safe raster/PSD loader that honors Photoshop's signed layer-count alpha semantics,
    /// prevents macOS ImageIO from erasing subjects via saved selection masks, and normalizes CMYK, 16-bit/32-bit,
    /// Lab, Grayscale, and EXIF-rotated assets into a SwiftUI/Metal-safe 8-bit sRGB premultiplied RGBA `CGImage`.
    public static func loadRasterCGImage(
        from url: URL,
        allowedRoot: URL? = nil,
        maxPixelDimension: Int = 8192
    ) throws -> CGImage? {
        let (safeURL, kind) = try VellumFileSafety.validateDocumentURL(url, allowedRoot: allowedRoot)
        guard kind == .psd || kind == .rasterImage else { return nil }
        let safeMaxDim = max(256, min(16384, maxPixelDimension))

        var psdData: Data?
        var psdHeader: PSDHeaderInfo?
        if kind == .psd {
            let fileSize = ((try? FileManager.default.attributesOfItem(atPath: safeURL.path))?[.size] as? NSNumber)?.int64Value ?? 0
            if fileSize > 26 && fileSize <= maxPSDBytesForNativeDecode,
               let loaded = try? Data(contentsOf: safeURL, options: .mappedIfSafe),
               let parsed = PSDHeaderInfo.parse(from: loaded) {
                psdData = loaded
                psdHeader = parsed
                // Bypass ImageIO when extra selection/mask channels sit on an opaque composite.
                if parsed.hasOpaqueCompositeWithExtraChannels,
                   let native = PSDCompositeDecoder.decode(data: loaded, header: parsed),
                   let normalized = normalizeToDisplayRGBA(native, orientation: 1, maxPixelDimension: safeMaxDim) {
                    return normalized
                }
            }
        }

        if let source = CGImageSourceCreateWithURL(safeURL as CFURL, nil) {
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let orientation = (props?[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1

            let primaryOptions: [CFString: Any] = [
                kCGImageSourceShouldCache: true,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            if let raw = CGImageSourceCreateImageAtIndex(source, 0, primaryOptions as CFDictionary),
               raw.width > 0, raw.height > 0,
               let normalized = normalizeToDisplayRGBA(raw, orientation: orientation, maxPixelDimension: safeMaxDim) {
                return normalized
            }

            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: safeMaxDim,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            if let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary),
               thumb.width > 0, thumb.height > 0,
               let normalized = normalizeToDisplayRGBA(thumb, orientation: 1, maxPixelDimension: safeMaxDim) {
                return normalized
            }
        }

        if let data = psdData, let header = psdHeader,
           let native = PSDCompositeDecoder.decode(data: data, header: header),
           let normalized = normalizeToDisplayRGBA(native, orientation: 1, maxPixelDimension: safeMaxDim) {
            return normalized
        }
        return nil
    }

    /// Converts any valid `CGImage` (CMYK, 16-bit, 32-bit float, Grayscale, Lab, Indexed, or EXIF-rotated)
    /// into a display-safe 8-bit sRGB premultiplied RGBA `CGImage` bounded by `maxPixelDimension`.
    public static func normalizeToDisplayRGBA(
        _ image: CGImage,
        orientation: Int = 1,
        maxPixelDimension: Int = 8192
    ) -> CGImage? {
        guard image.width > 0, image.height > 0 else { return nil }
        let safeMax = max(64, min(16384, maxPixelDimension))
        let swapsAxes = (5...8).contains(orientation)
        let orientedW = swapsAxes ? image.height : image.width
        let orientedH = swapsAxes ? image.width : image.height
        let longest = max(orientedW, orientedH)
        let scale: CGFloat = longest > safeMax ? (CGFloat(safeMax) / CGFloat(longest)) : 1.0
        let dstW = max(1, Int((CGFloat(orientedW) * scale).rounded()))
        let dstH = max(1, Int((CGFloat(orientedH) * scale).rounded()))

        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: dstW,
                  height: dstH,
                  bitsPerComponent: 8,
                  bytesPerRow: dstW * 4,
                  space: srgb,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
              ) else {
            return nil
        }

        ctx.interpolationQuality = .high
        let drawW = CGFloat(dstW)
        let drawH = CGFloat(dstH)
        let targetRect: CGRect

        switch orientation {
        case 2: // Flip X
            ctx.translateBy(x: drawW, y: 0)
            ctx.scaleBy(x: -1, y: 1)
            targetRect = CGRect(x: 0, y: 0, width: drawW, height: drawH)
        case 3: // Rotate 180
            ctx.translateBy(x: drawW, y: drawH)
            ctx.rotate(by: .pi)
            targetRect = CGRect(x: 0, y: 0, width: drawW, height: drawH)
        case 4: // Flip Y
            ctx.translateBy(x: 0, y: drawH)
            ctx.scaleBy(x: 1, y: -1)
            targetRect = CGRect(x: 0, y: 0, width: drawW, height: drawH)
        case 5: // Transpose
            ctx.translateBy(x: drawW, y: drawH)
            ctx.rotate(by: -.pi / 2)
            ctx.scaleBy(x: -1, y: 1)
            targetRect = CGRect(x: 0, y: 0, width: drawH, height: drawW)
        case 6: // Rotate 90 CW
            ctx.translateBy(x: 0, y: drawH)
            ctx.rotate(by: -.pi / 2)
            targetRect = CGRect(x: 0, y: 0, width: drawH, height: drawW)
        case 7: // Transverse
            ctx.translateBy(x: drawW, y: 0)
            ctx.rotate(by: .pi / 2)
            ctx.scaleBy(x: -1, y: 1)
            targetRect = CGRect(x: 0, y: 0, width: drawH, height: drawW)
        case 8: // Rotate 90 CCW
            ctx.translateBy(x: 0, y: 0)
            ctx.rotate(by: .pi / 2)
            targetRect = CGRect(x: 0, y: 0, width: drawH, height: drawW)
        default:
            targetRect = CGRect(x: 0, y: 0, width: drawW, height: drawH)
        }

        ctx.draw(image, in: targetRect)
        return ctx.makeImage()
    }

    private static func readPSDHeaderPrefix(from url: URL) -> PSDHeaderInfo? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        // Read up to 2 MB so large Image Resources (XMP + ICC + thumbnails) still include Layer Info's signed layerCount.
        guard let prefix = try? handle.read(upToCount: 2_097_152), !prefix.isEmpty else { return nil }
        return PSDHeaderInfo.parse(from: prefix)
    }

    public static func sanitizeSVGForOfflinePreview(
        _ rawSVG: String,
        isDarkBackground: Bool = false
    ) -> (html: String, strippedCount: Int) {
        var cleaned = rawSVG
        var stripped = 0

        for regex in dangerousSVGRegexes {
            let range = NSRange(cleaned.startIndex..., in: cleaned)
            let matches = regex.numberOfMatches(in: cleaned, range: range)
            if matches > 0 {
                stripped += matches
                cleaned = regex.stringByReplacingMatches(in: cleaned, range: range, withTemplate: "")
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
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: svg, range: NSRange(svg.startIndex..., in: svg)),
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
