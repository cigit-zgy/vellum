import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// High-speed in-memory cache for Retina page thumbnails invalidated whenever pages mutate.
@MainActor
final class ThumbnailImageCache {
    static let shared = ThumbnailImageCache()
    private let cache = NSCache<NSString, NSImage>()

    private init() {
        cache.countLimit = 400
    }

    func thumbnail(for page: PDFPage, docID: ObjectIdentifier, mutationToken: Int, index: Int, pixelWidth: CGFloat) -> NSImage {
        let bucket = Int((pixelWidth / 40.0).rounded()) * 40
        let key = "\(docID)-\(mutationToken)-\(index)-\(page.rotation)-\(bucket)" as NSString
        if let hit = cache.object(forKey: key) {
            return hit
        }
        let targetSize = CGSize(width: CGFloat(bucket) * 2.0, height: CGFloat(bucket) * 2.8)
        let img = page.thumbnail(of: targetSize, for: .cropBox)
        cache.setObject(img, forKey: key)
        return img
    }
}

/// PDF Expert-style full Page Thumbnails manager grid:
/// - Click / Cmd+Click multi-select / Shift+Click range select / Cmd+A select all
/// - Drag-and-drop single or multi-page reorder + external PDF drop to insert
/// - Liquid Glass action bar: Insert Page, Append File, Rotate, Copy, Paste, Extract, Delete
public struct PageThumbnailsView: View {
    @ObservedObject var state: ReaderState
    @ObservedObject private var settings = AppSettings.shared

