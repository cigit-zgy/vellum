import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import VellumCore

/// Async thumbnail card matching Apple Preview's sidebar thumbnail style.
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
        let topR: CGFloat = isAboveHighlighted ? 0 : 12
        let botR: CGFloat = isBelowHighlighted ? 0 : 12
        return UnevenRoundedRectangle(
            topLeadingRadius: topR, bottomLeadingRadius: botR, bottomTrailingRadius: botR, topTrailingRadius: topR,
            style: .continuous
        )
    }

    var body: some View {
        let docID = ThumbnailImageCache.docKey(doc)
        let taskKey = "\(docID)-\(mutationToken)-\(pageIndex)-\(page.rotation)"
        let bounds = page.bounds(for: .cropBox)
        let ratio = bounds.height > 0 ? bounds.width / bounds.height : 0.72
        let width = min(ReaderSidebarMetrics.thumbnailWidth, 186 * ratio)
        let height = ratio > 0 ? width / ratio : 186
        let cardFill = controlActiveState == .key ? VellumPalette.emphasizedSelection : VellumPalette.selectionFill(colorScheme)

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
                .foregroundStyle(isHighlighted ? (controlActiveState == .key ? .white : .primary) : .secondary)
                .padding(.horizontal, 8).padding(.vertical, 1.5)
        }
        .padding(.vertical, 11)
        .padding(.horizontal, ReaderSidebarMetrics.horizontalPadding)
        .frame(maxWidth: .infinity)
        .background(isHighlighted ? cardFill : .clear, in: selectionShape)
        .opacity(isBeingDragged ? 0.0 : 1.0)
        .accessibilityAddTraits(.isButton)
        .accessibilityAddTraits(isHighlighted ? .isSelected : [])
        .contentShape(Rectangle())
        .onAppear {
            if let hit = ThumbnailImageCache.shared.cachedThumbnail(docID: docID, mutationToken: mutationToken, index: pageIndex, rotation: page.rotation, pixelWidth: 136) {
                image = hit
            }
        }
        .task(id: taskKey) {
            let loaded = await ThumbnailImageCache.shared.loadThumbnailCooperative(for: page, docID: docID, mutationToken: mutationToken, index: pageIndex, pixelWidth: 136)
            if !Task.isCancelled, let loaded { image = loaded }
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
                .textFieldStyle(.roundedBorder).font(.system(size: 13))
                .focused($isFocused)
                .onAppear { isFocused = true }
                .onSubmit(onCommit)
                .onExitCommand(perform: onCancel)
                .onChange(of: isFocused) { _, focused in if !focused { onCommit() } }
        } else {
            HStack(spacing: 6) {
                Text(bookmark.displayTitle(defaultLabel: pageLabel)).font(.system(size: 13)).lineLimit(1)
                Spacer(minLength: 4)
                if bookmark.title != nil {
                    Text(pageNumber).font(.system(size: 11)).monospacedDigit().foregroundStyle(.tertiary)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2, perform: onBeginRename)
        }
    }
}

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
        if nsView.isHidden != isHidden { nsView.isHidden = isHidden }
    }
}

