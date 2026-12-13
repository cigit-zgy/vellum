import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import VellumCore

enum ReaderSidebarMetrics {
    static let thumbnailWidth: CGFloat = 132
    static let horizontalPadding: CGFloat = 10
    static let minimumWidth = thumbnailWidth + 2 * horizontalPadding
    static let maximumWidth: CGFloat = 300
    static let collapseWidth = minimumWidth - 38

    static func width(for requestedWidth: CGFloat, availableWidth: CGFloat) -> CGFloat {
        let maximum = min(maximumWidth, max(minimumWidth, availableWidth))
        return min(maximum, max(minimumWidth, requestedWidth))
    }
}

/// Async thumbnail card matching Apple Preview's sidebar thumbnail style,
/// with full-bleed width and half-inter-page vertical highlight so adjacent pages share the boundary 50/50.
private struct SidebarThumbnailCell: View {
    let doc: PDFDocument
    let page: PDFPage
    let pageIndex: Int
    let mutationToken: Int
    let isCurrent: Bool
    let isSelected: Bool
    let isAboveHighlighted: Bool
    let isBelowHighlighted: Bool
    let isBeingDragged: Bool

    @State private var image: NSImage? = nil
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.controlActiveState) private var controlActiveState

    private var isHighlighted: Bool { isCurrent || isSelected }

    private var selectionShape: UnevenRoundedRectangle {
        let topRadius: CGFloat = isAboveHighlighted ? 0 : 12
        let bottomRadius: CGFloat = isBelowHighlighted ? 0 : 12
        return UnevenRoundedRectangle(
            topLeadingRadius: topRadius,
            bottomLeadingRadius: bottomRadius,
            bottomTrailingRadius: bottomRadius,
            topTrailingRadius: topRadius,
            style: .continuous
        )
    }

    private var cardFill: Color {
        controlActiveState == .key ? VellumPalette.emphasizedSelection : VellumPalette.selectionFill(colorScheme)
    }

    private var cardTextColor: Color {
        controlActiveState == .key ? .white : .primary
    }

    var body: some View {
        let docID = ThumbnailImageCache.docKey(doc)
        let taskKey = "\(docID)-\(mutationToken)-\(pageIndex)-\(page.rotation)"
        let bounds = page.bounds(for: .cropBox)
        let ratio = bounds.height > 0 ? bounds.width / bounds.height : 0.72
        let width = min(ReaderSidebarMetrics.thumbnailWidth, 186 * ratio)
        let height = ratio > 0 ? width / ratio : 186

        VStack(spacing: 6) {
            ZStack {
                Color.white
                if let image { Image(nsImage: image).resizable().scaledToFit() }
            }
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(isHighlighted ? Color.white : Color.primary.opacity(0.12), lineWidth: isHighlighted ? 2 : 0.5)
            }
            .shadow(color: .black.opacity(0.10), radius: 3, y: 1.5)

            Text("\(pageIndex + 1)")
                .font(.system(size: NSFont.systemFontSize(for: .small), weight: isCurrent ? .semibold : .regular))
                .monospacedDigit()
                .foregroundStyle(isHighlighted ? cardTextColor : Color.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 1.5)
        }
        .padding(.vertical, 11)
        .padding(.horizontal, ReaderSidebarMetrics.horizontalPadding)
        .frame(maxWidth: .infinity)
        .background(isHighlighted ? cardFill : Color.clear, in: selectionShape)
        .opacity(isBeingDragged ? 0.0 : 1.0)
        .accessibilityAddTraits(.isButton)
        .accessibilityAddTraits(isHighlighted ? .isSelected : [])
        .contentShape(Rectangle())
        .onAppear {
            if let hit = ThumbnailImageCache.shared.cachedThumbnail(
                docID: docID, mutationToken: mutationToken, index: pageIndex, rotation: page.rotation, pixelWidth: 136
            ) {
                image = hit
            }
        }
        .task(id: taskKey) {
            if let loaded = await ThumbnailImageCache.shared.loadThumbnailCooperative(
                for: page, docID: docID, mutationToken: mutationToken, index: pageIndex, pixelWidth: 136
            ), !Task.isCancelled {
                image = loaded
            }
        }
    }
}

