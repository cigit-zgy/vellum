import AppKit
import PDFKit
import UniformTypeIdentifiers
import VellumCore

@MainActor
enum ExportFormat: Int, CaseIterable {
    case pdf, png, jpeg, heic, tiff

    private static let specs: [Self: (title: String, utType: UTType, exts: Set<String>, lossy: Bool)] = [
        .pdf: ("PDF", .pdf, ["pdf"], false),
        .png: ("PNG", .png, ["png"], false),
        .jpeg: ("JPEG", .jpeg, ["jpg", "jpeg"], true),
        .heic: ("HEIC", .heic, ["heic"], true),
        .tiff: ("TIFF", .tiff, ["tif", "tiff"], false),
    ]

    var title: String { Self.specs[self]!.title }
    var contentType: UTType { Self.specs[self]!.utType }
    var allowedExtensions: Set<String> { Self.specs[self]!.exts }
    var supportsQuality: Bool { Self.specs[self]!.lossy }
}

@MainActor
final class ExportAccessoryController: NSObject {
    let view: NSView
    private let formatPopup = NSPopUpButton()
    private let resolutionPopup = NSPopUpButton()
    private let qualitySlider = NSSlider(value: 0.85, minValue: 0.3, maxValue: 1.0, target: nil, action: nil)
    private let scopeLabel = NSTextField(labelWithString: "")
    private let pdfScope: String
    private let imageScope: String
    private let resolutionRow: NSStackView
    private let qualityRow: NSStackView
    private weak var panel: NSSavePanel?
    private static let resolutions: [Int] = [72, 150, 300, 600]

    var format: ExportFormat { ExportFormat(rawValue: formatPopup.indexOfSelectedItem) ?? .pdf }
    var dpi: CGFloat { CGFloat(Self.resolutions[max(0, resolutionPopup.indexOfSelectedItem)]) }
    var quality: Double { qualitySlider.doubleValue }

    init(panel: NSSavePanel, sourceURL: URL?, pageCount: Int, imagePages: [Int], english: Bool) {
        self.panel = panel
        pdfScope = english ? "Whole document · \(pageCount) pages" : "整份文档 · \(pageCount) 页"
        if imagePages.count > 1 {
            imageScope = english
                ? "\(imagePages.count) selected pages · one image per page"
                : "已选 \(imagePages.count) 页 · 每页一张图"
        } else if let pageIndex = imagePages.first {
            imageScope = english ? "Page \(pageIndex + 1)" : "第 \(pageIndex + 1) 页"
        } else {
            imageScope = english ? "No available pages" : "没有可导出的页面"
        }
        func makeLabel(_ text: String) -> NSTextField {
            let field = NSTextField(labelWithString: text)
            field.alignment = .right
            field.widthAnchor.constraint(equalToConstant: 88).isActive = true
            return field
        }
        formatPopup.addItems(withTitles: ExportFormat.allCases.map(\.title))
        formatPopup.selectItem(at: ExportFormat.pdf.rawValue)
        resolutionPopup.addItems(withTitles: Self.resolutions.map { english ? "\($0) pixels/inch" : "\($0) 像素/英寸" })
        resolutionPopup.selectItem(at: 1)
        qualitySlider.widthAnchor.constraint(equalToConstant: 180).isActive = true

        let sourceLabel = NSTextField(labelWithString: sourceURL?.lastPathComponent ?? "Vellum")
        sourceLabel.toolTip = sourceURL?.path
        sourceLabel.lineBreakMode = .byTruncatingMiddle
        sourceLabel.maximumNumberOfLines = 1
        sourceLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 285).isActive = true
        let sourceRow = NSStackView(views: [makeLabel(english ? "Document:" : "文档："), sourceLabel])
        let formatRow = NSStackView(views: [makeLabel(english ? "Format:" : "格式："), formatPopup])
        let scopeRow = NSStackView(views: [makeLabel(english ? "Pages:" : "范围："), scopeLabel])
        resolutionRow = NSStackView(views: [makeLabel(english ? "Resolution:" : "分辨率："), resolutionPopup])
        let least = NSTextField(labelWithString: english ? "Least" : "最低")
        let best = NSTextField(labelWithString: english ? "Best" : "最佳")
        least.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        best.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        qualityRow = NSStackView(views: [makeLabel(english ? "Quality:" : "品质："), least, qualitySlider, best])

