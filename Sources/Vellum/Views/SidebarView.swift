import VellumCore
import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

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

    /// 12pt continuous sidebar selection corners: single pages get all 4 corners rounded;
    /// adjacent multi-selected pages merge seamlessly into one continuous rounded block.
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

    /// Preview fills the card with the accent while the window is key, and with the neutral
    /// system selection grey otherwise.
    private var cardFill: Color {
        controlActiveState == .key ? VellumPalette.emphasizedSelection : VellumPalette.selectionFill(colorScheme)
    }

    private var cardTextColor: Color {
        controlActiveState == .key ? .white : .primary
    }

    var body: some View {
        let taskKey = "\(ThumbnailImageCache.docKey(doc))-\(mutationToken)-\(pageIndex)-\(page.rotation)"
        let bounds = page.bounds(for: .cropBox)
        let ratio = bounds.height > 0 ? bounds.width / bounds.height : 0.72
        let width = min(ReaderSidebarMetrics.thumbnailWidth, 186 * ratio)
        let height = ratio > 0 ? width / ratio : 186

        VStack(spacing: 6) {
            ZStack {
                Color.white
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                }
            }
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay {
                // Preview outlines the highlighted thumbnail in white, on the selection card.
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(
                        isHighlighted ? Color.white : Color.primary.opacity(0.12),
                        lineWidth: isHighlighted ? 2 : 0.5
                    )
            }
            .shadow(color: .black.opacity(0.10), radius: 3, y: 1.5)

            Text("\(pageIndex + 1)")
                .font(.system(size: NSFont.systemFontSize(for: .small), weight: isCurrent ? .semibold : .regular))
                .monospacedDigit()
                .foregroundStyle(isHighlighted ? cardTextColor : Color.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 1.5)
        }
        // Symmetric vertical inset = exact half of the inter-page gap; LazyVStack(spacing: 0) joins adjacent cells seamlessly.
        .padding(.vertical, 11)
        .padding(.horizontal, ReaderSidebarMetrics.horizontalPadding)
        .frame(maxWidth: .infinity)
        .background(isHighlighted ? cardFill : Color.clear, in: selectionShape)
        // While lifted in Preview-style live reflow, the original slot opens as a clean empty gap.
        .opacity(isBeingDragged ? 0.0 : 1.0)
        .accessibilityAddTraits(.isButton)
        .accessibilityAddTraits(isCurrent || isSelected ? .isSelected : [])
        .contentShape(Rectangle())
        .onAppear {
            if let hit = ThumbnailImageCache.shared.cachedThumbnail(
                docID: ThumbnailImageCache.docKey(doc),
                mutationToken: mutationToken,
                index: pageIndex,
                rotation: page.rotation,
                pixelWidth: 136
            ) {
                image = hit
            }
        }
        .task(id: taskKey) {
            let loaded = await ThumbnailImageCache.shared.loadThumbnailCooperative(
                for: page,
                docID: ThumbnailImageCache.docKey(doc),
                mutationToken: mutationToken,
                index: pageIndex,
                pixelWidth: 136
            )
            if !Task.isCancelled, let loaded {
                image = loaded
            }
        }
    }
}

/// One row of the Bookmarks sidebar: the title with the page number, or an inline rename field.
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
        Group {
            if isEditing {
                TextField("", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 13))
                    .focused($isFocused)
                    .onAppear { isFocused = true }
                    .onSubmit { onCommit() }
                    .onExitCommand { onCancel() }
                    .onChange(of: isFocused) { _, focused in
                        if !focused { onCommit() }
                    }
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
                .onTapGesture(count: 2) { onBeginRename() }
            }
        }
    }
}

/// Native macOS translucent sidebar vibrancy backdrop matching Apple Preview's sidebar material.
struct SidebarVibrancyBackground: NSViewRepresentable {
    var isHidden: Bool = false

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        view.isHidden = isHidden
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        if nsView.isHidden != isHidden {
            nsView.isHidden = isHidden
        }
    }
}

