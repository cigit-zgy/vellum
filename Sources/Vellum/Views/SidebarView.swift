import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

enum ReaderSidebarMetrics {
    static let thumbnailWidth: CGFloat = 132
    static let horizontalPadding: CGFloat = 10
    // Reserve room for the scrollbar even when macOS displays it permanently.
    static let minimumWidth = thumbnailWidth + 2 * horizontalPadding + 16
    static let maximumWidth: CGFloat = 300
    static let collapseWidth = minimumWidth - 38

    static func width(for requestedWidth: CGFloat, availableWidth: CGFloat) -> CGFloat {
        let maximum = min(maximumWidth, max(minimumWidth, availableWidth))
        return min(maximum, max(minimumWidth, requestedWidth))
    }
}

/// Async thumbnail card matching Apple Preview's sidebar thumbnail style,
/// displaying physical 1-based page numbers (1, 2, 3...) and supporting drag-to-reorder.
private struct SidebarThumbnailCell: View {
    let doc: PDFDocument
    let page: PDFPage
    let pageIndex: Int
    let mutationToken: Int
    let isCurrent: Bool
    let isSelected: Bool
    let dropSide: DropInsertSide?

    @State private var image: NSImage? = nil
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.controlActiveState) private var controlActiveState

    private var isHighlighted: Bool { isCurrent || isSelected }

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
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity)
        .background(
            isHighlighted ? cardFill : Color.clear,
            in: RoundedRectangle(cornerRadius: VellumPalette.Radius.medium, style: .continuous)
        )
        .accessibilityAddTraits(isCurrent || isSelected ? .isSelected : [])
        .overlay(alignment: .top) {
            if dropSide == .before {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(VellumPalette.accentColor)
                    .frame(height: 3)
                    .padding(.horizontal, 12)
            }
        }
        .overlay(alignment: .bottom) {
            if dropSide == .after {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(VellumPalette.accentColor)
                    .frame(height: 3)
                    .padding(.horizontal, 12)
            }
        }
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
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// 1:1 Apple Preview native translucent sidebar — no redundant in-sidebar tab bar;
/// supports physical page thumbnails with Preview drag-reorder, dynamically localized Outline, and Notes.
struct SidebarView: View {
    @ObservedObject var state: ReaderState
    @ObservedObject private var settings = AppSettings.shared
    @State private var sidebarDropIndicator: PageDropIndicator? = nil
    @State private var visibleThumbnailIndices: Set<Int> = []

