import Foundation
import QuickLookUI
import UniformTypeIdentifiers

@objc(VellumPSDPreviewProvider)
final class VellumPSDPreviewProvider: QLPreviewProvider, QLPreviewingController {
    func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply {
        guard let payload = PSDQuickLookRenderer.renderPreviewPNG(for: request.fileURL) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let pngData = payload.pngData
        let reply = QLPreviewReply(
            dataOfContentType: .png,
            contentSize: payload.pixelSize
        ) { _ in
            pngData
        }
        reply.title = payload.title
        return reply
    }
}
