import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import VellumCore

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
            docID: docID, mutationToken: mutationToken, index: index, rotation: page.rotation
        )
        ZStack(alignment: .topTrailing) {
            Group {
                if let resolvedImage {
                    Image(nsImage: resolvedImage).resizable().scaledToFit()
                } else {
                    RoundedRectangle(cornerRadius: VellumPalette.Radius.small, style: .continuous)
                        .fill(Color.primary.opacity(0.06)).aspectRatio(0.72, contentMode: .fit)
                }
            }
            .frame(maxWidth: cardWidth, maxHeight: cardWidth * 1.42)
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: VellumPalette.Radius.small, style: .continuous))
            .shadow(color: .black.opacity(isSelected ? 0.28 : 0.16), radius: isSelected ? 10 : 5, y: 3)
            .overlay(
                RoundedRectangle(cornerRadius: VellumPalette.Radius.small, style: .continuous)
                    .strokeBorder(isSelected ? VellumPalette.accentColor : Color.primary.opacity(0.12), lineWidth: isSelected ? 2.4 : 0.7)
            )

            if isSelected {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 18)).foregroundStyle(.white, VellumPalette.accentColor)
                    .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                    .offset(x: 6, y: -6)
            }
        }
        .opacity(isBeingDragged ? 0.0 : 1.0)
        .onAppear {
            if let hit = ThumbnailImageCache.shared.anyCachedThumbnail(docID: docID, mutationToken: mutationToken, index: index, rotation: page.rotation) {
                image = hit
            }
        }
        .task(id: taskKey) {
            guard !deferThumbnailRendering else { return }
            let loaded = await ThumbnailImageCache.shared.loadThumbnailCooperative(for: page, docID: docID, mutationToken: mutationToken, index: index, pixelWidth: cardWidth)
            if !Task.isCancelled, let loaded { image = loaded }
        }
    }
}

