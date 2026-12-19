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
/// Uses `UprightPageSpace` so non-zero `cropBox.origin` and `{90°, 180°, 270°}` rotated pages align without double-translation shift.
public enum VisualDiffEngine {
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

        if memcmp(leftRGBA, rightRGBA, byteCount) == 0 {
            return VisualDiffResult(diffImage: nil, changedPixelCount: 0, totalPixelCount: totalPixels, width: width, height: height)
        }

        var outBytes = [UInt8](repeating: 0, count: byteCount)
        let threshold = max(1, channelThreshold)
        var changed = 0
        let leftU32 = UnsafeRawPointer(leftRGBA).assumingMemoryBound(to: UInt32.self)
        let rightU32 = UnsafeRawPointer(rightRGBA).assumingMemoryBound(to: UInt32.self)

        outBytes.withUnsafeMutableBufferPointer { outBuf in
            guard let dst = outBuf.baseAddress else { return }
            for pixelIdx in 0..<totalPixels where leftU32[pixelIdx] != rightU32[pixelIdx] {
                let offset = pixelIdx &* 4
                let lr = Int(leftRGBA[offset])
                let lg = Int(leftRGBA[offset + 1])
                let lb = Int(leftRGBA[offset + 2])
                let rr = Int(rightRGBA[offset])
                let rg = Int(rightRGBA[offset + 1])
                let rb = Int(rightRGBA[offset + 2])

                if abs(lr - rr) >= threshold || abs(lg - rg) >= threshold || abs(lb - rb) >= threshold {
                    changed += 1
                    let lumaLeft = lr &* 3 &+ lg &* 6 &+ lb
                    let lumaRight = rr &* 3 &+ rg &* 6 &+ rb
                    if lumaRight &+ 40 < lumaLeft {
                        dst[offset] = 16
                        dst[offset + 1] = 185
                        dst[offset + 2] = 129
                        dst[offset + 3] = 155
                    } else if lumaLeft &+ 40 < lumaRight {
                        dst[offset] = 239
                        dst[offset + 1] = 68
                        dst[offset + 2] = 68
                        dst[offset + 3] = 155
                    } else {
                        dst[offset] = 245
                        dst[offset + 1] = 158
                        dst[offset + 2] = 11
                        dst[offset + 3] = 145
                    }
                }
            }
        }

        guard changed > 0 else {
            return VisualDiffResult(diffImage: nil, changedPixelCount: 0, totalPixelCount: totalPixels, width: width, height: height)
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        let image: CGImage? = outBytes.withUnsafeMutableBytes { rawBuf in
            CGContext(
                data: rawBuf.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            )?.makeImage()
        }
        return VisualDiffResult(diffImage: image, changedPixelCount: changed, totalPixelCount: totalPixels, width: width, height: height)
    }

    public static func computePageDiff(
        leftPage: PDFPage,
        rightPage: PDFPage,
        maxDimension: CGFloat = 720,
        channelThreshold: Int = 18
    ) -> VisualDiffResult {
        let leftUpright = UprightPageSpace(page: leftPage).uprightBounds
        let rightUpright = UprightPageSpace(page: rightPage).uprightBounds
        let refW = max(leftUpright.width, rightUpright.width, 1)
        let refH = max(leftUpright.height, rightUpright.height, 1)
        let scale = min(maxDimension / max(refW, refH), 3.0)
        let width = max(1, Int((refW * scale).rounded()))
        let height = max(1, Int((refH * scale).rounded()))

        guard let leftBytes = rasterizeUpright(page: leftPage, uprightSize: leftUpright.size, width: width, height: height),
              let rightBytes = rasterizeUpright(page: rightPage, uprightSize: rightUpright.size, width: width, height: height) else {
            return VisualDiffResult(diffImage: nil, changedPixelCount: 0, totalPixelCount: width * height, width: width, height: height)
        }

        return leftBytes.withUnsafeBufferPointer { lPtr in
            rightBytes.withUnsafeBufferPointer { rPtr in
                guard let lBase = lPtr.baseAddress, let rBase = rPtr.baseAddress else {
                    return VisualDiffResult(diffImage: nil, changedPixelCount: 0, totalPixelCount: width * height, width: width, height: height)
                }
                return computeBufferDiff(leftRGBA: lBase, rightRGBA: rBase, width: width, height: height, channelThreshold: channelThreshold)
            }
        }
    }

    private static func rasterizeUpright(page: PDFPage, uprightSize: CGSize, width: Int, height: Int) -> [UInt8]? {
        guard uprightSize.width > 0, uprightSize.height > 0 else { return nil }
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue

        let ok: Bool = bytes.withUnsafeMutableBytes { rawBuf in
            guard let ctx = CGContext(
                data: rawBuf.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else {
                return false
            }
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.scaleBy(x: CGFloat(width) / uprightSize.width, y: CGFloat(height) / uprightSize.height)
            let prevAnnot = page.displaysAnnotations
            if prevAnnot { page.displaysAnnotations = false }
            page.draw(with: .cropBox, to: ctx)
            if prevAnnot { page.displaysAnnotations = true }
            return true
        }
        return ok ? bytes : nil
    }
}
