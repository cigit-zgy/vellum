import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import VellumCore

private struct CompressionPackaging: Equatable, Sendable {
    let selectedFormat: VellumArchiveFormat
    let hasPrimaryDocument: Bool
    let attachments: [URL]

    var allowsSingleFile: Bool { hasPrimaryDocument && attachments.isEmpty }

    var format: VellumArchiveFormat {
        selectedFormat == .none && !allowsSingleFile ? .zip : selectedFormat
    }
}

private struct CompressionJobSpec: Equatable, Sendable {
    let sourceURL: URL?
    let kind: VellumDocumentKind
    let pdfSnapshotData: Data?
    let svgText: String?
    let markdownNotes: String?
    let pdfTier: PDFCompressionTier
    let stripPDFMetadata: Bool
    let assetFormat: AssetCompressionFormat
    let dimensionCap: AssetDimensionCap
    let lossyQualityBucket: Int
    let svgDecimals: Int
    let includeNotesInArchive: Bool
    let packaging: CompressionPackaging
}

/// Unified Document, Scientific Figure (PSD/TIFF/PNG/JPEG/WebP/SVG) & Submission Archive Compression Studio (`⌥⌘C`).
public struct CompressionSheetView: View {
    @ObservedObject var workspace: WorkspaceController
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.dismiss) private var dismiss

    @State private var pdfTier: PDFCompressionTier = .journal300DPI
    @State private var stripPDFMetadata: Bool = false
    @State private var assetFormat: AssetCompressionFormat = .pngQuantized8Bit
    @State private var dimensionCap: AssetDimensionCap = .original
    @State private var lossyQuality: Double = 0.84
    @State private var svgDecimals: Int = 2
    @State private var selectedArchiveFormat: VellumArchiveFormat = .none
    @State private var includeNotesInArchive: Bool = true
    @State private var extraAttachmentURLs: [URL] = []

    @State private var completedJob: (packaging: CompressionPackaging, artifact: CompressionArtifactResult)?
    @State private var isComputing: Bool = false
    @State private var computeGeneration: Int = 0
    @State private var errorMessage: String? = nil

    public init(workspace: WorkspaceController) {
        self.workspace = workspace
    }

    private var state: ReaderState { workspace.focusedState }

    private var hasPrimaryDocument: Bool {
        state.document != nil || state.assetImage != nil || state.svgSourceText != nil
    }

    private var packaging: CompressionPackaging {
        CompressionPackaging(selectedFormat: selectedArchiveFormat, hasPrimaryDocument: hasPrimaryDocument, attachments: extraAttachmentURLs)
    }

    private var cachedResult: CompressionArtifactResult? {
        guard let completedJob, completedJob.packaging == packaging else { return nil }
        return completedJob.artifact
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerRow

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    metricsPreviewRow

                    if state.document != nil {
                        pdfCompressionSection
                    } else if state.svgSourceText != nil {
                        svgCompressionSection
                    } else if state.assetImage != nil {
                        assetCompressionSection
                    }

                    archivePackagingSection
                }
            }
            .frame(maxHeight: 380)

            if let err = errorMessage {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.orange)
            }

            Divider()

            HStack {
                Button(settings.t("关闭", "Close")) { dismiss() }
                Spacer()
                Button {
                    saveCompressedOutput()
                } label: {
                    Label(
                        packaging.format == .none
                            ? settings.t("导出压缩文件…", "Save Compressed File…")
                            : settings.t("导出压缩归档包…", "Save Compressed Archive…"),
                        systemImage: packaging.format == .none ? "arrow.down.doc.fill" : "archivebox.fill"
                    )
                }
                .buttonStyle(.borderedProminent)
                .disabled(isComputing || cachedResult == nil)
            }
        }
        .padding(18)
        .frame(width: 500)
        .onAppear {
            initializeSmartDefaults()
            triggerRecompute()
        }
        .onChange(of: pdfTier) { _, _ in triggerRecompute() }
        .onChange(of: stripPDFMetadata) { _, _ in triggerRecompute() }
        .onChange(of: assetFormat) { _, _ in triggerRecompute() }
        .onChange(of: dimensionCap) { _, _ in triggerRecompute() }
        .onChange(of: Int((lossyQuality * 20).rounded())) { _, _ in triggerRecompute() }
        .onChange(of: svgDecimals) { _, _ in triggerRecompute() }
        .onChange(of: includeNotesInArchive) { _, _ in triggerRecompute() }
        .onChange(of: packaging) { _, _ in triggerRecompute() }
    }

    private var headerRow: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(settings.t("文档图表瘦身与投稿归档压缩", "Compress Document, Figures & Archive"))
                    .font(.system(size: 15, weight: .semibold))
                if let name = state.fileURL?.lastPathComponent {
                    Text(name).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                } else {
                    Text(settings.t("支持多文件一键归档为 .zip / .tar.gz / .tar.xz", "Package files into .zip / .tar.gz / .tar.xz"))
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button { dismiss() } label: {
                Image(systemName: "xmark.circle.fill").font(.system(size: 18)).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
    }

    private var metricsPreviewRow: some View {
        let origText = cachedResult.map { ByteCountFormatter.string(fromByteCount: $0.originalBytes, countStyle: .file) } ?? "—"
        let compText = isComputing
            ? settings.t("计算中…", "Computing…")
            : (cachedResult.map { ByteCountFormatter.string(fromByteCount: $0.compressedBytes, countStyle: .file) } ?? "—")
        let ratioInfo: (text: String, positive: Bool) = {
            if isComputing { return ("…", true) }
            guard let res = cachedResult, res.originalBytes > 0 else { return ("—", true) }
            let pct = res.savedPercent
            if pct >= 0.05 {
                return (String(format: "-%.1f%%", pct), true)
            } else if abs(pct) < 0.05 {
                return (settings.t("已达最优", "Optimal"), true)
            } else {
                return (String(format: "+%.1f%%", -pct), false)
            }
        }()

        return HStack(spacing: 10) {
            metricBox(settings.t("原始总大小", "Original Size"), origText, accent: .primary)
            metricBox(settings.t("压缩后预估", "Compressed Size"), compText, accent: .primary)
            metricBox(settings.t("体积变化", "Savings"), ratioInfo.text, accent: ratioInfo.positive ? .green : .orange)
        }
    }

    private var pdfCompressionSection: some View {
        sectionCard(settings.t("学术 PDF 分级压缩（保留矢量文字与交叉链接）", "PDF Compression Profile (Preserves Vector Text & Links)")) {
            Picker(settings.t("压缩档位", "Profile"), selection: $pdfTier) {
                ForEach(PDFCompressionTier.allCases) { tier in
                    Text(tier.label(english: settings.isEnglish)).tag(tier)
                }
            }
            .pickerStyle(.menu)

            Toggle(
                settings.t("同时剥离作者与编辑器身份元数据", "Strip identifying Author & Creator metadata"),
                isOn: $stripPDFMetadata
            )
            .font(.system(size: 12))
        }
    }

    private var assetCompressionSection: some View {
        sectionCard(settings.t("科研图表与 PSD 成品压缩", "Scientific Figure & PSD Compression")) {
            Picker(settings.t("输出格式", "Output Format"), selection: $assetFormat) {
                ForEach(AssetCompressionFormat.allCases) { fmt in
                    Text(fmt.label(english: settings.isEnglish)).tag(fmt)
                }
            }
            .pickerStyle(.menu)

            Picker(settings.t("长边上限", "Max Dimension"), selection: $dimensionCap) {
                ForEach(AssetDimensionCap.allCases) { cap in
                    Text(cap.label(english: settings.isEnglish)).tag(cap)
                }
            }
            .pickerStyle(.menu)

            if assetFormat.supportsQualitySlider {
                HStack(spacing: 8) {
                    Text(settings.t("压缩品质", "Quality"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Slider(value: $lossyQuality, in: 0.35...0.98)
                    Text("\(Int((lossyQuality * 100).rounded()))%")
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .frame(width: 40, alignment: .trailing)
                }
            }
        }
    }

    private var svgCompressionSection: some View {
        sectionCard(settings.t("SVG 矢量无损精简", "Lossless SVG Vector Minification")) {
            HStack {
                Text(settings.t("坐标小数保留位数", "Coordinate Decimal Precision"))
                    .font(.system(size: 12))
                Spacer()
                Picker("", selection: $svgDecimals) {
                    Text("1").tag(1)
                    Text("2").tag(2)
                    Text("3").tag(3)
                    Text("4").tag(4)
                }
                .pickerStyle(.segmented)
                .frame(width: 140)
            }
            Text(settings.t("自动剥离 XML 注释、Illustrator / Inkscape 私有元数据与冗余空白，完整保留文本与矢量路径。", "Strips XML comments, Illustrator / Inkscape private metadata, and redundant whitespace while keeping all text and vector paths intact."))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }

    private var archivePackagingSection: some View {
        sectionCard(settings.t("投稿归档打包", "Archive Packaging")) {
            Picker(settings.t("输出封装", "Container"), selection: Binding(
                get: { packaging.format },
                set: { selectedArchiveFormat = $0 }
            )) {
                ForEach(VellumArchiveFormat.allCases.filter { $0 != .none || packaging.allowsSingleFile }) { fmt in
                    Text(fmt.label(english: settings.isEnglish)).tag(fmt)
                }
            }
            .pickerStyle(.segmented)

            if hasPrimaryDocument && !extraAttachmentURLs.isEmpty {
                Text(settings.t("随附文件需一起打包。移除随附文件后可单文件直出。", "Companion files require an archive. Remove them to export a single file."))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            if packaging.format != .none, state.document != nil, !state.annotations.isEmpty {
                Toggle(
                    settings.t("在压缩包内附带当前批注摘录 (.md)", "Include Markdown annotation notes (.md) in archive"),
                    isOn: $includeNotesInArchive
                )
                .font(.system(size: 12))
            }

            HStack {
                Text(settings.t("随附文件（\(extraAttachmentURLs.count) 项）", "Companion Files (\(extraAttachmentURLs.count))"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    promptAddCompanionFiles()
                } label: {
                    Label(settings.t("添加文件…", "Add Files…"), systemImage: "plus")
                        .font(.system(size: 11.5))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if !extraAttachmentURLs.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(extraAttachmentURLs, id: \.path) { url in
                        HStack(spacing: 6) {
                            Image(systemName: "doc")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                            Text(url.lastPathComponent)
                                .font(.system(size: 11.5))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Button {
                                extraAttachmentURLs.removeAll { $0.path == url.path }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    private func initializeSmartDefaults() {
        if state.document != nil {
            pdfTier = .journal300DPI
        } else if state.documentKind == .psd {
            assetFormat = .pngQuantized8Bit
        } else if state.documentKind == .rasterImage {
            let ext = state.fileURL?.pathExtension.lowercased() ?? ""
            if ext == "tif" || ext == "tiff" {
                assetFormat = .tiffLZW
            } else if ext == "jpg" || ext == "jpeg" {
                assetFormat = .jpeg
            } else {
                assetFormat = .pngQuantized8Bit
            }
        }
    }

    private func promptAddCompanionFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            for u in panel.urls where !extraAttachmentURLs.contains(where: { $0.path == u.path }) {
                extraAttachmentURLs.append(u)
            }
        }
    }

    private func buildJobSpec() -> CompressionJobSpec {
        let pdfBytes: Data? = state.document.flatMap { doc in
            if state.hasUnsavedAnnotations {
                return doc.dataRepresentation()
            }
            return (state.fileURL.flatMap { try? Data(contentsOf: $0) }) ?? doc.dataRepresentation()
        }
        let notesText: String? = (!state.annotations.isEmpty) ? {
            let title = state.fileURL?.deletingPathExtension().lastPathComponent ?? "Vellum"
            return AnnotationEngine.exportMarkdown(title: title, items: state.annotations, english: settings.isEnglish)
        }() : nil

        return CompressionJobSpec(
            sourceURL: state.fileURL,
            kind: state.documentKind,
            pdfSnapshotData: pdfBytes,
            svgText: state.svgSourceText,
            markdownNotes: notesText,
            pdfTier: pdfTier,
            stripPDFMetadata: stripPDFMetadata,
            assetFormat: assetFormat,
            dimensionCap: dimensionCap,
            lossyQualityBucket: Int((lossyQuality * 100).rounded()),
            svgDecimals: svgDecimals,
            includeNotesInArchive: includeNotesInArchive,
            packaging: packaging
        )
    }

    private func triggerRecompute() {
        computeGeneration &+= 1
        let token = computeGeneration
        completedJob = nil
        let spec = buildJobSpec()
        guard spec.packaging.hasPrimaryDocument || !spec.packaging.attachments.isEmpty else {
            isComputing = false
            errorMessage = nil
            return
        }

        isComputing = true
        errorMessage = nil
        let isEng = settings.isEnglish

        Task.detached(priority: .userInitiated) {
            let computed = Self.executeCompressionJob(spec)
            await MainActor.run {
                guard computeGeneration == token else { return }
                isComputing = false
                if let computed {
                    completedJob = (spec.packaging, computed)
                } else {
                    errorMessage = isEng ? "Unable to compress the selected input." : "无法压缩当前输入文件。"
                }
            }
        }
    }

    nonisolated private static func executeCompressionJob(_ spec: CompressionJobSpec) -> CompressionArtifactResult? {
        let archiveFormat = spec.packaging.format
        var entries: [ArchiveEntryItem] = []
        var totalOriginalBytes: Int64 = 0
        let baseStem = spec.sourceURL?.deletingPathExtension().lastPathComponent ?? "Vellum-Archive"

        var singleData: Data?
        var singleFilename = "\(baseStem)-compressed.bin"
        var singleExts: Set<String> = ["bin"]
        var singleUTType: UTType = .data

        if spec.packaging.hasPrimaryDocument {
            let diskSize = spec.sourceURL
                .flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.size] as? NSNumber }?
                .int64Value

            if let pdfBytes = spec.pdfSnapshotData {
                totalOriginalBytes += diskSize ?? Int64(pdfBytes.count)
                guard let outPDF = VellumCompressionEngine.compressPDF(
                    data: pdfBytes,
                    tier: spec.pdfTier,
                    stripIdentifyingMetadata: spec.stripPDFMetadata
                ) else {
                    return nil
                }
                let fname = "\(baseStem)-compressed.pdf"
                singleData = outPDF
                singleFilename = fname
                singleExts = ["pdf"]
                singleUTType = .pdf
                entries.append(ArchiveEntryItem(filename: fname, data: outPDF))

                if archiveFormat != .none, spec.includeNotesInArchive, let md = spec.markdownNotes {
                    let mdData = Data(md.utf8)
                    entries.append(ArchiveEntryItem(filename: "\(baseStem)-notes.md", data: mdData))
                }
            } else if spec.kind == .svg, let rawSVG = spec.svgText {
                let rawBytes = Data(rawSVG.utf8)
                totalOriginalBytes += diskSize ?? Int64(rawBytes.count)
                let minified = VellumCompressionEngine.minifySVG(rawSVG, coordinateDecimals: spec.svgDecimals)
                let outSVG = Data(minified.utf8)
                let fname = "\(baseStem)-minified.svg"
                singleData = outSVG
                singleFilename = fname
                singleExts = ["svg"]
                singleUTType = .svg
                entries.append(ArchiveEntryItem(filename: fname, data: outSVG))
            } else if let srcURL = spec.sourceURL {
                totalOriginalBytes += diskSize ?? 0
                let quality = Double(spec.lossyQualityBucket) / 100.0
                guard let outImg = try? VellumCompressionEngine.compressRasterOrPSDAsset(
                    from: srcURL,
                    format: spec.assetFormat,
                    dimensionCap: spec.dimensionCap,
                    quality: quality
                ) else {
                    return nil
                }
                let fname = "\(baseStem)-compressed.\(spec.assetFormat.preferredExtension)"
                singleData = outImg
                singleFilename = fname
                singleExts = spec.assetFormat.allowedExtensions
                singleUTType = spec.assetFormat.contentType
                entries.append(ArchiveEntryItem(filename: fname, data: outImg))
            }
        }

        for extraURL in spec.packaging.attachments {
            guard let extraData = try? Data(contentsOf: extraURL) else { return nil }
            totalOriginalBytes += Int64(extraData.count)
            entries.append(ArchiveEntryItem(filename: extraURL.lastPathComponent, data: extraData))
        }

        if archiveFormat == .none {
            guard let out = singleData else { return nil }
            return CompressionArtifactResult(
                data: out,
                suggestedFilename: singleFilename,
                allowedExtensions: singleExts,
                contentType: singleUTType,
                originalBytes: max(Int64(out.count), totalOriginalBytes),
                compressedBytes: Int64(out.count)
            )
        }

        guard let archiveBytes = VellumCompressionEngine.buildArchive(entries: entries, format: archiveFormat) else {
            return nil
        }
        let archiveName = "\(baseStem)-bundle.\(archiveFormat.fileSuffix)"
        return CompressionArtifactResult(
            data: archiveBytes,
            suggestedFilename: archiveName,
            allowedExtensions: archiveFormat.allowedExtensions,
            contentType: archiveFormat.contentType,
            originalBytes: totalOriginalBytes,
            compressedBytes: Int64(archiveBytes.count)
        )
    }

    private func saveCompressedOutput() {
        guard !isComputing, let artifact = cachedResult else { return }
        state.runModalSaveExport(
            defaultFilename: artifact.suggestedFilename,
            contentType: artifact.contentType,
            failureZhPrefix: "压缩导出失败",
            failureEnPrefix: "Compression export failed"
        ) { dest in
            try VellumFileSafety.atomicWriteValidatedBytes(artifact.data, allowedExtensions: artifact.allowedExtensions, to: dest)
            let sizeStr = ByteCountFormatter.string(fromByteCount: artifact.compressedBytes, countStyle: .file)
            let pctStr = artifact.savedPercent >= 0.1 ? String(format: "（节省 %.1f%%）", artifact.savedPercent) : ""
            let pctStrEn = artifact.savedPercent >= 0.1 ? String(format: " (-%.1f%%)", artifact.savedPercent) : ""
            return ("已导出 \(dest.lastPathComponent) · \(sizeStr)\(pctStr)", "Saved \(dest.lastPathComponent) · \(sizeStr)\(pctStrEn)")
        }
        dismiss()
    }

    private func metricBox(_ title: String, _ value: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 11)).foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(accent)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func sectionCard<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(11)
        .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
