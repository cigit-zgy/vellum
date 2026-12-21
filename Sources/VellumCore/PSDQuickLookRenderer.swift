import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Sendable Quick Look preview payload produced by `PSDQuickLookRenderer`.
public struct QuickLookPreviewPayload: Sendable, Equatable {
    public let pngData: Data
    public let pixelSize: CGSize
    public let title: String

    public init(pngData: Data, pixelSize: CGSize, title: String) {
        self.pngData = pngData
        self.pixelSize = pixelSize
        self.title = title
    }
}

/// Pure SSOT renderer powering Vellum's macOS Finder Spacebar Quick Look (`QLPreviewProvider`)
/// and Finder / Desktop icon thumbnailer (`QLThumbnailProvider`) for `.psd` documents.
public enum PSDQuickLookRenderer {
    public static func aspectFitSize(imageSize: CGSize, maximumSize: CGSize) -> CGSize {
        guard imageSize.width.isFinite, imageSize.height.isFinite,
              maximumSize.width.isFinite, maximumSize.height.isFinite,
              imageSize.width > 0, imageSize.height > 0,
              maximumSize.width > 0, maximumSize.height > 0 else {
            return CGSize(width: 64, height: 64)
        }
        let scale = min(maximumSize.width / imageSize.width, maximumSize.height / imageSize.height)
        let w = max(1, min(maximumSize.width, (imageSize.width * scale).rounded()))
        let h = max(1, min(maximumSize.height, (imageSize.height * scale).rounded()))
        return CGSize(width: w, height: h)
    }

    public static func encodePNGData(from cgImage: CGImage) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            out as CFMutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    public static func renderPreviewPNG(
        for url: URL,
        allowedRoot: URL? = nil,
        maxPixelDimension: Int = 4096
    ) -> QuickLookPreviewPayload? {
        guard let cg = try? ScientificAssetInspector.loadRasterCGImage(
            from: url,
            allowedRoot: allowedRoot,
            maxPixelDimension: maxPixelDimension
        ),
        let png = encodePNGData(from: cg) else {
            return nil
        }

        let meta = try? ScientificAssetInspector.inspect(url: url, allowedRoot: allowedRoot)
        var parts: [String] = [url.lastPathComponent]
        if let w = meta?.pixelWidth, let h = meta?.pixelHeight {
            parts.append("\(w)×\(h)")
        } else {
            parts.append("\(cg.width)×\(cg.height)")
        }
        if let dx = meta?.dpiX, dx > 0 {
            parts.append("\(Int(dx.rounded())) DPI")
        }
        if let model = meta?.colorModel {
            parts.append(model)
        }

        return QuickLookPreviewPayload(
            pngData: png,
            pixelSize: CGSize(width: cg.width, height: cg.height),
            title: parts.joined(separator: " · ")
        )
    }

    public static func renderThumbnailCGImage(
        for url: URL,
        allowedRoot: URL? = nil,
        maximumSize: CGSize,
        scale: CGFloat
    ) -> (image: CGImage, contextSize: CGSize, hasAlpha: Bool)? {
        let safeScale = (scale.isFinite && scale >= 1.0) ? min(4.0, scale) : 2.0
        let maxSide = max(maximumSize.width, maximumSize.height)
        let maxPx = max(128, min(2048, Int(((maxSide.isFinite && maxSide > 0 ? maxSide : 512) * safeScale).rounded())))
        guard let cg = try? ScientificAssetInspector.loadRasterCGImage(
            from: url,
            allowedRoot: allowedRoot,
            maxPixelDimension: maxPx
        ) else {
            return nil
        }
        let meta = try? ScientificAssetInspector.inspect(url: url, allowedRoot: allowedRoot)
        let fit = aspectFitSize(
            imageSize: CGSize(width: cg.width, height: cg.height),
            maximumSize: maximumSize
        )
        return (cg, fit, meta?.hasAlpha ?? false)
    }
}