/// PDF Expert-style 2D Contact Sheet grid sharing `PageDragSessionController` with `SidebarView`.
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
    @StateObject private var dragSession = PageDragSessionController(isGrid: true)
    private let gridCoordSpace = "vellumContactSheetGridSpace"

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: cardWidth, maximum: cardWidth + 32), spacing: 20, alignment: .top)]
    }

    public var body: some View {
        let pageCount = state.document?.pageCount ?? 0
        let liveOffsets = dragSession.liveOffsets(pageCount: pageCount)

        VStack(spacing: 0) {
            actionHeaderBar.padding(.horizontal, 16).padding(.vertical, 10)
            Rectangle().fill(VellumPalette.hairlineBorder(colorScheme)).frame(height: 0.5)

            ZStack(alignment: .topLeading) {
                ScrollViewReader { proxy in
                    ScrollView {
                        if let doc = state.document, doc.pageCount > 0 {
                            LazyVGrid(columns: columns, spacing: 24) {
                                ForEach(0..<doc.pageCount, id: \.self) { idx in
                                    if let page = doc.page(at: idx) {
                                        thumbnailCard(doc: doc, page: page, index: idx, liveOffset: liveOffsets[idx] ?? .zero)
                                            .id(idx)
                                    }
                                }
                            }
                            .padding(24)
                            .background(EnclosingScrollViewFinder { dragSession.autoScroller.scrollView = $0 })
                            .contentShape(Rectangle())
                            .onTapGesture { if !dragSession.isDragging { state.clearThumbnailSelection() } }
                        }
                    }
                    .onAppear { if state.currentPageIndex > 0 { proxy.scrollTo(state.currentPageIndex, anchor: .center) } }
                    .onChange(of: state.pageMutationToken) { _, _ in dragSession.cancel(clearRestingFrames: true) }
                }
                .onDrop(of: [.fileURL], isTargeted: nil) { acceptExternalPDFDrop($0, into: state, at: state.pageCount) }

                if let gapRect = dragSession.landingGapRect(pageCount: pageCount) {
                    RoundedRectangle(cornerRadius: VellumPalette.Radius.small + 2, style: .continuous)
                        .fill(VellumPalette.accentColor.opacity(0.08))
                        .overlay(
                            RoundedRectangle(cornerRadius: VellumPalette.Radius.small + 2, style: .continuous)
                                .strokeBorder(VellumPalette.accentColor.opacity(0.45), style: StrokeStyle(lineWidth: 1.6, dash: [5, 4]))
                        )
                        .frame(width: max(48, gapRect.width - 12), height: max(48, gapRect.height - 34))
                        .position(x: gapRect.midX, y: gapRect.minY + (gapRect.height - 26) * 0.5)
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
            .coordinateSpace(name: gridCoordSpace)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { dragSession.viewportSize = $0 }
            .onDisappear { dragSession.cancel() }
        }
        .background(VellumPalette.canvasBackground(colorScheme))
    }

    private var actionHeaderBar: some View {
        let noSel = state.selectedPageIndices.isEmpty
        return HStack(spacing: 10) {
            VellumGlassGroup(spacing: 6) {
                HStack(spacing: 4) {
                    toolbarButton(settings.t("插入空白页", "Insert Blank Page"), icon: "doc.badge.plus", disabled: state.document == nil) { state.insertBlankPage() }
                    toolbarButton(settings.t("追加文件", "Append File"), icon: "folder.badge.plus", disabled: state.document == nil) { state.promptAppendPDFFile() }
                    Divider().frame(height: 18).padding(.horizontal, 2)
                    toolbarButton(settings.t("旋转", "Rotate"), icon: "rotate.right", disabled: noSel) { state.rotateSelectedPages(by: 90) }
                    toolbarButton(settings.t("复制", "Copy"), icon: "doc.on.doc", disabled: noSel) { state.copySelectedPages() }
                    toolbarButton(settings.t("粘贴", "Paste"), icon: "doc.on.clipboard", disabled: !clipboard.hasPages) { state.pasteCopiedPages() }
                    toolbarButton(settings.t("提取", "Extract"), icon: "arrow.up.doc", disabled: noSel) { state.extractSelectedPages() }
                    toolbarButton(settings.t("删除", "Delete"), icon: "trash", tint: .red, disabled: noSel || state.selectedPageIndices.count >= state.pageCount) { state.deleteSelectedPages() }
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .vellumGlassRounded(VellumPalette.Radius.medium, interactive: true)
            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                if !noSel {
                    Text(settings.t("已选 \(state.selectedPageIndices.count) 页", "\(state.selectedPageIndices.count) selected"))
                        .font(.system(size: 11.5, weight: .medium)).monospacedDigit().foregroundStyle(VellumPalette.accentColor)
                }
                let allSelected = (state.selectedPageIndices.count == state.pageCount)
                Button(allSelected ? settings.t("取消全选", "Deselect") : settings.t("全选", "Select All")) {
                    allSelected ? state.clearThumbnailSelection() : state.selectAllThumbnails()
                }
                .buttonStyle(.bordered).controlSize(.small)

                Slider(value: $cardWidth, in: 120...240, step: 12)
                    .frame(width: 82)
                    .help(settings.t("调整缩略图大小", "Resize thumbnails"))

                Button(settings.t("完成", "Done")) {
                    onCloseContactSheet(state.selectedPageIndices.sorted().first ?? state.currentPageIndex)
                }
                .buttonStyle(.borderedProminent).controlSize(.small)
            }
        }
    }

    private func toolbarButton(_ title: String, icon: String, tint: Color = .primary, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 12.5, weight: .medium))
                Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(disabled ? Color.secondary.opacity(0.45) : tint)
            .padding(.horizontal, 8).padding(.vertical, 5)
            .contentShape(RoundedRectangle(cornerRadius: VellumPalette.Radius.small, style: .continuous))
        }
        .buttonStyle(.plain).disabled(disabled)
    }

    private func thumbnailCard(doc: PDFDocument, page: PDFPage, index: Int, liveOffset: CGSize) -> some View {
        let isSelected = state.selectedPageIndices.contains(index)
        let isCurrent = state.currentPageIndex == index
        let isBeingDragged = dragSession.draggedIndices.contains(index)

        return VStack(spacing: 8) {
            ContactSheetCardImage(
                doc: doc, page: page, index: index, mutationToken: state.pageMutationToken,
                cardWidth: cardWidth, isSelected: isSelected, isBeingDragged: isBeingDragged,
                deferThumbnailRendering: deferThumbnailRendering
            )
            .opacity(hiddenHeroIndex == index ? 0 : 1)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(paneCoordSpaceName)) } action: { onCardFrameChanged?(index, $0) }

            Text("\(index + 1)")
                .font(.system(size: 12, weight: isSelected || isCurrent ? .semibold : .regular, design: .monospaced))
                .foregroundStyle(isSelected ? VellumPalette.onAccentColor : (isCurrent ? VellumPalette.accentColor : .secondary))
                .padding(.horizontal, 8).padding(.vertical, 2)
                .background(
                    isSelected ? VellumPalette.accentColor : (isCurrent ? VellumPalette.accentColor.opacity(0.14) : .clear),
                    in: RoundedRectangle(cornerRadius: VellumPalette.Radius.small, style: .continuous)
                )
                .opacity(isBeingDragged ? 0.0 : 1.0)
        }
        .padding(6)
        .offset(liveOffset)
        .animation(dragSession.isDragging ? .spring(response: 0.25, dampingFraction: 0.85) : nil, value: dragSession.activeDropSlot)
        .contentShape(Rectangle())
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(gridCoordSpace)) } action: { gridFrame in
            dragSession.recordFrame(index: index, frame: gridFrame, liveOffset: liveOffset)
        }
        .onDisappear { dragSession.removeRestingFrame(index: index) }
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named(gridCoordSpace))
                .onChanged { value in
                    dragSession.handleChanged(
                        value: value, doc: doc, page: page, index: index, state: state,
                        multiSelectRequiresPlural: false, maxPreviewWidth: min(CGFloat(cardWidth) * 0.78, 136),
                        cachePixelWidth: cardWidth
                    )
                }
                .onEnded { value in
                    guard !dragSession.finishOrDelegateClick(at: value.location, pageCount: doc.pageCount, state: state) else { return }
                    let flags = NSEvent.modifierFlags
                    if (NSApp.currentEvent?.clickCount ?? 1) >= 2 && !flags.contains(.command) && !flags.contains(.shift) {
                        state.jumpToPage(index + 1)
                        onCloseContactSheet(index)
                    } else {
                        state.selectThumbnail(index: index, commandPressed: flags.contains(.command), shiftPressed: flags.contains(.shift))
                    }
                }
        )
        .contextMenu { cardContextMenu(for: index) }
    }

    @ViewBuilder
    private func cardContextMenu(for index: Int) -> some View {
        Button { state.insertBlankPage(at: index) } label: { Label(settings.t("在之前插入空白页", "Insert Blank Page Before"), systemImage: "doc.badge.plus") }
        Button { state.insertBlankPage(at: index + 1) } label: { Label(settings.t("在之后插入空白页", "Insert Blank Page After"), systemImage: "doc.badge.plus") }
        Button { state.promptAppendPDFFile(at: index + 1) } label: { Label(settings.t("在之后插入文档…", "Append File After…"), systemImage: "folder.badge.plus") }
        Divider()
        Button {
            ensureSelected(index)
            state.rotateSelectedPages(by: 90)
        } label: { Label(settings.t("顺时针旋转 90°", "Rotate Clockwise 90°"), systemImage: "rotate.right") }
        Button {
            ensureSelected(index)
            state.rotateSelectedPages(by: -90)
        } label: { Label(settings.t("逆时针旋转 90°", "Rotate Counter-Clockwise 90°"), systemImage: "rotate.left") }
        Divider()
        Button {
            ensureSelected(index)
            state.copySelectedPages()
        } label: { Label(settings.t("复制页面", "Copy Pages"), systemImage: "doc.on.doc") }
        Button { state.pasteCopiedPages(at: index + 1) } label: { Label(settings.t("粘贴页面到此之后", "Paste Pages After"), systemImage: "doc.on.clipboard") }
            .disabled(!clipboard.hasPages)
        Button {
            ensureSelected(index)
            state.extractSelectedPages()
        } label: { Label(settings.t("提取为新文档…", "Extract as New PDF…"), systemImage: "arrow.up.doc") }
        Divider()
        Button(role: .destructive) {
            ensureSelected(index)
            state.deleteSelectedPages()
        } label: { Label(settings.t("删除页面", "Delete Pages"), systemImage: "trash") }
            .disabled(state.pageCount <= 1)
    }

    private func ensureSelected(_ index: Int) {
        if !state.selectedPageIndices.contains(index) {
            state.selectThumbnail(index: index, commandPressed: false, shiftPressed: false)
        }
    }
}
