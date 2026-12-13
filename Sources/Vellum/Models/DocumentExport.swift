import AppKit
import PDFKit
import UniformTypeIdentifiers
import VellumCore

/// Preview-style File ▸ Export… / Export as PDF… for the focused reader pane.
/// PDF exports keep annotations; image formats render the current page,
/// or every selected page (Contact Sheet / sidebar multi-selection) as numbered files.
@MainActor
enum ExportFormat: Int, CaseIterable {
    case pdf, png, jpeg, heic, tiff

    var title: String {
        switch self {
        case .pdf: return "PDF"
        case .png: return "PNG"
        case .jpeg: return "JPEG"
        case .heic: return "HEIC"
        case .tiff: return "TIFF"
        }
    }

    var contentType: UTType {
        switch self {
        case .pdf: return .pdf
        case .png: return .png
        case .jpeg: return .jpeg
        case .heic: return .heic
        case .tiff: return .tiff
        }
    }

    var supportsQuality: Bool { self == .jpeg || self == .heic }
}

@MainActor
final class ExportAccessoryController: NSObject {
    let view: NSView
    private let formatPopup = NSPopUpButton()
    private let resolutionPopup = NSPopUpButton()
    private let qualitySlider = NSSlider(value: 0.85, minValue: 0.3, maxValue: 1.0, target: nil, action: nil)
    private let resolutionRow: NSStackView
    private let qualityRow: NSStackView
    private weak var panel: NSSavePanel?
    private static let resolutions: [Int] = [72, 150, 300, 600]

    var format: ExportFormat { ExportFormat(rawValue: formatPopup.indexOfSelectedItem) ?? .pdf }
    var dpi: CGFloat { CGFloat(Self.resolutions[max(0, resolutionPopup.indexOfSelectedItem)]) }
    var quality: Double { qualitySlider.doubleValue }

    init(panel: NSSavePanel, initial: ExportFormat, english: Bool) {
        self.panel = panel
        func label(_ text: String) -> NSTextField {
            let field = NSTextField(labelWithString: text)
            field.alignment = .right
            field.widthAnchor.constraint(equalToConstant: 88).isActive = true
            return field
        }
        formatPopup.addItems(withTitles: ExportFormat.allCases.map(\.title))
        formatPopup.selectItem(at: initial.rawValue)
        resolutionPopup.addItems(withTitles: Self.resolutions.map { english ? "\($0) pixels/inch" : "\($0) 像素/英寸" })
        resolutionPopup.selectItem(at: 1)
        qualitySlider.widthAnchor.constraint(equalToConstant: 180).isActive = true

        let formatRow = NSStackView(views: [label(english ? "Format:" : "格式："), formatPopup])
        resolutionRow = NSStackView(views: [label(english ? "Resolution:" : "分辨率："), resolutionPopup])
        let least = NSTextField(labelWithString: english ? "Least" : "最低")
        let best = NSTextField(labelWithString: english ? "Best" : "最佳")
        least.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        best.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        qualityRow = NSStackView(views: [label(english ? "Quality:" : "品质："), least, qualitySlider, best])

        let stack = NSStackView(views: [formatRow, resolutionRow, qualityRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)
        view = stack
        super.init()
        formatPopup.target = self
        formatPopup.action = #selector(formatChanged)
        refresh()
    }

    @objc private func formatChanged() { refresh() }

    private func refresh() {
        let f = format
        resolutionRow.isHidden = f == .pdf
        qualityRow.isHidden = !f.supportsQuality
        panel?.allowedContentTypes = [f.contentType]
        if let panel {
            let base = (panel.nameFieldStringValue as NSString).deletingPathExtension
            panel.nameFieldStringValue = base + "." + (f.contentType.preferredFilenameExtension ?? "pdf")
        }
    }
}

extension ReaderState {
    /// File ▸ Export as PDF…: a PDF copy that includes annotations.
    public func exportAsPDF() {
        presentExport(initial: .pdf, lockFormat: true)
    }

