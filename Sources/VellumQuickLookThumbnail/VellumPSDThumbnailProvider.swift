import CoreGraphics
import Foundation
import QuickLookThumbnailing

private struct SendableCGImageBox: @unchecked Sendable {
    let image: CGImage
}

@objc(VellumPSDThumbnailProvider)
final class VellumPSDThumbnailProvider: QLThumbnailProvider {
    override func provideThumbnail(
        for request: QLFileThumbnailRequest,
        _ handler: @escaping (QLThumbnailReply?, (any Error)?) -> Void
    ) {
        guard let rendered = PSDQuickLookRenderer.renderThumbnailCGImage(
            for: request.fileURL,
            maximumSize: request.maximumSize,
            scale: request.scale
        ) else {
            handler(nil, CocoaError(.fileReadCorruptFile))
            return
        }

        let box = SendableCGImageBox(image: rendered.image)
        let contextSize = rendered.contextSize
        let hasAlpha = rendered.hasAlpha
        let reply = QLThumbnailReply(contextSize: contextSize) { ctx -> Bool in
            let rect = CGRect(origin: .zero, size: contextSize)
            if !hasAlpha {
                ctx.setFillColor(CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0))
                ctx.fill(rect)
            }
            ctx.interpolationQuality = .high
            ctx.draw(box.image, in: rect)
            return true
        }
        handler(reply, nil)
    }
}
