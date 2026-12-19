import CoreGraphics
import Foundation
import PDFKit

/// Result of comparing two PDF pages visually in Split View.
public struct VisualDiffResult: Sendable {
    public let diffImage: CGImage?
    public let changedPixelCount: Int
    public let totalPixelCount: Int
    public let changedRatio: Double
    public let width: Int
    public let height: Int

    public init(
        diffImage: CGImage?,
        changedPixelCount: Int,
        totalPixelCount: Int,
        width: Int,
        height: Int
    ) {
        self.diffImage = diffImage
        self.changedPixelCount = changedPixelCount
        self.totalPixelCount = totalPixelCount
        self.changedRatio = totalPixelCount > 0 ? Double(changedPixelCount) / Double(totalPixelCount) : 0
        self.width = width
        self.height = height
    }
}

/// Fast downsampled RGBA visual diff engine for manuscript revision comparison in Split View.
///
/// Formal Invariants:
/// - Identical buffers always yield `changedPixelCount == 0` and `changedRatio == 0.0`.
/// - `0 <= changedPixelCount <= totalPixelCount` and `0.0 <= changedRatio <= 1.0`.
/// - Symmetry: `changedPixelCount(A, B) == changedPixelCount(B, A)` for any equal-sized RGBA buffers.
public enum VisualDiffEngine {
    /// Computes an RGBA translucent diff overlay and exact pixel diff count from two equal-sized RGBA8 buffers.
    /// - Darker in right (new ink added) -> translucent emerald green highlight.
    /// - Darker in left (ink removed) -> translucent crimson red highlight.
    /// - Equal luminance but color shift -> translucent amber highlight.
    public static func computeBufferDiff(
        leftRGBA: UnsafePointer<UInt8>,
        rightRGBA: UnsafePointer<UInt8>,
        width: Int,
        height: Int,
        channelThreshold: Int = 18
    ) -> VisualDiffResult {
        guard width > 0, height > 0 else {
            return VisualDiffResult(diffImage: nil, changedPixelCount: 0, totalPixelCount: 0, width: 0, height: 0)
        }
        let totalPixels = width * height
        let byteCount = totalPixels * 4

        // Zero-allocation fast path for identical pages (unchanged revision pages & same-doc split)
        if memcmp(leftRGBA, rightRGBA, byteCount) == 0 {
            return VisualDiffResult(
                diffImage: nil,
                changedPixelCount: 0,
                totalPixelCount: totalPixels,
                width: width,
                height: height
            )
        }

        var outBytes = [UInt8](repeating: 0, count: byteCount)
        let threshold = max(1, channelThreshold)
        var changed = 0

        let leftU32 = UnsafeRawPointer(leftRGBA).assumingMemoryBound(to: UInt32.self)
        let rightU32 = UnsafeRawPointer(rightRGBA).assumingMemoryBound(to: UInt32.self)

        outBytes.withUnsafeMutableBufferPointer { outBuf in
            guard let dst = outBuf.baseAddress else { return }
            for pixelIdx in 0..<totalPixels {
                if leftU32[pixelIdx] == rightU32[pixelIdx] {
                    continue
                }
                let offset = pixelIdx &* 4
                let lr = Int(leftRGBA[offset])
                let lg = Int(leftRGBA[offset + 1])
                let lb = Int(leftRGBA[offset + 2])
                let rr = Int(rightRGBA[offset])
                let rg = Int(rightRGBA[offset + 1])
                let rb = Int(rightRGBA[offset + 2])

                let dr = abs(lr - rr)
                let dg = abs(lg - rg)
                let db = abs(lb - rb)

                if dr >= threshold || dg >= threshold || db >= threshold {
                    changed += 1
                    let lumaLeft = lr &* 3 &+ lg &* 6 &+ lb
                    let lumaRight = rr &* 3 &+ rg &* 6 &+ rb
                    if lumaRight &+ 40 < lumaLeft {
                        // Added ink on right -> emerald green
                        dst[offset] = 16
                        dst[offset + 1] = 185
                        dst[offset + 2] = 129
                        dst[offset + 3] = 155
                    } else if lumaLeft &+ 40 < lumaRight {
                        // Removed ink from left -> crimson red
                        dst[offset] = 239
                        dst[offset + 1] = 68
                        dst[offset + 2] = 68
                        dst[offset + 3] = 155
                    } else {
                        // Modified color/tone -> amber
                        dst[offset] = 245
                        dst[offset + 1] = 158
                        dst[offset + 2] = 11
                        dst[offset + 3] = 145
                    }
                }
            }
        }

        guard changed > 0 else {
            return VisualDiffResult(
                diffImage: nil,
                changedPixelCount: 0,
                totalPixelCount: totalPixels,
                width: width,
                height: height
            )
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        let image: CGImage? = outBytes.withUnsafeMutableBytes { rawBuf in
            guard let ctx = CGContext(
                data: rawBuf.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo.rawValue
            ) else {
                return nil
            }
            return ctx.makeImage()
        }

        return VisualDiffResult(
            diffImage: image,
            changedPixelCount: changed,
            totalPixelCount: totalPixels,
            width: width,
            height: height
        )
    }

    /// Rasterizes two `PDFPage` instances at a bounded `maxDimension` (default 720px for rapid interactive diffing)
    /// and returns the visual diff overlay and changed pixel ratio.
    public static func computePageDiff(
        leftPage: PDFPage,
        rightPage: PDFPage,
        maxDimension: CGFloat = 720,
        channelThreshold: Int = 18
    ) -> VisualDiffResult {
        let leftBounds = leftPage.bounds(for: .cropBox)
        let rightBounds = rightPage.bounds(for: .cropBox)
        let refW = max(leftBounds.width, rightBounds.width, 1)
        let refH = max(leftBounds.height, rightBounds.height, 1)
        let scale = min(maxDimension / max(refW, refH), 3.0)
        let width = max(1, Int((refW * scale).rounded()))
        let height = max(1, Int((refH * scale).rounded()))

        guard let leftBytes = rasterize(page: leftPage, width: width, height: height),
              let rightBytes = rasterize(page: rightPage, width: width, height: height) else {
            return VisualDiffResult(diffImage: nil, changedPixelCount: 0, totalPixelCount: width * height, width: width, height: height)
        }

        return leftBytes.withUnsafeBufferPointer { lPtr in
            rightBytes.withUnsafeBufferPointer { rPtr in
                guard let lBase = lPtr.baseAddress, let rBase = rPtr.baseAddress else {
                    return VisualDiffResult(diffImage: nil, changedPixelCount: 0, totalPixelCount: width * height, width: width, height: height)
                }
                return computeBufferDiff(
                    leftRGBA: lBase,
                    rightRGBA: rBase,
                    width: width,
                    height: height,
                    channelThreshold: channelThreshold
                )
            }
        }
    }

    private static func rasterize(page: PDFPage, width: Int, height: Int) -> [UInt8]? {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        let bounds = page.bounds(for: .cropBox)
        guard bounds.width > 0, bounds.height > 0 else { return nil }

        let ok: Bool = bytes.withUnsafeMutableBytes { rawBuf in
            guard let ctx = CGContext(
                data: rawBuf.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo.rawValue
            ) else {
                return false
            }
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.scaleBy(x: CGFloat(width) / bounds.width, y: CGFloat(height) / bounds.height)
            ctx.translateBy(x: -bounds.minX, y: -bounds.minY)
            page.draw(with: .cropBox, to: ctx)
            return true
        }
        return ok ? bytes : nil
    }
}