    @State private var cardWidth: Double = 164
    @State private var draggingPageIndex: Int? = nil
    @State private var dropTargetIndex: Int? = nil

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: cardWidth, maximum: cardWidth + 32), spacing: 20, alignment: .top)]
    }

    public var body: some View {
        VStack(spacing: 0) {
            actionHeaderBar
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

            Divider()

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
                handleExternalPDFDrop(providers, at: nil)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onKeyPress(.delete) {
            if !state.selectedPageIndices.isEmpty {
                state.deleteSelectedPages()
                return .handled
            }
            return .ignored
        }
        .onKeyPress(.escape) {
            if !state.selectedPageIndices.isEmpty {
                state.clearThumbnailSelection()
            } else {
                state.showPageThumbnails = false
            }
            return .handled
        }
    }

    // MARK: - PDF Expert Liquid Glass Action Bar

    private var actionHeaderBar: some View {
        HStack(spacing: 10) {
            VellumGlassGroup(spacing: 6) {
                HStack(spacing: 4) {
                    toolbarActionButton(
                        title: settings.t("插入空白页", "Insert Page"),
                        icon: "doc.badge.plus",
                        disabled: state.document == nil
                    ) {
                        state.insertBlankPage()
                    }

                    toolbarActionButton(
                        title: settings.t("追加 PDF", "Append File"),
                        icon: "folder.badge.plus",
                        disabled: state.document == nil
                    ) {
                        state.promptAppendPDFFile()
                    }

                    Divider().frame(height: 18).padding(.horizontal, 2)

                    toolbarActionButton(
                        title: settings.t("旋转", "Rotate"),
                        icon: "rotate.right",
                        disabled: state.document == nil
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
                        disabled: !PDFPageClipboard.shared.hasPages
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
                .vellumGlassCapsule(interactive: true)
            }

            Spacer(minLength: 8)

            // Selection summary + Select All
            HStack(spacing: 8) {
                if !state.selectedPageIndices.isEmpty {
                    Text(settings.t("已选 \(state.selectedPageIndices.count) 页", "\(state.selectedPageIndices.count) selected"))
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(Color.accentColor)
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
                    state.showPageThumbnails = false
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
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    // MARK: - Individual Page Card

    private func thumbnailCard(doc: PDFDocument, page: PDFPage, index: Int) -> some View {
        let isSelected = state.selectedPageIndices.contains(index)
        let isCurrent = state.currentPageIndex == index
        let isDropHover = dropTargetIndex == index
        let thumb = ThumbnailImageCache.shared.thumbnail(
            for: page,
            docID: ObjectIdentifier(doc),
            mutationToken: state.pageMutationToken,
            index: index,
            pixelWidth: cardWidth
        )

        return VStack(spacing: 8) {
            ZStack(alignment: .topTrailing) {
                Image(nsImage: thumb)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: cardWidth, maxHeight: cardWidth * 1.42)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .shadow(color: .black.opacity(isSelected ? 0.28 : 0.16), radius: isSelected ? 10 : 5, y: 3)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(
                                isDropHover ? Color.orange : (isSelected ? Color.accentColor : Color.primary.opacity(0.12)),
                                lineWidth: isDropHover ? 3.0 : (isSelected ? 2.5 : 0.7)
                            )
                    )

                // Selection checkmark badge (PDF Expert style)
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(.white, Color.accentColor)
                        .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                        .offset(x: 6, y: -6)
                }
            }
            .overlay(alignment: .leading) {
                if isDropHover {
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: 4)
                        .offset(x: -10)
                }
            }

            HStack(spacing: 4) {
                Text("\(index + 1)")
                    .font(.system(size: 11.5, weight: isSelected || isCurrent ? .semibold : .regular, design: .monospaced))
                    .foregroundStyle(isSelected ? Color.white : (isCurrent ? Color.accentColor : .secondary))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(
                        isSelected ? Color.accentColor : (isCurrent ? Color.accentColor.opacity(0.14) : Color.clear),
                        in: Capsule()
                    )
            }
        }
        .padding(6)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            state.jumpToPage(index + 1)
            state.showPageThumbnails = false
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
            draggingPageIndex = index
            if !state.selectedPageIndices.contains(index) {
                state.selectThumbnail(index: index, commandPressed: false, shiftPressed: false)
            }
            return NSItemProvider(object: "vellum-page:\(index)" as NSString)
        }
        .onDrop(of: [.plainText, .fileURL], delegate: PageCardDropDelegate(
            targetIndex: index,
            state: state,
            draggingPageIndex: $draggingPageIndex,
            dropTargetIndex: $dropTargetIndex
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
                Label(settings.t("在之后插入 PDF 文件…", "Append PDF File After…"), systemImage: "folder.badge.plus")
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
            .disabled(!PDFPageClipboard.shared.hasPages)

            Button {
                ensureTargetSelected(index)
                state.extractSelectedPages()
            } label: {
                Label(settings.t("提取为新 PDF…", "Extract as New PDF…"), systemImage: "arrow.up.doc")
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
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !fileProviders.isEmpty else { return false }
        for provider in fileProviders {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                guard let data = item as? Data,
                      let url = URL(dataRepresentation: data, relativeTo: nil),
                      url.pathExtension.lowercased() == "pdf" else { return }
                Task { @MainActor in
                    state.appendPDFFiles([url], at: index)
                }
            }
        }
        return true
    }
}

@MainActor
private struct PageCardDropDelegate: DropDelegate {
    let targetIndex: Int
    let state: ReaderState
    @Binding var draggingPageIndex: Int?
    @Binding var dropTargetIndex: Int?

    func dropEntered(info: DropInfo) {
        dropTargetIndex = targetIndex
    }

    func dropExited(info: DropInfo) {
        if dropTargetIndex == targetIndex {
            dropTargetIndex = nil
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        if draggingPageIndex != nil {
            return DropProposal(operation: .move)
        }
        return DropProposal(operation: .copy)
    }

    func performDrop(info: DropInfo) -> Bool {
        defer {
            dropTargetIndex = nil
            draggingPageIndex = nil
        }

        // 1. Internal page reorder drag
        if let src = draggingPageIndex {
            if src != targetIndex {
                state.movePages(draggedSourceIndex: src, to: targetIndex)
            }
            return true
        }

        // 2. External PDF file dropped right onto a page card -> insert right after it
        let fileProviders = info.itemProviders(for: [.fileURL])
        guard !fileProviders.isEmpty else { return false }
        for provider in fileProviders {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                guard let data = item as? Data,
                      let url = URL(dataRepresentation: data, relativeTo: nil),
                      url.pathExtension.lowercased() == "pdf" else { return }
                Task { @MainActor in
                    state.appendPDFFiles([url], at: targetIndex + 1)
                }
            }
        }
        return true
    }
}