    var body: some View {
        Group {
            switch state.sidebarTab {
            case .thumbnails:
                if let doc = state.document, doc.pageCount > 0 {
                    let docToken = "\(ObjectIdentifier(doc).hashValue)-\(state.pageMutationToken)"
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 12) {
                                ForEach(0..<doc.pageCount, id: \.self) { idx in
                                    if let page = doc.page(at: idx) {
                                        Button {
                                            handleThumbnailClick(idx)
                                        } label: {
                                            SidebarThumbnailCell(
                                                doc: doc,
                                                page: page,
                                                pageIndex: idx,
                                                mutationToken: state.pageMutationToken,
                                                isCurrent: state.currentPageIndex == idx,
                                                isSelected: state.selectedPageIndices.count > 1 && state.selectedPageIndices.contains(idx),
                                                dropSide: sidebarDropIndicator?.index == idx ? sidebarDropIndicator?.side : nil
                                            )
                                        }
                                        .buttonStyle(.plain)
                                        .id(idx)
                                        .onGeometryChange(for: Bool.self) { geometry in
                                            guard let viewport = geometry.bounds(of: .scrollView) else { return false }
                                            let row = geometry.frame(in: .scrollView)
                                            return row.maxY > 0 && row.minY < viewport.height
                                        } action: { visible in
                                            if visible { visibleThumbnailIndices.insert(idx) }
                                            else { visibleThumbnailIndices.remove(idx) }
                                        }
                                        .onDisappear { visibleThumbnailIndices.remove(idx) }
                                        .onDrag {
                                            let payload = "vellum-page|\(docToken)|\(idx)"
                                            return NSItemProvider(object: payload as NSString)
                                        }
                                        .onDrop(of: [.plainText, .fileURL], delegate: SidebarThumbnailDropDelegate(
                                            targetIndex: idx,
                                            expectedDocToken: docToken,
                                            cellHeight: sidebarCellHeight(for: page),
                                            state: state,
                                            dropIndicator: $sidebarDropIndicator
                                        ))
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
                            .padding(.vertical, 12)
                            .padding(.horizontal, ReaderSidebarMetrics.horizontalPadding)
                        }
                        .onAppear {
                            if state.currentPageIndex > 0 { proxy.scrollTo(state.currentPageIndex) }
                        }
                        .onChange(of: state.currentPageIndex) { _, newIdx in
                            state.syncSidebarSelectionToCurrentPage()
                            if !visibleThumbnailIndices.contains(newIdx) {
                                proxy.scrollTo(newIdx)
                            }
                        }
                    }
                } else {
                    emptyHint(settings.t("打开文档后显示页面缩略图", "Open a PDF to browse thumbnails"))
                }

            case .outline:
                if state.outlineNodes.isEmpty {
                    emptyHint(settings.t("该文档没有内置目录", "No Table of Contents"))
                } else {
                    List(state.outlineNodes, children: \.children) { node in
                        Button {
                            if let dest = node.destination, dest.page?.document === state.document {
                                state.pdfView?.go(to: dest)
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Text(node.displayLabel(english: settings.isEnglish))
                                    .lineLimit(2)
                                    .font(.system(size: 13))
                                Spacer(minLength: 4)
                                if let page = node.destination?.page, let doc = state.document {
                                    let index = doc.index(for: page)
                                    if index != NSNotFound {
                                        Text("\(index + 1)")
                                            .font(.system(size: 11))
                                            .monospacedDigit()
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .listStyle(.sidebar)
                }

            case .annotations:
                annotationsTab

            case .bookmarks:
                bookmarksTab
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SidebarVibrancyBackground().ignoresSafeArea())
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

    private var annotationsTab: some View {
        VStack(spacing: 0) {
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

    /// Preview-style selection: click selects and jumps, ⌘-click toggles, ⇧-click extends.
    private func handleThumbnailClick(_ idx: Int) {
        let flags = NSEvent.modifierFlags.intersection([.command, .shift])
        if flags.isEmpty {
            state.selectThumbnail(index: idx, commandPressed: false, shiftPressed: false)
            state.jumpToPage(idx + 1)
        } else {
            if state.selectedPageIndices.isEmpty {
                state.selectThumbnail(index: state.currentPageIndex, commandPressed: false, shiftPressed: false)
            }
            state.selectThumbnail(index: idx, commandPressed: flags.contains(.command), shiftPressed: flags.contains(.shift))
        }
    }

    /// Mirrors SidebarThumbnailCell sizing (thumbnail + label + vertical padding).
    private func sidebarCellHeight(for page: PDFPage) -> CGFloat {
        let bounds = page.bounds(for: .cropBox)
        let ratio = bounds.height > 0 ? bounds.width / bounds.height : 0.72
        let width = min(ReaderSidebarMetrics.thumbnailWidth, 186 * ratio)
        let height = ratio > 0 ? width / ratio : 186
        return height + 6 + 18 + 14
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

@MainActor
private struct SidebarThumbnailDropDelegate: DropDelegate {
    let targetIndex: Int
    let expectedDocToken: String
    let cellHeight: CGFloat
    let state: ReaderState
    @Binding var dropIndicator: PageDropIndicator?

    private func computeSide(for info: DropInfo) -> DropInsertSide {
        info.location.y > cellHeight / 2 ? .after : .before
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
        return DropProposal(operation: info.hasItemsConforming(to: [.fileURL]) ? .copy : .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        let side = computeSide(for: info)
        let insertionSlot = (side == .after) ? (targetIndex + 1) : targetIndex
        dropIndicator = nil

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

        guard let provider = info.itemProviders(for: [.plainText]).first else { return false }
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
