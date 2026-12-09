import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// Thread-safe Retina thumbnail cache rendering cooperatively on `@MainActor`
/// (strictly honoring CoreGraphics/PDFKit main-thread safety while keeping scrolling smooth via NSCache + Task.yield).
@MainActor
final class ThumbnailImageCache {
    static let shared = ThumbnailImageCache()
    private let cache = NSCache<NSString, NSImage>()

    /// Weak-keyed per-document identity: ObjectIdentifier can be reused after a document
    /// deallocates, which used to serve a previous document's thumbnails.
    private let identities = NSMapTable<PDFDocument, NSString>(keyOptions: .weakMemory, valueOptions: .strongMemory)

    private init() {
        cache.countLimit = 500
    }

    static func docKey(_ doc: PDFDocument) -> String {
        if let existing = shared.identities.object(forKey: doc) { return existing as String }
        let fresh = UUID().uuidString as NSString
        shared.identities.setObject(fresh, forKey: doc)
        return fresh as String
    }

    func cachedThumbnail(docID: String, mutationToken: Int, index: Int, rotation: Int, pixelWidth: CGFloat) -> NSImage? {
        let bucket = max(80, Int((pixelWidth / 40.0).rounded()) * 40)
        let key = "\(docID)-\(mutationToken)-\(index)-\(rotation)-\(bucket)" as NSString
        return cache.object(forKey: key)
    }

    func loadThumbnailCooperative(for page: PDFPage, docID: String, mutationToken: Int, index: Int, pixelWidth: CGFloat) async -> NSImage? {
        let bucket = max(80, Int((pixelWidth / 40.0).rounded()) * 40)
        let rot = page.rotation
        let key = "\(docID)-\(mutationToken)-\(index)-\(rot)-\(bucket)" as NSString
        if let hit = cache.object(forKey: key) {
            return hit
        }
        await Task.yield()
        guard !Task.isCancelled else { return nil }
        let targetSize = CGSize(width: CGFloat(bucket) * 2.0, height: CGFloat(bucket) * 2.8)
        let rendered = page.thumbnail(of: targetSize, for: .cropBox)
        guard !Task.isCancelled else { return nil }
        cache.setObject(rendered, forKey: key)
        return rendered
    }
}

/// Ordered multi-file URL loader ensuring dropped Finder PDFs insert in exact original drag order in one undo step.
@MainActor
func loadOrderedPDFURLs(from providers: [NSItemProvider]) async -> [URL] {
    let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
    guard !fileProviders.isEmpty else { return [] }
    var results: [URL] = []
    for provider in fileProviders {
        let url: URL? = await withCheckedContinuation { cont in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let data = item as? Data,
                   let parsed = URL(dataRepresentation: data, relativeTo: nil),
                   parsed.pathExtension.lowercased() == "pdf" {
                    cont.resume(returning: parsed)
                } else if let parsed = item as? URL, parsed.pathExtension.lowercased() == "pdf" {
                    cont.resume(returning: parsed)
                } else {
                    cont.resume(returning: nil)
                }
            }
        }
        if let url { results.append(url) }
    }
    return results
}

private struct ContactSheetCardImage: View {
    let doc: PDFDocument
    let page: PDFPage
    let index: Int
    let mutationToken: Int
    let cardWidth: CGFloat
    let isSelected: Bool
    let dropSide: DropInsertSide?

    @State private var image: NSImage? = nil

    var body: some View {
        let taskKey = "\(ThumbnailImageCache.docKey(doc))-\(mutationToken)-\(index)-\(page.rotation)-\(Int(cardWidth))"
        ZStack(alignment: .topTrailing) {
            Group {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                } else {
                    RoundedRectangle(cornerRadius: VellumPalette.Radius.small, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                        .aspectRatio(0.72, contentMode: .fit)
                }
            }
            .frame(maxWidth: cardWidth, maxHeight: cardWidth * 1.42)
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: VellumPalette.Radius.small, style: .continuous))
            .shadow(color: .black.opacity(isSelected ? 0.28 : 0.16), radius: isSelected ? 10 : 5, y: 3)
            .overlay(
                RoundedRectangle(cornerRadius: VellumPalette.Radius.small, style: .continuous)
                    .strokeBorder(
                        dropSide != nil ? VellumPalette.accentColor : (isSelected ? VellumPalette.accentColor : Color.primary.opacity(0.12)),
                        lineWidth: dropSide != nil ? 2.6 : (isSelected ? 2.4 : 0.7)
                    )
            )