private struct BookmarkRow: View {
    let bookmark: StoredBookmark
    let pageLabel: String
    let pageNumber: String
    let isEditing: Bool
    @Binding var draft: String
    let onBeginRename: () -> Void
    let onCommit: () -> Void
    let onCancel: () -> Void

    @FocusState private var isFocused: Bool

    var body: some View {
        if isEditing {
            TextField("", text: $draft)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13))
                .focused($isFocused)
                .onAppear { isFocused = true }
                .onSubmit(onCommit)
                .onExitCommand(perform: onCancel)
                .onChange(of: isFocused) { _, focused in if !focused { onCommit() } }
        } else {
            HStack(spacing: 6) {
                Text(bookmark.displayTitle(defaultLabel: pageLabel))
                    .font(.system(size: 13))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if bookmark.title != nil {
                    Text(pageNumber)
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2, perform: onBeginRename)
        }
    }
}

/// 1:1 Apple Preview native translucent sidebar supporting Thumbnails, Outline, Annotations, and Bookmarks.
struct SidebarView: View {
    @ObservedObject var state: ReaderState
    var topContentInset: CGFloat = 0
    var isActiveTab: Bool = true
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.controlActiveState) private var controlActiveState

    @State private var cellFrames: [Int: CGRect] = [:]
    @State private var dragBaseFrames: [Int: CGRect] = [:]
    @State private var dragBaseScrollY: CGFloat = 0
    @State private var dragScrollDeltaY: CGFloat = 0
    @State private var viewportSize: CGSize = .zero
    @State private var draggedIndices: [Int] = []
    @State private var dragLocation: CGPoint = .zero
    @State private var dragPreviewImage: NSImage? = nil
    @State private var dragPreviewSize: CGSize = CGSize(width: 96, height: 132)
    @State private var activeDropSlot: Int? = nil
    @State private var autoScroller = DragEdgeAutoScroller()
    @State private var suppressAutoScrollForIndex: Int? = nil

    private let dragCoordSpace = "vellumSidebarThumbnailsSpace"
    private var isDraggingPages: Bool { !draggedIndices.isEmpty }

    private var shiftedBaseFrames: [Int: CGRect] {
        guard abs(dragScrollDeltaY) > 0.1 else { return dragBaseFrames }
        return dragBaseFrames.mapValues { $0.offsetBy(dx: 0, dy: -dragScrollDeltaY) }
    }

    var body: some View {
        Group {
            switch state.sidebarTab {
            case .thumbnails:
                thumbnailsTab
            case .outline:
                outlineTab
            case .annotations:
                annotationsTab.padding(.top, topContentInset)
            case .bookmarks:
                bookmarksTab.padding(.top, topContentInset)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ReaderMaterialSurface(material: .sidebar, isHidden: !isActiveTab).ignoresSafeArea())
    }

    // MARK: Thumbnails

    @ViewBuilder
    private var thumbnailsTab: some View {
        if let doc = state.document, doc.pageCount > 0 {
            let currentBase = shiftedBaseFrames
            let liveOffsets: [Int: CGSize] = {
                guard isDraggingPages, let slot = activeDropSlot else { return [:] }
                return PageDragReflow.liveOffsets(
                    pageCount: doc.pageCount, moving: draggedIndices, to: slot, baseFrames: currentBase, isGrid: false
                )
            }()

            ZStack(alignment: .topLeading) {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(spacing: 0) {
                            ForEach(0..<doc.pageCount, id: \.self) { idx in
                                if let page = doc.page(at: idx) {
                                    let cellOffset = liveOffsets[idx] ?? .zero
                                    let isIdxHighlighted: (Int) -> Bool = { i in
                                        guard i >= 0, i < doc.pageCount else { return false }
                                        return state.currentPageIndex == i
                                            || (state.selectedPageIndices.count > 1 && state.selectedPageIndices.contains(i))
                                    }
                                    SidebarThumbnailCell(
                                        doc: doc,
                                        page: page,
                                        pageIndex: idx,
                                        mutationToken: state.pageMutationToken,
                                        isCurrent: state.currentPageIndex == idx,
                                        isSelected: state.selectedPageIndices.count > 1 && state.selectedPageIndices.contains(idx),
                                        isAboveHighlighted: isIdxHighlighted(idx - 1),
                                        isBelowHighlighted: isIdxHighlighted(idx + 1),
                                        isBeingDragged: draggedIndices.contains(idx)
                                    )
                                    .id(idx)
                                    .offset(cellOffset)
                                    .animation(isDraggingPages ? .spring(response: 0.25, dampingFraction: 0.85) : nil, value: activeDropSlot)
                                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(dragCoordSpace)) } action: { frame in
                                        if !isDraggingPages {
                                            cellFrames[idx] = frame
                                        } else if dragBaseFrames[idx] == nil {
                                            dragBaseFrames[idx] = frame.offsetBy(dx: -cellOffset.width, dy: -cellOffset.height + dragScrollDeltaY)
                                        }
                                    }
                                    .onDisappear {
                                        if !isDraggingPages { cellFrames.removeValue(forKey: idx) }
                                    }
                                    .gesture(sidebarCellDragOrClickGesture(doc: doc, page: page, index: idx))
                                    .contextMenu {
                                        PageContextMenuContent(state: state, pageIndex: idx, mode: .sidebar)
                                    }
                                }
                            }
                        }
                        .background(EnclosingScrollViewFinder(hideScrollers: true) { autoScroller.scrollView = $0 })
                        .padding(.top, topContentInset + 6)
                        .padding(.bottom, 6)
                    }
                    .scrollIndicators(.hidden)
                    .onDrop(of: [.fileURL], isTargeted: nil) { handleExternalPDFDrop($0) }
                    .onAppear {
                        if state.currentPageIndex > 0 { proxy.scrollTo(state.currentPageIndex, anchor: .center) }
                    }
                    .onChange(of: state.currentPageIndex) { _, newIdx in
                        state.syncSidebarSelectionToCurrentPage()
                        guard !isDraggingPages else { return }
                        if suppressAutoScrollForIndex == newIdx {
                            suppressAutoScrollForIndex = nil
                            return
                        }
                        suppressAutoScrollForIndex = nil
                        withAnimation(.easeOut(duration: 0.20)) { proxy.scrollTo(newIdx, anchor: .center) }
                    }
                    .onChange(of: state.pageMutationToken) { _, _ in
                        cancelActiveDrag()
                        cellFrames = [:]
                    }
                }

                if isDraggingPages, let slot = activeDropSlot,
                   let gapRect = PageDragReflow.landingGapRect(
                       pageCount: doc.pageCount, moving: draggedIndices, to: slot, baseFrames: currentBase
                   ) {
                    PageDragLandingOutline(
                        cornerRadius: 8,
                        lineWidth: 1.5,
                        width: max(40, gapRect.width - 24),
                        height: max(40, gapRect.height - 20),
                        center: CGPoint(x: gapRect.midX, y: gapRect.midY),
                        slot: slot
                    )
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
            .coordinateSpace(name: dragCoordSpace)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { viewportSize = $0 }
            .onDisappear { cancelActiveDrag() }
        } else {
            emptyHint(settings.t("打开文档后显示页面缩略图", "Open a PDF to browse thumbnails"))
        }
    }

    // MARK: Outline

    @ViewBuilder
    private var outlineTab: some View {
        if state.outlineNodes.isEmpty {
            emptyHint(settings.t("该文档没有内置目录", "No Table of Contents"))
        } else {
            let selectionCardFill = controlActiveState == .key
                ? VellumPalette.emphasizedSelection
                : VellumPalette.selectionFill(colorScheme)
            let selectionTextColor: Color = controlActiveState == .key ? .white : .primary

            List(state.outlineNodes, children: \.children) { node in
                let isSelected = (state.selectedOutlineID == node.id)
                Button {
                    state.selectedOutlineID = node.id
                    if let dest = node.destination, dest.page?.document === state.document {
                        (state.pdfView as? InteractivePDFView)?.onExplicitNavigation?()
                        state.pdfView?.go(to: dest)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(node.displayLabel(english: settings.isEnglish))
                            .lineLimit(2)
                            .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                            .foregroundStyle(isSelected ? selectionTextColor : Color.primary)
                        Spacer(minLength: 4)
                        if let page = node.destination?.page, let doc = state.document {
                            let index = doc.index(for: page)
                            if index != NSNotFound {
                                Text("\(index + 1)")
                                    .font(.system(size: 11, weight: isSelected ? .medium : .regular))
                                    .monospacedDigit()
                                    .foregroundStyle(isSelected ? selectionTextColor.opacity(0.85) : Color.secondary)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .listRowBackground(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(isSelected ? selectionCardFill : Color.clear)
                )
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .padding(.top, topContentInset)
        }
    }

    // MARK: Bookmarks

    private var bookmarksTab: some View {
        let bookmarks = state.bookmarks
        return VStack(spacing: 0) {
            if bookmarks.isEmpty {
                emptyHint(settings.t("暂无书签", "No Bookmarks"))
            } else {
                List(bookmarks, selection: $state.selectedBookmarkID) { bookmark in
                    BookmarkRow(
                        bookmark: bookmark,
                        pageLabel: settings.t("第 \(bookmark.pageIndex + 1) 页", "Page \(bookmark.pageIndex + 1)"),
                        pageNumber: "\(bookmark.pageIndex + 1)",
                        isEditing: state.editingBookmarkID == bookmark.id,
                        draft: $state.bookmarkTitleDraft,
                        onBeginRename: { state.beginBookmarkRename(bookmark) },
                        onCommit: { state.commitBookmarkRename() },
                        onCancel: { state.cancelBookmarkRename() }
                    )
                    .contextMenu {
                        Button(settings.t("重命名…", "Rename…")) { state.beginBookmarkRename(bookmark) }
                        Button(role: .destructive) { state.removeBookmark(id: bookmark.id) } label: {
                            Label(settings.t("删除书签", "Delete Bookmark"), systemImage: "trash")
                        }
                    }
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
                .onChange(of: state.selectedBookmarkID) { _, id in
                    if let bookmark = bookmarks.first(where: { $0.id == id }) {
                        state.jumpToBookmark(bookmark)
                    }
                }
            }
        }
        .overlay(alignment: .bottomTrailing) {
            Button { state.addBookmark() } label: {
                Image(systemName: "plus").frame(width: 18, height: 16)
            }
            .buttonStyle(.borderless)
            .disabled(state.document == nil)
            .help(settings.t("为当前页添加书签", "Add Bookmark"))
            .padding(10)
        }
    }

    // MARK: Annotations

    private var annotationsTab: some View {
        let filtered = state.filteredAnnotations
        let groupedByPage = Dictionary(grouping: filtered, by: \.pageIndex)
        let sortedPages = groupedByPage.keys.sorted()

        return VStack(spacing: 0) {
            if !state.annotations.isEmpty {
                HStack(spacing: 7) {
                    ForEach(settings.annotationPalette) { swatch in
                        let isSelected = state.annotationColorFilter?.matchesVisually(swatch) ?? false
                        Button {
                            state.annotationColorFilter = isSelected ? nil : swatch
                        } label: {
                            PaletteSwatchDot(color: swatch.swiftUIColor, size: 14, isSelected: isSelected)
                        }
                        .buttonStyle(.plain)
                        .help("\(swatch.label(english: settings.isEnglish)) (\(swatch.hex))")
                    }

                    Spacer()

                    Text("\(filtered.count)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)

                    Menu {
                        Button { state.copyAnnotationsAsMarkdown() } label: {
                            Label(settings.t("复制为 Markdown", "Copy as Markdown"), systemImage: "doc.on.doc")
                        }
                        Button { state.exportAnnotationsToMarkdownFile() } label: {
                            Label(settings.t("导出 Markdown 文件…", "Export Markdown…"), systemImage: "square.and.arrow.up")
                        }
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help(settings.t("导出标注汇总", "Export annotation summary"))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                Divider()
            }

            if filtered.isEmpty {
                emptyHint(settings.t("划词选中文字即可添加标注", "Select text to highlight or annotate"))
            } else {
                List {
                    ForEach(sortedPages, id: \.self) { pageIdx in
                        if let pageItems = groupedByPage[pageIdx] {
                            Section {
                                ForEach(pageItems) { item in
                                    annotationRow(item)
                                }
                            } header: {
                                Text(settings.t("第 \(pageIdx + 1) 页", "Page \(pageIdx + 1)"))
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
            }
        }
    }

    private func annotationRow(_ item: AnnotationItem) -> some View {
        Button { state.jumpToAnnotation(item) } label: {
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(item.color.swiftUIColor)
                    .frame(width: 3.5)
                    .padding(.vertical, 2)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        Image(systemName: item.kind.iconName)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        Text(item.kind.label(english: settings.isEnglish))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                    }

                    if !item.quotedText.isEmpty {
                        Text(item.quotedText)
                            .font(.system(size: 13, design: .serif))
                            .lineLimit(3)
                            .lineSpacing(2)
                            .foregroundStyle(.primary)
                    }

                    if !item.noteText.isEmpty {
                        HStack(alignment: .top, spacing: 4) {
                            Image(systemName: "note.text")
                                .font(.system(size: 10))
                                .foregroundStyle(VellumPalette.accentColor)
                                .padding(.top, 2)
                            Text(item.noteText)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background(.quaternary.opacity(0.65), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                }
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            if !item.quotedText.isEmpty || !item.noteText.isEmpty {
                Button { state.copyAnnotationText(item.annotation, on: item.page) } label: {
                    Label(settings.t("复制文字", "Copy Text"), systemImage: "doc.on.doc")
                }
            }
            Menu(settings.t("更改颜色", "Change Color")) {
                ForEach(settings.annotationPalette) { swatch in
                    Button("\(swatch.label(english: settings.isEnglish)) (\(swatch.hex))") {
                        state.updateAnnotationColor(item.annotation, on: item.page, to: swatch)
                    }
                }
            }
            Button {
                state.jumpToAnnotation(item)
                if let pdfView = state.pdfView {
                    let rectInView = pdfView.convert(AnnotationEngine.selectionFrameRect(for: item.annotation), from: item.page)
                    let anchor = CGPoint(x: rectInView.midX, y: max(0, pdfView.bounds.height - rectInView.maxY))
                    state.openAnnotationNoteEditor(item.annotation, on: item.page, anchorPoint: anchor)
                }
            } label: {
                Label(item.noteText.isEmpty ? settings.t("添加笔记", "Add Note") : settings.t("编辑笔记", "Edit Note"), systemImage: "note.text")
            }
            Divider()
            Button(role: .destructive) { state.deleteAnnotation(item.annotation, on: item.page) } label: {
                Label(settings.t("删除标注", "Delete Annotation"), systemImage: "trash")
            }
        }
    }

    // MARK: Drag & Click

    private func sidebarCellDragOrClickGesture(doc: PDFDocument, page: PDFPage, index: Int) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(dragCoordSpace))
            .onChanged { value in
                let dist = hypot(value.translation.width, value.translation.height)
                if draggedIndices.isEmpty {
                    guard dist >= 6 else { return }
                    let moving: [Int]
                    if state.selectedPageIndices.count > 1 && state.selectedPageIndices.contains(index) {
                        moving = PageOrderMath.validSorted(state.selectedPageIndices, count: doc.pageCount)
                    } else {
                        state.selectThumbnail(index: index, commandPressed: false, shiftPressed: false)
                        moving = [index]
                    }
                    let bounds = page.bounds(for: .cropBox)
                    let ratio = bounds.height > 0 ? bounds.width / bounds.height : 0.72
                    let previewW: CGFloat = min(96, 134 * ratio)
                    let previewH: CGFloat = ratio > 0 ? previewW / ratio : 134
                    dragPreviewSize = CGSize(width: previewW, height: previewH)
                    dragPreviewImage = ThumbnailImageCache.shared.cachedThumbnail(
                        docID: ThumbnailImageCache.docKey(doc),
                        mutationToken: state.pageMutationToken,
                        index: index,
                        rotation: page.rotation,
                        pixelWidth: 136
                    ) ?? page.thumbnail(of: CGSize(width: previewW * 2, height: previewH * 2), for: .cropBox)
                    dragBaseFrames = cellFrames
                    dragBaseScrollY = autoScroller.scrollView?.contentView.bounds.origin.y ?? 0
                    dragScrollDeltaY = 0
                    draggedIndices = moving
                    activeDropSlot = index
                }
                dragLocation = value.location
                updateVerticalDropTarget(doc: doc, at: value.location)
                autoScroller.update(pointerY: value.location.y, viewportHeight: viewportSize.height) {
                    let curY = autoScroller.scrollView?.contentView.bounds.origin.y ?? dragBaseScrollY
                    dragScrollDeltaY = curY - dragBaseScrollY
                    updateVerticalDropTarget(doc: doc, at: dragLocation)
                }
            }
            .onEnded { value in
                autoScroller.stop()
                if !draggedIndices.isEmpty {
                    let moving = draggedIndices
                    let slot = PageDragHitTest.verticalSlot(at: value.location, frames: shiftedBaseFrames, pageCount: doc.pageCount)?.slot
                        ?? activeDropSlot
                    var noAnim = Transaction()
                    noAnim.disablesAnimations = true
                    withTransaction(noAnim) {
                        cancelActiveDrag()
                        if let slot, PageOrderMath.moveChangesOrder(pageCount: doc.pageCount, selectedIndices: moving, to: slot) {
                            state.movePages(indices: moving, to: slot)
                        }
                    }
                } else {
                    handleThumbnailClick(index)
                }
            }
    }

    private func updateVerticalDropTarget(doc: PDFDocument, at point: CGPoint) {
        if let target = PageDragHitTest.verticalSlot(at: point, frames: shiftedBaseFrames, pageCount: doc.pageCount),
           activeDropSlot != target.slot {
            activeDropSlot = target.slot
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

    private func handleExternalPDFDrop(_ providers: [NSItemProvider]) -> Bool {
        guard providers.contains(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        Task { @MainActor in
            let urls = await loadOrderedPDFURLs(from: providers)
            if !urls.isEmpty { state.appendPDFFiles(urls, at: state.pageCount) }
        }
        return true
    }

    private func handleThumbnailClick(_ idx: Int) {
        let flags = NSEvent.modifierFlags.intersection([.command, .shift])
        if flags.isEmpty {
            suppressAutoScrollForIndex = idx
            state.selectThumbnail(index: idx, commandPressed: false, shiftPressed: false)
            state.jumpToPage(idx + 1)
        } else {
            if state.selectedPageIndices.isEmpty {
                state.selectThumbnail(index: state.currentPageIndex, commandPressed: false, shiftPressed: false)
            }
            state.selectThumbnail(index: idx, commandPressed: flags.contains(.command), shiftPressed: flags.contains(.shift))
        }
    }

    private func emptyHint(_ text: String) -> some View {
        VStack {
            Spacer()
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(4)
                .padding()
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