/// Native translucent sidebar supporting O(log N) TOC sync, live-reflow thumbnail drag, Annotations, Bookmarks, and Research Index.
struct SidebarView: View {
    @ObservedObject var state: ReaderState
    var topContentInset: CGFloat = 0
    var isActiveTab: Bool = true
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.controlActiveState) private var controlActiveState
    @StateObject private var dragSession = PageDragSessionController(isGrid: false)
    @State private var selectedOutlineID: String? = nil
    @State private var expandedOutlineIDs: Set<String> = []
    @State private var suppressAutoScrollForIndex: Int? = nil

    private let dragCoordSpace = "vellumSidebarThumbnailsSpace"

    var body: some View {
        Group {
            switch state.sidebarTab {
            case .thumbnails: thumbnailsTab
            case .outline: outlineTab
            case .annotations: annotationsTab.padding(.top, topContentInset)
            case .bookmarks: bookmarksTab.padding(.top, topContentInset)
            case .research: ResearchIndexView(state: state).padding(.top, topContentInset)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SidebarVibrancyBackground(isHidden: !isActiveTab).ignoresSafeArea())
    }

    @ViewBuilder
    private var thumbnailsTab: some View {
        if let doc = state.document, doc.pageCount > 0 {
            let liveOffsets = dragSession.liveOffsets(pageCount: doc.pageCount)
            ZStack(alignment: .topLeading) {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(spacing: 0) {
                            ForEach(0..<doc.pageCount, id: \.self) { idx in
                                if let page = doc.page(at: idx) {
                                    thumbnailRow(doc: doc, page: page, index: idx, cellOffset: liveOffsets[idx] ?? .zero)
                                }
                            }
                        }
                        .background(EnclosingScrollViewFinder(hideScrollers: true) { dragSession.autoScroller.scrollView = $0 })
                        .padding(.top, topContentInset + 6).padding(.bottom, 6)
                    }
                    .scrollIndicators(.hidden)
                    .onDrop(of: [.fileURL], isTargeted: nil) { acceptExternalPDFDrop($0, into: state, at: state.pageCount) }
                    .onAppear {
                        if state.currentPageIndex > 0 { proxy.scrollTo(state.currentPageIndex, anchor: .center) }
                    }
                    .onChange(of: state.currentPageIndex) { _, newIdx in
                        state.syncSidebarSelectionToCurrentPage()
                        guard !dragSession.isDragging else { return }
                        if suppressAutoScrollForIndex == newIdx {
                            suppressAutoScrollForIndex = nil
                            return
                        }
                        suppressAutoScrollForIndex = nil
                        withAnimation(.easeOut(duration: 0.20)) { proxy.scrollTo(newIdx, anchor: .center) }
                    }
                    .onChange(of: state.pageMutationToken) { _, _ in dragSession.cancel(clearRestingFrames: true) }
                }

                if let gapRect = dragSession.landingGapRect(pageCount: doc.pageCount) {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(VellumPalette.accentColor.opacity(0.08))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(VellumPalette.accentColor.opacity(0.45), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                        )
                        .frame(width: max(40, gapRect.width - 24), height: max(40, gapRect.height - 20))
                        .position(x: gapRect.midX, y: gapRect.midY)
                        .animation(.spring(response: 0.25, dampingFraction: 0.85), value: dragSession.activeDropSlot)
                        .allowsHitTesting(false).zIndex(10)
                }

                if dragSession.isDragging {
                    FloatingPageDragDeck(
                        image: dragSession.dragPreviewImage,
                        pageCount: dragSession.draggedIndices.count,
                        cardSize: dragSession.dragPreviewSize,
                        location: dragSession.dragLocation
                    )
                    .zIndex(20)
                }
            }
            .coordinateSpace(name: dragCoordSpace)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { dragSession.viewportSize = $0 }
            .onDisappear { dragSession.cancel() }
        } else if state.assetImage != nil || state.svgSourceText != nil {
            assetSidebarThumbnailCard
        } else {
            emptyHint(settings.t("打开文档后显示页面缩略图", "Open a PDF to browse thumbnails"))
        }
    }

    private var assetSidebarThumbnailCard: some View {
        let ratio: CGFloat = {
            if let img = state.assetImage, img.size.height > 0 { return img.size.width / img.size.height }
            if let w = state.assetMetadata?.pixelWidth, let h = state.assetMetadata?.pixelHeight, h > 0 {
                return CGFloat(w) / CGFloat(h)
            }
            return 0.75
        }()
        let clampedRatio = min(2.2, max(0.35, ratio))
        let thumbW = min(ReaderSidebarMetrics.thumbnailWidth, 186 * clampedRatio)
        let thumbH = max(56, min(200, thumbW / clampedRatio))
        let cardFill = controlActiveState == .key ? VellumPalette.emphasizedSelection : VellumPalette.selectionFill(colorScheme)

        return ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 10) {
                Button {
                    state.zoomToFit()
                } label: {
                    VStack(spacing: 6) {
                        ZStack {
                            Color.white
                            if let img = state.assetImage {
                                Image(nsImage: img)
                                    .resizable()
                                    .interpolation(.high)
                                    .scaledToFit()
                            } else {
                                Image(systemName: "square.on.circle")
                                    .font(.system(size: 28, weight: .light))
                                    .foregroundStyle(VellumPalette.accentColor)
                            }
                        }
                        .frame(width: thumbW, height: thumbH)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(Color.white, lineWidth: 2)
                        }
                        .shadow(color: .black.opacity(0.12), radius: 3, y: 1.5)

                        Text("1")
                            .font(.system(size: NSFont.systemFontSize(for: .small), weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(controlActiveState == .key ? .white : .primary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 1.5)
                    }
                    .padding(.vertical, 11)
                    .padding(.horizontal, ReaderSidebarMetrics.horizontalPadding)
                    .frame(maxWidth: .infinity)
                    .background(cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)

                if let meta = state.assetMetadata {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(meta.kind.rawValue.uppercased())
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(VellumPalette.accentColor)
                        if let w = meta.pixelWidth, let h = meta.pixelHeight {
                            Text("\(w) × \(h) px")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        if let dx = meta.dpiX, dx > 0 {
                            Text("\(Int(dx.rounded())) DPI\(meta.colorModel.map { " · \($0)" } ?? "")")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                }
            }
            .padding(.top, topContentInset + 8)
            .padding(.horizontal, 6)
            .padding(.bottom, 12)
        }
    }

    private func isPageHighlighted(_ index: Int, pageCount: Int) -> Bool {
        guard index >= 0, index < pageCount else { return false }
        return state.currentPageIndex == index || (state.selectedPageIndices.count > 1 && state.selectedPageIndices.contains(index))
    }

    private func thumbnailRow(doc: PDFDocument, page: PDFPage, index: Int, cellOffset: CGSize) -> some View {
        SidebarThumbnailCell(
            doc: doc, page: page, pageIndex: index, mutationToken: state.pageMutationToken,
            isCurrent: state.currentPageIndex == index,
            isSelected: state.selectedPageIndices.count > 1 && state.selectedPageIndices.contains(index),
            isAboveHighlighted: isPageHighlighted(index - 1, pageCount: doc.pageCount),
            isBelowHighlighted: isPageHighlighted(index + 1, pageCount: doc.pageCount),
            isBeingDragged: dragSession.draggedIndices.contains(index)
        )
        .id(index)
        .offset(cellOffset)
        .animation(dragSession.isDragging ? .spring(response: 0.25, dampingFraction: 0.85) : nil, value: dragSession.activeDropSlot)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(dragCoordSpace)) } action: { frame in
            dragSession.recordFrame(index: index, frame: frame, liveOffset: cellOffset)
        }
        .onDisappear { dragSession.removeRestingFrame(index: index) }
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named(dragCoordSpace))
                .onChanged { value in
                    dragSession.handleChanged(
                        value: value, doc: doc, page: page, index: index, state: state,
                        multiSelectRequiresPlural: true, maxPreviewWidth: 96, cachePixelWidth: 136
                    )
                }
                .onEnded { value in
                    if !dragSession.finishOrDelegateClick(at: value.location, pageCount: doc.pageCount, state: state) {
                        handleThumbnailClick(index)
                    }
                }
        )
        .contextMenu { sidebarThumbnailContextMenu(for: index) }
    }

    @ViewBuilder
    private func sidebarThumbnailContextMenu(for idx: Int) -> some View {
        let targets = state.sidebarTargets(for: idx)
        let count = targets?.count ?? state.selectedPageIndices.count
        if count > 1 {
            Text(settings.t("已选 \(count) 页", "\(count) pages selected"))
            Divider()
        }
        Button { state.rotateSelectedPages(by: 90, explicitIndices: targets) } label: {
            Label(settings.t("顺时针旋转 90°", "Rotate Clockwise 90°"), systemImage: "rotate.right")
        }
        Button { state.rotateSelectedPages(by: -90, explicitIndices: targets) } label: {
            Label(settings.t("逆时针旋转 90°", "Rotate Counterclockwise 90°"), systemImage: "rotate.left")
        }
        Divider()
        Button { state.insertBlankPage(at: idx + 1) } label: {
            Label(settings.t("插入空白页", "Insert Blank Page"), systemImage: "doc.badge.plus")
        }
        Button { state.copySelectedPages(explicitIndices: targets) } label: {
            Label(settings.t("复制页面", "Copy Pages"), systemImage: "doc.on.doc")
        }
        Button { state.extractSelectedPages(explicitIndices: targets) } label: {
            Label(settings.t("提取页面…", "Extract Pages…"), systemImage: "arrow.up.doc")
        }
        Divider()
        Button(role: .destructive) { state.deleteSelectedPages(explicitIndices: targets) } label: {
            Label(count > 1 ? settings.t("删除 \(count) 页", "Delete \(count) Pages") : settings.t("删除页面", "Delete Page"), systemImage: "trash")
        }
        .disabled(state.pageCount <= 1 || count >= state.pageCount)
    }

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
                    if let bookmark = bookmarks.first(where: { $0.id == id }) { state.jumpToBookmark(bookmark) }
                }
            }
        }
        .overlay(alignment: .bottomTrailing) {
            Button { state.addBookmark() } label: { Image(systemName: "plus").frame(width: 18, height: 16) }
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
            let activeID = selectedOutlineID ?? state.outlineSyncIndex.activeNodeID(for: state.currentPageIndex)
            let rowFill = controlActiveState == .key ? VellumPalette.emphasizedSelection : VellumPalette.selectionFill(colorScheme)
            let activeTextColor: Color = controlActiveState == .key ? .white : .primary
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(visibleRows) { row in
                            outlineRowView(row: row, isActive: row.node.id == activeID, rowFill: rowFill, activeTextColor: activeTextColor)
                                .id(row.node.id)
                        }
                    }
                    .padding(.horizontal, 6).padding(.top, topContentInset + 6).padding(.bottom, 12)
                }
                .onAppear { syncOutlineSelection(for: state.currentPageIndex, proxy: proxy, animated: false) }
                .onChange(of: state.currentPageIndex) { _, newPage in syncOutlineSelection(for: newPage, proxy: proxy, animated: true) }
                .onChange(of: state.pageMutationToken) { _, _ in syncOutlineSelection(for: state.currentPageIndex, proxy: proxy, animated: false) }
            }
        }
    }

    private func outlineRowView(row: VisibleOutlineRow, isActive: Bool, rowFill: Color, activeTextColor: Color) -> some View {
        let hasChildren = !(row.node.children?.isEmpty ?? true)
        let isExpanded = expandedOutlineIDs.contains(row.node.id)
        return HStack(spacing: 4) {
            if hasChildren {
                Button {
                    if isExpanded { expandedOutlineIDs.remove(row.node.id) } else { expandedOutlineIDs.insert(row.node.id) }
                } label: {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(isActive ? activeTextColor.opacity(0.9) : .secondary)
                        .frame(width: 14, height: 14).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                Spacer().frame(width: 14)
            }

            Button {
                selectedOutlineID = row.node.id
                if let dest = row.node.destination { state.navigateToDestination(dest) }
            } label: {
                HStack(spacing: 6) {
                    Text(row.node.displayLabel(english: settings.isEnglish))
                        .lineLimit(2)
                        .font(.system(size: 13, weight: isActive ? .semibold : .regular))
                        .foregroundStyle(isActive ? activeTextColor : .primary)
                    Spacer(minLength: 4)
                    if let pageIdx = row.node.pageIndex {
                        Text("\(pageIdx + 1)")
                            .font(.system(size: 11)).monospacedDigit()
                            .foregroundStyle(isActive ? activeTextColor.opacity(0.85) : .secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, CGFloat(row.depth) * 14 + 6)
        .padding(.trailing, 8).padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isActive ? rowFill : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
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
        guard let synced = state.outlineSyncIndex.activeNodeID(for: pageIndex) else { return }
        let ancestors = OutlineSyncIndex.ancestorIDs(for: synced)
        let needsExpand = !ancestors.isEmpty && !ancestors.allSatisfy(expandedOutlineIDs.contains)
        if needsExpand { expandedOutlineIDs.formUnion(ancestors) }
        selectedOutlineID = synced
        let scrollAction = {
            if animated { withAnimation(.easeOut(duration: 0.18)) { proxy.scrollTo(synced, anchor: .center) } }
            else { proxy.scrollTo(synced, anchor: .center) }
        }
        if needsExpand { Task { @MainActor in scrollAction() } } else { scrollAction() }
    }

    private var annotationsTab: some View {
        let _ = settings.annotationPaletteVersion
        return VStack(spacing: 0) {
            if !state.annotations.isEmpty {
                HStack(spacing: 7) {
                    ForEach(AnnotationColor.allCases) { swatch in
                        let selected = (state.annotationColorFilter == swatch)
                        Button { state.annotationColorFilter = selected ? nil : swatch } label: {
                            Circle().fill(swatch.swiftUIColor).frame(width: 14, height: 14)
                                .overlay(Circle().strokeBorder(selected ? Color.primary : Color.primary.opacity(0.22), lineWidth: selected ? 1.8 : 0.7))
                        }
                        .buttonStyle(.plain).help(swatch.label(english: settings.isEnglish))
                    }
                    Spacer()
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                Divider()
            }

            if state.filteredAnnotations.isEmpty {
                emptyHint(settings.t("划词选中文字即可添加标注", "Select text to highlight or annotate"))
            } else {
                List(state.filteredAnnotations) { item in
                    Button { state.jumpToAnnotation(item) } label: {
                        HStack(alignment: .top, spacing: 8) {
                            RoundedRectangle(cornerRadius: 2).fill(item.color.swiftUIColor).frame(width: 3.5).padding(.vertical, 2)
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 5) {
                                    Image(systemName: item.kind.iconName).font(.system(size: 10.5)).foregroundStyle(.secondary)
                                    Spacer()
                                    Text(settings.t("第 \(item.pageIndex + 1) 页", "Page \(item.pageIndex + 1)"))
                                        .font(.system(size: 11)).monospacedDigit().foregroundStyle(.tertiary)
                                }
                                if !item.quotedText.isEmpty {
                                    Text(item.quotedText).font(.system(size: 13, design: .serif)).lineLimit(3).lineSpacing(2).foregroundStyle(.primary)
                                }
                                if !item.noteText.isEmpty {
                                    HStack(alignment: .top, spacing: 4) {
                                        Image(systemName: "note.text").font(.system(size: 10)).foregroundStyle(VellumPalette.accentColor).padding(.top, 2)
                                        Text(item.noteText).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(3)
                                    }
                                    .padding(.horizontal, 6).padding(.vertical, 4)
                                    .background(.quaternary.opacity(0.65), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                }
                            }
                        }
                        .padding(.vertical, 3).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(role: .destructive) { state.deleteAnnotation(item.annotation, on: item.page) } label: {
                            Label(settings.t("删除标注", "Delete Annotation"), systemImage: "trash")
                        }
                    }
                }
                .listStyle(.sidebar)
            }
        }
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
            Text(text).font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center).lineSpacing(4).padding()
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