        let stack = NSStackView(views: [sourceRow, formatRow, scopeRow, resolutionRow, qualityRow])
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
        let current = format
        scopeLabel.stringValue = current == .pdf ? pdfScope : imageScope
        resolutionRow.isHidden = current == .pdf
        qualityRow.isHidden = !current.supportsQuality
        panel?.allowedContentTypes = [current.contentType]
        if let panel {
            let base = (panel.nameFieldStringValue as NSString).deletingPathExtension
            panel.nameFieldStringValue = base + "." + (current.contentType.preferredFilenameExtension ?? "pdf")
        }
    }
}

extension ReaderState {
    /// Unified modal save-panel runner shared across Markdown notes, extracted pages, and anonymized PDF exports.
    func runModalSaveExport(
        defaultFilename: String,
        contentType: UTType,
        failureZhPrefix: String = "导出失败",
        failureEnPrefix: String = "Export failed",
        writeAndFormatToast: (URL) throws -> (zh: String, en: String)
    ) {
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = defaultFilename
        panel.allowedContentTypes = [contentType]
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        let s = AppSettings.shared
        do {
            let msg = try writeAndFormatToast(dest)
            showToast(s.t(msg.zh, msg.en))
        } catch {
            showToast(s.t("\(failureZhPrefix)：\(error.localizedDescription)", "\(failureEnPrefix): \(error.localizedDescription)"), isError: true)
        }
    }

    public func exportDocument() {
        guard let doc = document else { return }
        let imagePages = effectivePageTargets()
        let s = AppSettings.shared
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = (fileURL?.deletingPathExtension().lastPathComponent ?? "Vellum") + ".pdf"
        panel.allowedContentTypes = [.pdf]
        panel.title = s.t("导出", "Export")
        let accessory = ExportAccessoryController(
            panel: panel, sourceURL: fileURL, pageCount: doc.pageCount, imagePages: imagePages, english: s.isEnglish
        )
        panel.accessoryView = accessory.view

        let complete: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            self.performExport(doc: doc, to: url, format: accessory.format, imagePages: imagePages, dpi: accessory.dpi, quality: accessory.quality)
        }
        if let window = pdfView?.window, window.attachedSheet == nil {
            panel.beginSheetModal(for: window, completionHandler: complete)
        } else {
            complete(panel.runModal())
        }
    }

    private func performExport(doc: PDFDocument, to url: URL, format: ExportFormat, imagePages: [Int], dpi: CGFloat, quality: Double) {
        let s = AppSettings.shared
        if format == .pdf {
            do {
                try VellumFileSafety.atomicWriteValidatedDocument(doc, to: url)
                showToast(s.t("已导出 \(url.lastPathComponent)", "Exported \(url.lastPathComponent)"))
            } catch {
                showToast(s.t("导出失败：\(error.localizedDescription)", "Export failed: \(error.localizedDescription)"), isError: true)
            }
            return
        }

        let base = url.deletingPathExtension()
        let ext = url.pathExtension.isEmpty ? (format.contentType.preferredFilenameExtension ?? "png") : url.pathExtension
        let written = imagePages.reduce(into: 0) { count, index in
            guard let page = doc.page(at: index) else { return }
            let dest = imagePages.count == 1
                ? url
                : base.deletingLastPathComponent().appendingPathComponent("\(base.lastPathComponent)-\(index + 1)").appendingPathExtension(ext)
            if Self.writeImage(of: page, to: dest, format: format, dpi: dpi, quality: quality) { count += 1 }
        }
        if written == imagePages.count, written > 0 {
            showToast(written == 1
                ? s.t("已导出 \(url.lastPathComponent)", "Exported \(url.lastPathComponent)")
                : s.t("已导出 \(written) 页图像", "Exported \(written) page images"))
        } else {
            showToast(s.t("导出失败", "Export failed"), isError: true)
        }
    }

    static func writeImage(of page: PDFPage, to url: URL, format: ExportFormat, dpi: CGFloat, quality: Double) -> Bool {
        guard let rendered = PageStructuralOps.renderUprightCGImage(page: page, scale: dpi / 72.0, includeAnnotations: true) else {
            return false
        }
        let encoded = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(encoded as CFMutableData, format.contentType.identifier as CFString, 1, nil) else {
            return false
        }
        var props: [CFString: Any] = [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi]
        if format.supportsQuality { props[kCGImageDestinationLossyCompressionQuality] = quality }
        CGImageDestinationAddImage(dest, rendered.image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return false }
        return (try? VellumFileSafety.atomicWriteValidatedBytes(encoded as Data, allowedExtensions: format.allowedExtensions, to: url)) != nil
    }
}