            if isSelected {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(.white, VellumPalette.accentColor)
                    .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                    .offset(x: 6, y: -6)
            }
        }
        .overlay(alignment: .leading) {
            if dropSide == .before {
                RoundedRectangle(cornerRadius: 2)
                    .fill(VellumPalette.accentColor)
                    .frame(width: 4)
                    .offset(x: -10)
            }
        }
        .overlay(alignment: .trailing) {
            if dropSide == .after {
                RoundedRectangle(cornerRadius: 2)
                    .fill(VellumPalette.accentColor)
                    .frame(width: 4)
                    .offset(x: 10)
            }
        }
        .onAppear {
            if let hit = ThumbnailImageCache.shared.cachedThumbnail(
                docID: ThumbnailImageCache.docKey(doc),
                mutationToken: mutationToken,
                index: index,
                rotation: page.rotation,
                pixelWidth: cardWidth
            ) {
                image = hit
            }
        }
        .task(id: taskKey) {
            let loaded = await ThumbnailImageCache.shared.loadThumbnailCooperative(
                for: page,
                docID: ThumbnailImageCache.docKey(doc),
                mutationToken: mutationToken,
                index: index,
                pixelWidth: cardWidth
            )
            if !Task.isCancelled, let loaded {
                image = loaded
            }
        }
    }
}

enum DropInsertSide: Equatable {
    case before
    case after
}

struct PageDropIndicator: Equatable {
    let index: Int
    let side: DropInsertSide
}

/// PDF Expert-style Contact Sheet / Page Thumbnails manager grid:
/// - Click / Cmd+Click multi-select / Shift+Click range select / Cmd+A select all
/// - Verified payload drag-reorder with before/after drop slots (supports moving to the very end!)
/// - Ordered batch Finder PDF drop
/// - Live observable PDFPageClipboard for Paste button
public struct PageThumbnailsView: View {
    @ObservedObject var state: ReaderState
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var clipboard = PDFPageClipboard.shared
    @Environment(\.colorScheme) private var colorScheme

    let onCloseContactSheet: () -> Void

