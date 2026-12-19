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

    private var bucketKeysByPage: [String: Set<Int>] = [:]

    func cachedThumbnail(docID: String, mutationToken: Int, index: Int, rotation: Int, pixelWidth: CGFloat) -> NSImage? {
        let bucket = max(80, Int((pixelWidth / 40.0).rounded()) * 40)
        let key = "\(docID)-\(mutationToken)-\(index)-\(rotation)-\(bucket)" as NSString
        return cache.object(forKey: key)
    }

    /// Returns the highest-resolution already-cached thumbnail for this page (0ms, zero rendering),
    /// so Contact Sheet cards & hero transitions display instantly without stalling animations.
    func anyCachedThumbnail(docID: String, mutationToken: Int, index: Int, rotation: Int) -> NSImage? {
        let pageKey = "\(docID)-\(mutationToken)-\(index)-\(rotation)"
        if let buckets = bucketKeysByPage[pageKey] {
            for bucket in buckets.sorted(by: >) {
                let key = "\(pageKey)-\(bucket)" as NSString
                if let hit = cache.object(forKey: key) {
                    return hit
                }
            }
        }
        for bucket in [240, 200, 160, 120, 80] {
            let key = "\(pageKey)-\(bucket)" as NSString
            if let hit = cache.object(forKey: key) {
                return hit
            }
        }
        return nil
    }

    func loadThumbnailCooperative(for page: PDFPage, docID: String, mutationToken: Int, index: Int, pixelWidth: CGFloat) async -> NSImage? {
        let bucket = max(80, Int((pixelWidth / 40.0).rounded()) * 40)
        let rot = page.rotation
        let pageKey = "\(docID)-\(mutationToken)-\(index)-\(rot)"
        let key = "\(pageKey)-\(bucket)" as NSString
        if let hit = cache.object(forKey: key) {
            return hit
        }
        await Task.yield()
        guard !Task.isCancelled else { return nil }
        let targetSize = CGSize(width: CGFloat(bucket) * 2.0, height: CGFloat(bucket) * 2.8)
        let rendered = page.thumbnail(of: targetSize, for: .cropBox)
        guard !Task.isCancelled else { return nil }
        cache.setObject(rendered, forKey: key)
        bucketKeysByPage[pageKey, default: []].insert(bucket)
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
    let isBeingDragged: Bool
    let deferThumbnailRendering: Bool

    @State private var image: NSImage? = nil

    var body: some View {
        let docID = ThumbnailImageCache.docKey(doc)
        let taskKey = "\(docID)-\(mutationToken)-\(index)-\(page.rotation)-\(Int(cardWidth))-\(deferThumbnailRendering)"
        let resolvedImage = image ?? ThumbnailImageCache.shared.anyCachedThumbnail(
            docID: docID,
            mutationToken: mutationToken,
            index: index,
            rotation: page.rotation
        )
        ZStack(alignment: .topTrailing) {
            Group {
                if let resolvedImage {
                    Image(nsImage: resolvedImage)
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
                        isSelected ? VellumPalette.accentColor : Color.primary.opacity(0.12),
                        lineWidth: isSelected ? 2.4 : 0.7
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
        .opacity(isBeingDragged ? 0.0 : 1.0)
        .onAppear {
            if let hit = ThumbnailImageCache.shared.anyCachedThumbnail(
                docID: docID,
                mutationToken: mutationToken,
                index: index,
                rotation: page.rotation
            ) {
                image = hit
            }
        }
        .task(id: taskKey) {
            // Never stall the 120fps Contact Sheet open/close animation with main-thread PDF rasterization.
            guard !deferThumbnailRendering else { return }
            let loaded = await ThumbnailImageCache.shared.loadThumbnailCooperative(
                for: page,
                docID: docID,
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
/// - Direct pointer drag-reorder with lifted stacked-card preview, live vertical insertion bar & edge auto-scroll
/// - Ordered batch Finder PDF drop
/// - Reports card frames in pane coordinate space for Apple Preview-style hero zoom transitions
public struct PageThumbnailsView: View {
    @ObservedObject var state: ReaderState
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var clipboard = PDFPageClipboard.shared
    @Environment(\.colorScheme) private var colorScheme

    let onCloseContactSheet: (Int?) -> Void
    var paneCoordSpaceName: String = "vellumReaderPaneSpace"
    var onCardFrameChanged: ((Int, CGRect) -> Void)? = nil
    var hiddenHeroIndex: Int? = nil
    var deferThumbnailRendering: Bool = false

    @State private var cardWidth: Double = 164

    // Apple Preview-style 2D live-reflow pointer drag state
    @State private var cardFrames: [Int: CGRect] = [:]
    @State private var dragBaseFrames: [Int: CGRect] = [:]
    @State private var dragBaseScrollY: CGFloat = 0
    @State private var dragScrollDeltaY: CGFloat = 0
    @State private var gridViewportSize: CGSize = .zero
    @State private var draggedIndices: [Int] = []
    @State private var dragLocation: CGPoint = .zero
    @State private var dragPreviewImage: NSImage? = nil
    @State private var dragPreviewSize: CGSize = CGSize(width: 120, height: 168)
    @State private var activeDropSlot: Int? = nil
    @State private var autoScroller = DragEdgeAutoScroller()

    private let gridCoordSpace = "vellumContactSheetGridSpace"

    private var isDraggingPages: Bool { !draggedIndices.isEmpty }

    private var shiftedBaseFrames: [Int: CGRect] {
        guard abs(dragScrollDeltaY) > 0.1 else { return dragBaseFrames }
        return dragBaseFrames.mapValues { $0.offsetBy(dx: 0, dy: -dragScrollDeltaY) }
    }

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: cardWidth, maximum: cardWidth + 32), spacing: 20, alignment: .top)]
    }

    public var body: some View {
        let currentBase = shiftedBaseFrames
        let liveOffsets: [Int: CGSize] = {
            guard isDraggingPages, let doc = state.document, let slot = activeDropSlot else { return [:] }
            return PageDragReflow.liveOffsets(
                pageCount: doc.pageCount,
                moving: draggedIndices,
                to: slot,
                baseFrames: currentBase,
                isGrid: true
            )
        }()

        VStack(spacing: 0) {
            actionHeaderBar
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

            Rectangle()
                .fill(VellumPalette.hairlineBorder(colorScheme))
                .frame(height: 0.5)

            ZStack(alignment: .topLeading) {
                ScrollViewReader { proxy in
                    ScrollView {
                        if let doc = state.document, doc.pageCount > 0 {
                            LazyVGrid(columns: columns, spacing: 24) {
                                ForEach(0..<doc.pageCount, id: \.self) { idx in
                                    if let page = doc.page(at: idx) {
                                        let cellOffset = liveOffsets[idx] ?? .zero
                                        thumbnailCard(doc: doc, page: page, index: idx, liveOffset: cellOffset)
                                            .id(idx)
                                    }
                                }
                            }
                            .padding(24)
                            .background(EnclosingScrollViewFinder { sv in
                                autoScroller.scrollView = sv
                            })
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if !isDraggingPages {
                                    state.clearThumbnailSelection()
                                }
                            }
                        }
                    }
                    .onAppear {
                        if state.currentPageIndex > 0 {
                            proxy.scrollTo(state.currentPageIndex, anchor: .center)
                        }
                    }
                    .onChange(of: state.pageMutationToken) { _, _ in
                        cancelActiveDrag()
                        cardFrames = [:]
                    }
                }
                .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                    handleExternalPDFDrop(providers, at: state.pageCount)
                }

                // Subtle Preview-style opened-gap landing outline while dragging in 2D grid
                if isDraggingPages,
                   let doc = state.document,
                   let slot = activeDropSlot,
                   let gapRect = PageDragReflow.landingGapRect(
                       pageCount: doc.pageCount,
                       moving: draggedIndices,
                       to: slot,
                       baseFrames: currentBase
                   ) {
                    RoundedRectangle(cornerRadius: VellumPalette.Radius.small + 2, style: .continuous)
                        .fill(VellumPalette.accentColor.opacity(0.08))
                        .overlay(
                            RoundedRectangle(cornerRadius: VellumPalette.Radius.small + 2, style: .continuous)
                                .strokeBorder(VellumPalette.accentColor.opacity(0.45), style: StrokeStyle(lineWidth: 1.6, dash: [5, 4]))
                        )
                        .frame(width: max(48, gapRect.width - 12), height: max(48, gapRect.height - 34))
                        .position(x: gapRect.midX, y: gapRect.minY + (gapRect.height - 26) * 0.5)
                        .animation(.spring(response: 0.25, dampingFraction: 0.85), value: slot)
                        .allowsHitTesting(false)
                        .zIndex(10)
                }

                if isDraggingPages {
                    FloatingPageDragDeck(
                        image: dragPreviewImage,
                        pageCount: draggedIndices.count,
                        cardSize: dragPreviewSize,
                        location: dragLocation
                    )
                    .zIndex(20)
                }
            }
            .coordinateSpace(name: gridCoordSpace)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { gridViewportSize = $0 }
            .onDisappear { cancelActiveDrag() }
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
                    onCloseContactSheet(state.selectedPageIndices.sorted().first ?? state.currentPageIndex)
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
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(disabled ? Color.secondary.opacity(0.45) : tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(RoundedRectangle(cornerRadius: VellumPalette.Radius.small, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    // MARK: - Individual Page Card

    private func thumbnailCard(doc: PDFDocument, page: PDFPage, index: Int, liveOffset: CGSize) -> some View {
        let isSelected = state.selectedPageIndices.contains(index)
        let isCurrent = state.currentPageIndex == index
        let isBeingDragged = draggedIndices.contains(index)

        return VStack(spacing: 8) {
            ContactSheetCardImage(
                doc: doc,
                page: page,
                index: index,
                mutationToken: state.pageMutationToken,
                cardWidth: cardWidth,
                isSelected: isSelected,
                isBeingDragged: isBeingDragged,
                deferThumbnailRendering: deferThumbnailRendering
            )
            .opacity(hiddenHeroIndex == index ? 0 : 1)
            .onGeometryChange(for: CGRect.self) { geometry in
                geometry.frame(in: .named(paneCoordSpaceName))
            } action: { paneFrame in
                onCardFrameChanged?(index, paneFrame)
            }

            Text("\(index + 1)")
                .font(.system(size: 12, weight: isSelected || isCurrent ? .semibold : .regular, design: .monospaced))
                .foregroundStyle(isSelected ? VellumPalette.onAccentColor : (isCurrent ? VellumPalette.accentColor : .secondary))
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(
                    isSelected ? VellumPalette.accentColor : (isCurrent ? VellumPalette.accentColor.opacity(0.14) : Color.clear),
                    in: RoundedRectangle(cornerRadius: VellumPalette.Radius.small, style: .continuous)
                )
                .opacity(isBeingDragged ? 0.0 : 1.0)
        }
        .padding(6)
        .offset(liveOffset)
        .animation(
            isDraggingPages ? .spring(response: 0.25, dampingFraction: 0.85) : nil,
            value: activeDropSlot
        )
        .contentShape(Rectangle())
        .onGeometryChange(for: CGRect.self) { geometry in
            geometry.frame(in: .named(gridCoordSpace))
        } action: { gridFrame in
            if !isDraggingPages {
                cardFrames[index] = gridFrame
            } else if dragBaseFrames[index] == nil {
                dragBaseFrames[index] = gridFrame.offsetBy(
                    dx: -liveOffset.width,
                    dy: -liveOffset.height + dragScrollDeltaY
                )
            }
        }
        .onDisappear {
            if !isDraggingPages {
                cardFrames.removeValue(forKey: index)
            }
        }
        .gesture(contactSheetDragOrClickGesture(doc: doc, page: page, index: index))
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

    private func contactSheetDragOrClickGesture(doc: PDFDocument, page: PDFPage, index: Int) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(gridCoordSpace))
            .onChanged { value in
                let dist = hypot(value.translation.width, value.translation.height)
                if draggedIndices.isEmpty {
                    guard dist >= 6 else { return }
                    let moving: [Int]
                    if state.selectedPageIndices.contains(index) {
                        moving = state.selectedPageIndices.filter { $0 >= 0 && $0 < doc.pageCount }.sorted()
                    } else {
                        state.selectThumbnail(index: index, commandPressed: false, shiftPressed: false)
                        moving = [index]
                    }
                    let bounds = page.bounds(for: .cropBox)
                    let ratio = bounds.height > 0 ? bounds.width / bounds.height : 0.72
                    let maxW = min(CGFloat(cardWidth) * 0.78, 136)
                    let maxH = maxW * 1.42
                    let previewW: CGFloat = min(maxW, maxH * ratio)
                    let previewH: CGFloat = ratio > 0 ? previewW / ratio : maxH
                    dragPreviewSize = CGSize(width: previewW, height: previewH)
                    dragPreviewImage = ThumbnailImageCache.shared.cachedThumbnail(
                        docID: ThumbnailImageCache.docKey(doc),
                        mutationToken: state.pageMutationToken,
                        index: index,
                        rotation: page.rotation,
                        pixelWidth: cardWidth
                    ) ?? page.thumbnail(of: CGSize(width: previewW * 2, height: previewH * 2), for: .cropBox)
                    dragBaseFrames = cardFrames
                    dragBaseScrollY = autoScroller.scrollView?.contentView.bounds.origin.y ?? 0
                    dragScrollDeltaY = 0
                    draggedIndices = moving
                    activeDropSlot = index
                }
                dragLocation = value.location
                updateGridDropTarget(doc: doc, at: value.location)
                autoScroller.update(pointerY: value.location.y, viewportHeight: gridViewportSize.height) {
                    let curY = autoScroller.scrollView?.contentView.bounds.origin.y ?? dragBaseScrollY
                    dragScrollDeltaY = curY - dragBaseScrollY
                    updateGridDropTarget(doc: doc, at: dragLocation)
                }
            }
            .onEnded { value in
                autoScroller.stop()
                if !draggedIndices.isEmpty {
                    let moving = draggedIndices
                    let slot = PageDragHitTest.gridSlot(at: value.location, frames: shiftedBaseFrames, pageCount: doc.pageCount)?.slot
                        ?? activeDropSlot
                    var noAnim = Transaction()
                    noAnim.disablesAnimations = true
                    withTransaction(noAnim) {
                        cancelActiveDrag()
                        if let slot, PDFPageOperations.moveChangesOrder(pageCount: doc.pageCount, selectedIndices: moving, to: slot) {
                            state.movePages(indices: moving, to: slot)
                        }
                    }
                } else {
                    let clickCount = NSApp.currentEvent?.clickCount ?? 1
                    let flags = NSEvent.modifierFlags
                    if clickCount >= 2 && !flags.contains(.command) && !flags.contains(.shift) {
                        state.jumpToPage(index + 1)
                        onCloseContactSheet(index)
                    } else {
                        state.selectThumbnail(
                            index: index,
                            commandPressed: flags.contains(.command),
                            shiftPressed: flags.contains(.shift)
                        )
                    }
                }
            }
    }

    private func updateGridDropTarget(doc: PDFDocument, at point: CGPoint) {
        if let target = PageDragHitTest.gridSlot(at: point, frames: shiftedBaseFrames, pageCount: doc.pageCount) {
            if activeDropSlot != target.slot {
                activeDropSlot = target.slot
            }
        }
    }

    private func cancelActiveDrag() {
        autoScroller.stop()
        draggedIndices = []
        dragBaseFrames = [:]
        dragScrollDeltaY = 0
        activeDropSlot = nil
        dragPreviewImage = nil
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