/// 1:1 Apple Preview native translucent sidebar — no redundant in-sidebar tab bar;
/// supports physical page thumbnails with PDF Expert pointer drag-reorder, dynamically localized Outline, and Notes.
struct SidebarView: View {
    @ObservedObject var state: ReaderState
    var topContentInset: CGFloat = 0
    var isActiveTab: Bool = true
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.controlActiveState) private var controlActiveState
    @State private var visibleThumbnailIndices: Set<Int> = []
    @State private var selectedOutlineID: String? = nil
    @State private var expandedOutlineIDs: Set<String> = []

    // Apple Preview-style live-reflow pointer drag state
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
                if let doc = state.document, doc.pageCount > 0 {
                    let currentBase = shiftedBaseFrames
                    let liveOffsets: [Int: CGSize] = {
                        guard isDraggingPages, let slot = activeDropSlot else { return [:] }
                        return PageDragReflow.liveOffsets(
                            pageCount: doc.pageCount,
                            moving: draggedIndices,
                            to: slot,
                            baseFrames: currentBase,
                            isGrid: false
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
                                            .animation(
                                                isDraggingPages ? .spring(response: 0.25, dampingFraction: 0.85) : nil,
                                                value: activeDropSlot
                                            )
                                            .onGeometryChange(for: CGRect.self) { geometry in
                                                geometry.frame(in: .named(dragCoordSpace))
                                            } action: { frame in
                                                if !isDraggingPages {
                                                    cellFrames[idx] = frame
                                                } else if dragBaseFrames[idx] == nil {
                                                    // Record newly scrolled-in cells in un-offset base coordinates.
                                                    dragBaseFrames[idx] = frame.offsetBy(
                                                        dx: -cellOffset.width,
                                                        dy: -cellOffset.height + dragScrollDeltaY
                                                    )
                                                }
                                            }
                                            .onGeometryChange(for: Bool.self) { geometry in
                                                guard let viewport = geometry.bounds(of: .scrollView) else { return false }
                                                let row = geometry.frame(in: .scrollView)
                                                return row.maxY > 0 && row.minY < viewport.height
                                            } action: { visible in
                                                if visible { visibleThumbnailIndices.insert(idx) }
                                                else { visibleThumbnailIndices.remove(idx) }
                                            }
                                            .onDisappear {
                                                visibleThumbnailIndices.remove(idx)
                                                if !isDraggingPages {
                                                    cellFrames.removeValue(forKey: idx)
                                                }
                                            }
                                            .gesture(sidebarCellDragOrClickGesture(doc: doc, page: page, index: idx))
                                            .contextMenu {
                                                let targets = state.sidebarTargets(for: idx)
                                                let count = targets?.count ?? state.selectedPageIndices.count
                                                if count > 1 {
                                                    Text(settings.t("已选 \(count) 页", "\(count) pages selected"))
                                                    Divider()
                                                }
                                                Button {
                                                    state.rotateSelectedPages(by: 90, explicitIndices: targets)
                                                } label: {
                                                    Label(settings.t("顺时针旋转 90°", "Rotate Clockwise 90°"), systemImage: "rotate.right")
                                                }
                                                Button {
                                                    state.rotateSelectedPages(by: -90, explicitIndices: targets)
                                                } label: {
                                                    Label(settings.t("逆时针旋转 90°", "Rotate Counterclockwise 90°"), systemImage: "rotate.left")
                                                }
                                                Divider()
                                                Button {
                                                    state.insertBlankPage(at: idx + 1)
                                                } label: {
                                                    Label(settings.t("插入空白页", "Insert Blank Page"), systemImage: "doc.badge.plus")
                                                }
                                                Button {
                                                    state.copySelectedPages(explicitIndices: targets)
                                                } label: {
                                                    Label(settings.t("复制页面", "Copy Pages"), systemImage: "doc.on.doc")
                                                }
                                                Button {
                                                    state.extractSelectedPages(explicitIndices: targets)
                                                } label: {
                                                    Label(settings.t("提取页面…", "Extract Pages…"), systemImage: "arrow.up.doc")
                                                }
                                                Divider()
                                                Button(role: .destructive) {
                                                    state.deleteSelectedPages(explicitIndices: targets)
                                                } label: {
                                                    Label(count > 1 ? settings.t("删除 \(count) 页", "Delete \(count) Pages") : settings.t("删除页面", "Delete Page"), systemImage: "trash")
                                                }
                                                .disabled(state.pageCount <= 1 || count >= state.pageCount)
                                            }
                                        }
                                    }
                                }
                                .background(EnclosingScrollViewFinder(hideScrollers: true) { sv in
                                    autoScroller.scrollView = sv
                                })
                                .padding(.top, topContentInset + 6)
                                .padding(.bottom, 6)
                            }
                            .scrollIndicators(.hidden)
                            .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                                handleExternalPDFDrop(providers)
                            }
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
                                withAnimation(.easeOut(duration: 0.20)) {
                                    proxy.scrollTo(newIdx, anchor: .center)
                                }
                            }
                            .onChange(of: state.pageMutationToken) { _, _ in
                                cancelActiveDrag()
                                cellFrames = [:]
                            }
                        }

                        // Subtle Preview-style opened-gap landing outline while dragging
                        if isDraggingPages,
                           let slot = activeDropSlot,
                           let gapRect = PageDragReflow.landingGapRect(
                               pageCount: doc.pageCount,
                               moving: draggedIndices,
                               to: slot,
                               baseFrames: currentBase
                           ) {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(VellumPalette.accentColor.opacity(0.08))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(VellumPalette.accentColor.opacity(0.45), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                                )
                                .frame(width: max(40, gapRect.width - 24), height: max(40, gapRect.height - 20))
                                .position(x: gapRect.midX, y: gapRect.midY)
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
                    .coordinateSpace(name: dragCoordSpace)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { viewportSize = $0 }
                    .onDisappear { cancelActiveDrag() }
                } else {
                    emptyHint(settings.t("打开文档后显示页面缩略图", "Open a PDF to browse thumbnails"))
                }

            case .outline:
                outlineTab

            case .annotations:
                annotationsTab
                    .padding(.top, topContentInset)

            case .bookmarks:
                bookmarksTab
                    .padding(.top, topContentInset)

            case .research:
                ResearchIndexView(state: state)
                    .padding(.top, topContentInset)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SidebarVibrancyBackground(isHidden: !isActiveTab).ignoresSafeArea())
    }

    // MARK: Bookmarks

    /// Page bookmarks kept by Vellum itself: click to jump, double-click to rename, `+` to add one.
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
                        Button(settings.t("重命名…", "Rename…")) {
                            state.beginBookmarkRename(bookmark)
                        }
                        Button(role: .destructive) {
                            state.removeBookmark(id: bookmark.id)
                        } label: {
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
            Button {
                state.addBookmark()
            } label: {
                Image(systemName: "plus")
                    .frame(width: 18, height: 16)
            }
            .buttonStyle(.borderless)
            .disabled(state.document == nil)
            .help(settings.t("为当前页添加书签", "Add Bookmark"))
            .padding(10)
        }
    }

    private struct VisibleOutlineRow: Identifiable {
        let node: OutlineNode
        let depth: Int
        var id: String { node.id }
    }

    @ViewBuilder
    private var outlineTab: some View {
        if state.outlineNodes.isEmpty {
            emptyHint(settings.t("该文档没有内置目录", "No Table of Contents"))
        } else {
            let visibleRows = visibleOutlineRows(from: state.outlineNodes, depth: 0)
            let activeID = selectedOutlineID ?? activeOutlineNodeID(for: state.currentPageIndex)
            let rowFill: Color = controlActiveState == .key
                ? VellumPalette.emphasizedSelection
                : VellumPalette.selectionFill(colorScheme)
            let activeTextColor: Color = controlActiveState == .key ? .white : .primary
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(visibleRows) { row in
                            outlineRowView(
                                row: row,
                                isActive: row.node.id == activeID,
                                rowFill: rowFill,
                                activeTextColor: activeTextColor
                            )
                            .id(row.node.id)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.top, topContentInset + 6)
                    .padding(.bottom, 12)
                }
                .onAppear {
                    syncOutlineSelection(for: state.currentPageIndex, proxy: proxy, animated: false)
                }
                .onChange(of: state.currentPageIndex) { _, newPage in
                    syncOutlineSelection(for: newPage, proxy: proxy, animated: true)
                }
                .onChange(of: state.pageMutationToken) { _, _ in
                    syncOutlineSelection(for: state.currentPageIndex, proxy: proxy, animated: false)
                }
            }
        }
    }

    @ViewBuilder
    private func outlineRowView(
        row: VisibleOutlineRow,
        isActive: Bool,
        rowFill: Color,
        activeTextColor: Color
    ) -> some View {
        let hasChildren = !(row.node.children?.isEmpty ?? true)
        let isExpanded = expandedOutlineIDs.contains(row.node.id)
        HStack(spacing: 4) {
            if hasChildren {
                Button {
                    if isExpanded {
                        expandedOutlineIDs.remove(row.node.id)
                    } else {
                        expandedOutlineIDs.insert(row.node.id)
                    }
                } label: {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(isActive ? activeTextColor.opacity(0.9) : Color.secondary)
                        .frame(width: 14, height: 14)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                Spacer().frame(width: 14)
            }

            Button {
                selectedOutlineID = row.node.id
                if let dest = row.node.destination, dest.page?.document === state.document {
                    state.pdfView?.go(to: dest)
                }
            } label: {
                HStack(spacing: 6) {
                    Text(row.node.displayLabel(english: settings.isEnglish))
                        .lineLimit(2)
                        .font(.system(size: 13, weight: isActive ? .semibold : .regular))
                        .foregroundStyle(isActive ? activeTextColor : Color.primary)
                    Spacer(minLength: 4)
                    if let page = row.node.destination?.page, let doc = state.document {
                        let index = doc.index(for: page)
                        if index != NSNotFound {
                            Text("\(index + 1)")
                                .font(.system(size: 11))
                                .monospacedDigit()
                                .foregroundStyle(isActive ? activeTextColor.opacity(0.85) : Color.secondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, CGFloat(row.depth) * 14 + 6)
        .padding(.trailing, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            isActive ? rowFill : Color.clear,
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
    }

    private func visibleOutlineRows(from nodes: [OutlineNode], depth: Int) -> [VisibleOutlineRow] {
        var rows: [VisibleOutlineRow] = []
        for node in nodes {
            rows.append(VisibleOutlineRow(node: node, depth: depth))
            if let kids = node.children, !kids.isEmpty, expandedOutlineIDs.contains(node.id) {
                rows.append(contentsOf: visibleOutlineRows(from: kids, depth: depth + 1))
            }
        }
        return rows
    }

    private func syncOutlineSelection(for pageIndex: Int, proxy: ScrollViewProxy, animated: Bool) {
        guard let synced = activeOutlineNodeID(for: pageIndex) else { return }
        let ancestors = OutlineSyncIndex.ancestorIDs(for: synced)
        let needsExpand = !ancestors.isEmpty && !ancestors.allSatisfy { expandedOutlineIDs.contains($0) }
        if needsExpand {
            expandedOutlineIDs.formUnion(ancestors)
        }
        selectedOutlineID = synced
        if needsExpand {
            Task { @MainActor in
                if animated {
                    withAnimation(.easeOut(duration: 0.18)) {
                        proxy.scrollTo(synced, anchor: .center)
                    }
                } else {
                    proxy.scrollTo(synced, anchor: .center)
                }
            }
        } else if animated {
            withAnimation(.easeOut(duration: 0.18)) {
                proxy.scrollTo(synced, anchor: .center)
            }
        } else {
            proxy.scrollTo(synced, anchor: .center)
        }
    }

    private func activeOutlineNodeID(for pageIndex: Int) -> String? {
        guard let doc = state.document else { return nil }
        var entries: [OutlineSyncEntry] = []
        func flatten(_ nodes: [OutlineNode], depth: Int) {
            for node in nodes {
                if let page = node.destination?.page {
                    let idx = doc.index(for: page)
                    if idx != NSNotFound {
                        entries.append(OutlineSyncEntry(id: node.id, pageIndex: idx, depth: depth))
                    }
                }
                if let kids = node.children {
                    flatten(kids, depth: depth + 1)
                }
            }
        }
        flatten(state.outlineNodes, depth: 0)
        return OutlineSyncIndex(entries: entries).activeNodeID(for: pageIndex)
    }

    private var annotationsTab: some View {
        let _ = settings.annotationPaletteVersion
        return VStack(spacing: 0) {
            if !state.annotations.isEmpty {
                HStack(spacing: 7) {
                    ForEach(AnnotationColor.allCases) { swatch in
                        Button {
                            state.annotationColorFilter = (state.annotationColorFilter == swatch) ? nil : swatch
                        } label: {
                            Circle()
                                .fill(swatch.swiftUIColor)
                                .frame(width: 14, height: 14)
                                .overlay(
                                    Circle().strokeBorder(
                                        state.annotationColorFilter == swatch ? Color.primary : Color.primary.opacity(0.22),
                                        lineWidth: state.annotationColorFilter == swatch ? 1.8 : 0.7
                                    )
                                )
                        }
                        .buttonStyle(.plain)
                        .help(swatch.label(english: settings.isEnglish))
                    }
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                Divider()
            }

            if state.filteredAnnotations.isEmpty {
                emptyHint(settings.t(
                    "划词选中文字即可添加标注",
                    "Select text to highlight or annotate"
                ))
            } else {
                List(state.filteredAnnotations) { item in
                    Button {
                        state.jumpToAnnotation(item)
                    } label: {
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
                                    Spacer()
                                    Text(settings.t("第 \(item.pageIndex + 1) 页", "Page \(item.pageIndex + 1)"))
                                        .font(.system(size: 11))
                                        .monospacedDigit()
                                        .foregroundStyle(.tertiary)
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
                        Button(role: .destructive) {
                            state.deleteAnnotation(item.annotation, on: item.page)
                        } label: {
                            Label(settings.t("删除标注", "Delete Annotation"), systemImage: "trash")
                        }
                    }
                }
                .listStyle(.sidebar)
            }
        }
    }

    /// Unified pointer gesture matching Apple Preview: click selects/jumps immediately; drag (>= 6pt) lifts
    /// page(s) into a floating deck while neighboring pages smoothly slide out of the way in real time.
    private func sidebarCellDragOrClickGesture(doc: PDFDocument, page: PDFPage, index: Int) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(dragCoordSpace))
            .onChanged { value in
                let dist = hypot(value.translation.width, value.translation.height)
                if draggedIndices.isEmpty {
                    guard dist >= 6 else { return }
                    let moving: [Int]
                    if state.selectedPageIndices.count > 1 && state.selectedPageIndices.contains(index) {
                        moving = state.selectedPageIndices.filter { $0 >= 0 && $0 < doc.pageCount }.sorted()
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
                        if let slot, PDFPageOperations.moveChangesOrder(pageCount: doc.pageCount, selectedIndices: moving, to: slot) {
                            state.movePages(indices: moving, to: slot)
                        }
                    }
                } else {
                    handleThumbnailClick(index)
                }
            }
    }

    private func updateVerticalDropTarget(doc: PDFDocument, at point: CGPoint) {
        if let target = PageDragHitTest.verticalSlot(at: point, frames: shiftedBaseFrames, pageCount: doc.pageCount) {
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

    private func handleExternalPDFDrop(_ providers: [NSItemProvider]) -> Bool {
        guard providers.contains(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        Task { @MainActor in
            let urls = await loadOrderedPDFURLs(from: providers)
            if !urls.isEmpty {
                state.appendPDFFiles(urls, at: state.pageCount)
            }
        }
        return true
    }

    /// Preview-style selection: click selects and jumps, ⌘-click toggles, ⇧-click extends.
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

    @ViewBuilder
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