    /// File ▸ Export…: PDF or image formats, matching Preview's export sheet.
    public func exportDocument() {
        presentExport(initial: .pdf, lockFormat: false)
    }

    private func presentExport(initial: ExportFormat, lockFormat: Bool) {
        guard let doc = document else { return }
        let s = AppSettings.shared
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = (fileURL?.deletingPathExtension().lastPathComponent ?? "Vellum") + ".pdf"
        panel.allowedContentTypes = [.pdf]
        panel.title = lockFormat ? s.t("导出为 PDF", "Export as PDF") : s.t("导出", "Export")
        var accessory: ExportAccessoryController?
        if !lockFormat {
            accessory = ExportAccessoryController(panel: panel, initial: initial, english: s.isEnglish)
            panel.accessoryView = accessory?.view
        }

        let complete: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            let format = accessory?.format ?? .pdf
            let dpi = accessory?.dpi ?? 150
            let quality = accessory?.quality ?? 0.85
            withExtendedLifetime(accessory) {}
            self.performExport(doc: doc, to: url, format: format, dpi: dpi, quality: quality)
        }
        if let window = pdfView?.window, window.attachedSheet == nil {
            panel.beginSheetModal(for: window, completionHandler: complete)
        } else {
            complete(panel.runModal())
        }
    }

    private func performExport(doc: PDFDocument, to url: URL, format: ExportFormat, dpi: CGFloat, quality: Double) {
        let s = AppSettings.shared
        if format == .pdf {
            if doc.write(to: url) {
                showToast(s.t("已导出 \(url.lastPathComponent)", "Exported \(url.lastPathComponent)"))
            } else {
                showToast(s.t("导出失败", "Export failed"), isError: true)
            }
            return
        }

        let targets = exportPageTargets(in: doc)
        let base = url.deletingPathExtension()
        let ext = url.pathExtension.isEmpty ? (format.contentType.preferredFilenameExtension ?? "png") : url.pathExtension
        var written = 0
        for (offset, index) in targets.enumerated() {
            guard let page = doc.page(at: index) else { continue }
            let dest = targets.count == 1
                ? url
                : base.deletingLastPathComponent().appendingPathComponent("\(base.lastPathComponent)-\(index + 1)").appendingPathExtension(ext)
            if Self.writeImage(of: page, to: dest, format: format, dpi: dpi, quality: quality) {
                written += 1
            }
            _ = offset
        }
        if written == targets.count, written > 0 {
            showToast(written == 1
                      ? s.t("已导出 \(url.lastPathComponent)", "Exported \(url.lastPathComponent)")
                      : s.t("已导出 \(written) 页图像", "Exported \(written) page images"))
        } else {
            showToast(s.t("导出失败", "Export failed"), isError: true)
        }
    }

    private func exportPageTargets(in doc: PDFDocument) -> [Int] {
        let selected = selectedPageIndices.filter { $0 >= 0 && $0 < doc.pageCount }.sorted()
        if (showPageThumbnails && !selected.isEmpty) || selected.count > 1 {
            return selected
        }
        return [max(0, min(doc.pageCount - 1, currentPageIndex))]
    }

    static func writeImage(of page: PDFPage, to url: URL, format: ExportFormat, dpi: CGFloat, quality: Double) -> Bool {
        let box = page.bounds(for: .cropBox)
        let rotated = page.rotation % 180 != 0
        let pointSize = rotated ? CGSize(width: box.height, height: box.width) : box.size
        let scale = dpi / 72.0
        let width = max(1, Int((pointSize.width * scale).rounded()))
        let height = max(1, Int((pointSize.height * scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        page.draw(with: .cropBox, to: ctx)
        NSGraphicsContext.restoreGraphicsState()
        guard let image = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, format.contentType.identifier as CFString, 1, nil) else { return false }
        var props: [CFString: Any] = [
            kCGImagePropertyDPIWidth: dpi,
            kCGImagePropertyDPIHeight: dpi
        ]
        if format.supportsQuality {
            props[kCGImageDestinationLossyCompressionQuality] = quality
        }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        return CGImageDestinationFinalize(dest)
    }
}