    @State private var cardWidth: Double = 164
    @State private var dropIndicator: PageDropIndicator? = nil

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: cardWidth, maximum: cardWidth + 32), spacing: 20, alignment: .top)]
    }

    public var body: some View {
        VStack(spacing: 0) {
            actionHeaderBar
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

            Rectangle()
                .fill(VellumPalette.hairlineBorder(colorScheme))
                .frame(height: 0.5)

            ScrollView {
                if let doc = state.document, doc.pageCount > 0 {
                    LazyVGrid(columns: columns, spacing: 24) {
                        ForEach(0..<doc.pageCount, id: \.self) { idx in
                            if let page = doc.page(at: idx) {
                                thumbnailCard(doc: doc, page: page, index: idx)
                            }
                        }
                    }
                    .padding(24)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        state.clearThumbnailSelection()
                    }
                }
            }
            .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                handleExternalPDFDrop(providers, at: state.pageCount)
            }
        }
        .background(VellumPalette.canvasBackground(colorScheme))
    }

    // MARK: - Action Bar

    private var actionHeaderBar: some View {
        HStack(spacing: 10) {
            VellumGlassGroup(spacing: 6) {
                HStack(spacing: 4) {
                    toolbarActionButton(
                        title: settings.t("插入空白页", "Insert Blank Page"),
                        icon: "doc.badge.plus",
                        disabled: state.document == nil
                    ) {
                        state.insertBlankPage()
                    }

                    toolbarActionButton(
                        title: settings.t("追加文件", "Append File"),
                        icon: "folder.badge.plus",
                        disabled: state.document == nil
                    ) {
                        state.promptAppendPDFFile()
                    }

                    Divider().frame(height: 18).padding(.horizontal, 2)

                    toolbarActionButton(
                        title: settings.t("旋转", "Rotate"),
                        icon: "rotate.right",
                        disabled: state.selectedPageIndices.isEmpty
                    ) {
                        state.rotateSelectedPages(by: 90)
                    }

                    toolbarActionButton(
                        title: settings.t("复制", "Copy"),
                        icon: "doc.on.doc",
                        disabled: state.selectedPageIndices.isEmpty
                    ) {
                        state.copySelectedPages()
                    }

                    toolbarActionButton(
                        title: settings.t("粘贴", "Paste"),
                        icon: "doc.on.clipboard",
                        disabled: !clipboard.hasPages
                    ) {
                        state.pasteCopiedPages()
                    }

                    toolbarActionButton(
                        title: settings.t("提取", "Extract"),
                        icon: "arrow.up.doc",
                        disabled: state.selectedPageIndices.isEmpty
                    ) {
                        state.extractSelectedPages()
                    }

                    toolbarActionButton(
                        title: settings.t("删除", "Delete"),
                        icon: "trash",
                        tint: .red,
                        disabled: state.selectedPageIndices.isEmpty || state.selectedPageIndices.count >= state.pageCount
                    ) {
                        state.deleteSelectedPages()
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .vellumGlassRounded(VellumPalette.Radius.medium, interactive: true)
            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                if !state.selectedPageIndices.isEmpty {
                    Text(settings.t("已选 \(state.selectedPageIndices.count) 页", "\(state.selectedPageIndices.count) selected"))
                        .font(.system(size: 11.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(VellumPalette.accentColor)
                }

                Button(state.selectedPageIndices.count == state.pageCount
                       ? settings.t("取消全选", "Deselect")
                       : settings.t("全选", "Select All")) {
                    if state.selectedPageIndices.count == state.pageCount {
                        state.clearThumbnailSelection()
                    } else {
                        state.selectAllThumbnails()
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Slider(value: $cardWidth, in: 120...240, step: 12)
                    .frame(width: 82)
                    .help(settings.t("调整缩略图大小", "Resize thumbnails"))

                Button(settings.t("完成", "Done")) {
                    onCloseContactSheet()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
    }

    @ViewBuilder
    private func toolbarActionButton(
        title: String,
        icon: String,
        tint: Color = .primary,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 12.5, weight: .medium))
                Text(title)
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(disabled ? Color.secondary.opacity(0.45) : tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(RoundedRectangle(cornerRadius: VellumPalette.Radius.small, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    // MARK: - Individual Page Card

    private func thumbnailCard(doc: PDFDocument, page: PDFPage, index: Int) -> some View {
        let isSelected = state.selectedPageIndices.contains(index)
        let isCurrent = state.currentPageIndex == index
        let side = (dropIndicator?.index == index) ? dropIndicator?.side : nil
        let docToken = "\(ObjectIdentifier(doc).hashValue)-\(state.pageMutationToken)"

        return VStack(spacing: 8) {
            ContactSheetCardImage(
                doc: doc,
                page: page,
                index: index,
                mutationToken: state.pageMutationToken,
                cardWidth: cardWidth,
                isSelected: isSelected,
                dropSide: side
            )

            Text("\(index + 1)")
                .font(.system(size: 12, weight: isSelected || isCurrent ? .semibold : .regular, design: .monospaced))
                .foregroundStyle(isSelected ? VellumPalette.onAccentColor : (isCurrent ? VellumPalette.accentColor : .secondary))
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(
                    isSelected ? VellumPalette.accentColor : (isCurrent ? VellumPalette.accentColor.opacity(0.14) : Color.clear),
                    in: RoundedRectangle(cornerRadius: VellumPalette.Radius.small, style: .continuous)
                )
        }
        .padding(6)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            state.jumpToPage(index + 1)
            onCloseContactSheet()
        }
        .onTapGesture {
            let flags = NSEvent.modifierFlags
            state.selectThumbnail(
                index: index,
                commandPressed: flags.contains(.command),
                shiftPressed: flags.contains(.shift)
            )
        }
        .onDrag {
            if !state.selectedPageIndices.contains(index) {
                state.selectThumbnail(index: index, commandPressed: false, shiftPressed: false)
            }
            let payload = "vellum-page|\(docToken)|\(index)"
            return NSItemProvider(object: payload as NSString)
        }
        .onDrop(of: [.plainText, .fileURL], delegate: PageCardDropDelegate(
            targetIndex: index,
            cardWidth: cardWidth,
            expectedDocToken: docToken,
            state: state,
            dropIndicator: $dropIndicator
        ))
        .contextMenu {
            Button {
                state.insertBlankPage(at: index)
            } label: {
                Label(settings.t("在之前插入空白页", "Insert Blank Page Before"), systemImage: "doc.badge.plus")
            }

            Button {
                state.insertBlankPage(at: index + 1)
            } label: {
                Label(settings.t("在之后插入空白页", "Insert Blank Page After"), systemImage: "doc.badge.plus")
            }

            Button {
                state.promptAppendPDFFile(at: index + 1)
            } label: {
                Label(settings.t("在之后插入文档…", "Append File After…"), systemImage: "folder.badge.plus")
            }

            Divider()

            Button {
                ensureTargetSelected(index)
                state.rotateSelectedPages(by: 90)
            } label: {
                Label(settings.t("顺时针旋转 90°", "Rotate Clockwise 90°"), systemImage: "rotate.right")
            }

            Button {
                ensureTargetSelected(index)
                state.rotateSelectedPages(by: -90)
            } label: {
                Label(settings.t("逆时针旋转 90°", "Rotate Counter-Clockwise 90°"), systemImage: "rotate.left")
            }

            Divider()

            Button {
                ensureTargetSelected(index)
                state.copySelectedPages()
            } label: {
                Label(settings.t("复制页面", "Copy Pages"), systemImage: "doc.on.doc")
            }

            Button {
                state.pasteCopiedPages(at: index + 1)
            } label: {
                Label(settings.t("粘贴页面到此之后", "Paste Pages After"), systemImage: "doc.on.clipboard")
            }
            .disabled(!clipboard.hasPages)

            Button {
                ensureTargetSelected(index)
                state.extractSelectedPages()
            } label: {
                Label(settings.t("提取为新文档…", "Extract as New PDF…"), systemImage: "arrow.up.doc")
            }

            Divider()

            Button(role: .destructive) {
                ensureTargetSelected(index)
                state.deleteSelectedPages()
            } label: {
                Label(settings.t("删除页面", "Delete Pages"), systemImage: "trash")
            }
            .disabled(state.pageCount <= 1)
        }
    }

    private func ensureTargetSelected(_ index: Int) {
        if !state.selectedPageIndices.contains(index) {
            state.selectThumbnail(index: index, commandPressed: false, shiftPressed: false)
        }
    }

    private func handleExternalPDFDrop(_ providers: [NSItemProvider], at index: Int?) -> Bool {
        guard providers.contains(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        Task { @MainActor in
            let urls = await loadOrderedPDFURLs(from: providers)
            if !urls.isEmpty {
                state.appendPDFFiles(urls, at: index)
            }
        }
        return true
    }
}

/// Payload-verified drop delegate: never relies on stale `@State` after an Esc-cancelled drag,
/// distinguishes left-half (`before`) vs right-half (`after`, allowing drop to the very end!),
/// and loads multi-file Finder drops in exact order.
@MainActor
private struct PageCardDropDelegate: DropDelegate {
    let targetIndex: Int
    let cardWidth: CGFloat
    let expectedDocToken: String
    let state: ReaderState
    @Binding var dropIndicator: PageDropIndicator?

    private func computeSide(for info: DropInfo) -> DropInsertSide {
        info.location.x > (cardWidth * 0.55) ? .after : .before
    }

    func dropEntered(info: DropInfo) {
        dropIndicator = PageDropIndicator(index: targetIndex, side: computeSide(for: info))
    }

    func dropExited(info: DropInfo) {
        if dropIndicator?.index == targetIndex {
            dropIndicator = nil
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let side = computeSide(for: info)
        if dropIndicator?.index != targetIndex || dropIndicator?.side != side {
            dropIndicator = PageDropIndicator(index: targetIndex, side: side)
        }
        if info.hasItemsConforming(to: [.plainText]) && !info.hasItemsConforming(to: [.fileURL]) {
            return DropProposal(operation: .move)
        }
        return DropProposal(operation: .copy)
    }

    func performDrop(info: DropInfo) -> Bool {
        let side = computeSide(for: info)
        let insertionSlot = (side == .after) ? (targetIndex + 1) : targetIndex
        dropIndicator = nil

        // 1. External Finder PDF file drop
        let fileProviders = info.itemProviders(for: [.fileURL])
        if !fileProviders.isEmpty {
            Task { @MainActor in
                let urls = await loadOrderedPDFURLs(from: fileProviders)
                if !urls.isEmpty {
                    state.appendPDFFiles(urls, at: insertionSlot)
                }
            }
            return true
        }

        // 2. Internal page reorder drop — verify actual dragged payload token matches this document & revision!
        let textProviders = info.itemProviders(for: [.plainText])
        guard let provider = textProviders.first else { return false }
        let expected = expectedDocToken
        let targetState = state
        provider.loadObject(ofClass: NSString.self) { object, _ in
            guard let raw = object as? String else { return }
            let parts = raw.split(separator: "|")
            guard parts.count == 3,
                  parts[0] == "vellum-page",
                  String(parts[1]) == expected,
                  let srcIdx = Int(parts[2]) else { return }
            Task { @MainActor in
                targetState.movePages(draggedSourceIndex: srcIdx, to: insertionSlot)
            }
        }
        return true
    }
}
