import AppKit
import SwiftUI
import UniformTypeIdentifiers

public struct ContentView: View {
    @ObservedObject public var state: ReaderState
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.openSettings) private var openSettings
    @State private var pageInput: String = "1"
    @FocusState private var searchFieldFocused: Bool

    public init(state: ReaderState) {
        self.state = state
    }

    public var body: some View {
        NavigationSplitView(columnVisibility: Binding(
            get: { (state.showSidebar && !state.isPureFullScreen) ? .all : .detailOnly },
            set: { if !state.isPureFullScreen { state.showSidebar = ($0 != .detailOnly) } }
        )) {
            SidebarView(state: state)
        } detail: {
            GeometryReader { geo in
                ZStack(alignment: .top) {
                    if state.document != nil {
                        VellumPDFView(state: state)
                            .ignoresSafeArea(state.isPureFullScreen ? .all : .container, edges: state.isPureFullScreen ? .all : .bottom)
                            .opacity(state.showPageThumbnails ? 0 : 1)
                            .allowsHitTesting(!state.showPageThumbnails)

                        if state.showPageThumbnails {
                            PageThumbnailsView(state: state)
                                .transition(.opacity)
                                .zIndex(18)
                        }
                    } else {
                        welcomeDropZone
                    }

                    // PDF Expert floating color/style bubble right above selected text
                    if let selCtx = state.selectionPopover, state.document != nil {
                        SelectionAnnotationBubble(
                            state: state,
                            context: selCtx,
                            containerSize: geo.size
                        )
                        .transition(.scale(scale: 0.92).combined(with: .opacity))
                        .zIndex(30)
                    }

                    // PDF Expert floating edit/recolor/note/delete bubble for clicked annotation
                    if let editCtx = state.editingAnnotation, state.document != nil {
                        EditAnnotationBubble(
                            state: state,
                            context: editCtx,
                            containerSize: geo.size
                        )
                        .transition(.scale(scale: 0.92).combined(with: .opacity))
                        .zIndex(31)
                    }

                    // Pure Full Screen hover-reveal Liquid Glass top bar (only visible when cursor hits top edge)
                    if state.isPureFullScreen && state.showFullScreenHoverBar && state.document != nil {
                        PureFullScreenTopBar(state: state)
                            .padding(.top, 14)
                            .transition(.move(edge: .top).combined(with: .opacity))
                            .zIndex(40)
                    }

                    // Area-box mode subtle top pill hint
                    if state.isAreaSelectionMode && !state.showSearchBar && !(state.isPureFullScreen && state.showFullScreenHoverBar) {
                        HStack(spacing: 8) {
                            Image(systemName: "rectangle.dashed")
                                .foregroundStyle(settings.defaultAnnotationColor.swiftUIColor)
                            Text(settings.t("拖动框选公式或图表区域 · 按 Esc 退出框选", "Drag to box an equation or figure · Press Esc to exit"))
                                .font(.system(size: 12, weight: .medium))
                            Button {
                                state.isAreaSelectionMode = false
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .vellumGlassCapsule(interactive: true)
                        .padding(.top, 12)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .zIndex(25)
                    }

                    // Inline Preview-style Liquid Glass Find bar (Cmd+F)
                    if state.showSearchBar && state.document != nil {
                        findBar
                            .padding(.top, 12)
                            .transition(.move(edge: .top).combined(with: .opacity))
                            .zIndex(35)
                    }

                    // Subtle bottom Liquid Glass status pill for hot-reload / SyncTeX / annotation feedback
                    if let msg = state.statusMessage {
                        VStack {
                            Spacer()
                            HStack(spacing: 6) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                                Text(msg)
                                    .font(.system(size: 12, weight: .medium))
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .vellumGlassCapsule()
                            .padding(.bottom, 18)
                        }
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                        .zIndex(20)
                    }
                }
            }
        }
        .background(PureFullScreenBridge(state: state))
        .toolbar(state.isPureFullScreen ? .hidden : .visible, for: .windowToolbar)
        .navigationTitle(windowTitle)
        .navigationSubtitle(windowSubtitle)
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button {
                    openFilePanel()
                } label: {
                    Label(settings.t("打开", "Open"), systemImage: "folder")
                }
                .help(settings.t("打开 PDF (⌘O)", "Open PDF (⌘O)"))

                if state.document != nil {
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            state.togglePageThumbnails()
                        }
                    } label: {
                        Label(
                            settings.t("页面缩略图", "Page Thumbnails"),
                            systemImage: state.showPageThumbnails ? "square.grid.2x2.fill" : "square.grid.2x2"
                        )
                        .foregroundStyle(state.showPageThumbnails ? Color.accentColor : .primary)
                    }
                    .help(settings.t("页面缩略图管理：增删/排序/旋转/复制粘贴/提取 (⇧⌘T)", "Page Thumbnails Manager: Insert/Append/Reorder/Rotate/Paste/Extract/Delete (⇧⌘T)"))
                }
            }

            ToolbarItemGroup(placement: .principal) {
                if state.document != nil {
                    HStack(spacing: 4) {
                        Button { state.goToPreviousPage() } label: {
                            Image(systemName: "chevron.left")
                        }
                        .help(settings.t("上一页", "Previous Page"))

                        TextField("", text: $pageInput)
                            .frame(width: 44)
                            .multilineTextAlignment(.center)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                            .onSubmit {
                                if let num = Int(pageInput.trimmingCharacters(in: .whitespaces)) {
                                    state.jumpToPage(num)
                                }
                            }

                        Text("/ \(state.pageCount)")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.secondary)

                        Button { state.goToNextPage() } label: {
                            Image(systemName: "chevron.right")
                        }
                        .help(settings.t("下一页", "Next Page"))
                    }
                }
            }

            ToolbarItemGroup(placement: .primaryAction) {
                if state.document != nil {
                    Button { state.zoomOut() } label: { Image(systemName: "minus.magnifyingglass") }
                        .help(settings.t("缩小 (⌘-)", "Zoom Out (⌘-)"))
                    Button { state.zoomToFit() } label: {
                        Text("\(state.scalePercent)%")
                            .font(.system(size: 11.5, design: .monospaced))
                            .frame(minWidth: 40)
                    }
                    .help(settings.t("适应窗口宽度 (⌘9)", "Fit Window (⌘9)"))
                    Button { state.zoomIn() } label: { Image(systemName: "plus.magnifyingglass") }
                        .help(settings.t("放大 (⌘+)", "Zoom In (⌘+)"))

                    // Area box annotation toggle (for equations/figures; text annotation stays clean hover-only)
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            state.isAreaSelectionMode.toggle()
                        }
                    } label: {
                        Label(
                            settings.t("框选", "Box"),
                            systemImage: state.isAreaSelectionMode ? "rectangle.dashed.badge.record" : "rectangle.dashed"
                        )
                        .foregroundStyle(state.isAreaSelectionMode ? Color.accentColor : .primary)
                    }
                    .help(settings.t("区域框选标注（圈出公式/图表）", "Area Box Annotation (Equations / Figures)"))

                    Picker(settings.t("版式", "Layout"), selection: $state.displayLayout) {
                        ForEach(DisplayLayoutMode.allCases) { mode in
                            Label(mode.label(english: settings.isEnglish), systemImage: mode.iconName).tag(mode)
                        }
                    }
                    .pickerStyle(.menu)
                    .help(settings.t("切换连续 / 单页 / 双页对照", "Switch Continuous / Single / Two-Page Layout"))

                    Picker(settings.t("外观", "Appearance"), selection: Binding(
                        get: { state.appearance },
                        set: { state.setAppearance($0) }
                    )) {
                        ForEach(ReadingAppearance.allCases) { app in
                            Label(app.label(english: settings.isEnglish), systemImage: app.iconName).tag(app)
                        }
                    }
                    .pickerStyle(.menu)
                    .help(settings.t("5K 护眼外观（原色 / 暖羊皮纸 / 深色护眼）", "5K Eye-Care Appearance"))

                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            state.showSearchBar.toggle()
                        }
                        if state.showSearchBar {
                            searchFieldFocused = true
                        }
                    } label: {
                        Label(settings.t("搜索", "Search"), systemImage: "magnifyingglass")
                    }
                    .help(settings.t("搜索全文 (⌘F)", "Find in Document (⌘F)"))

                    Button {
                        state.togglePureFullScreen()
                    } label: {
                        Label(settings.t("完全全屏", "Pure Full Screen"), systemImage: "arrow.up.left.and.arrow.down.right")
                    }
                    .help(settings.t("纯净无边完全全屏 (⇧⌘F)", "Pure Borderless Full Screen (⇧⌘F)"))

                    Button {
                        state.reloadCurrentDocumentPreservingPosition()
                    } label: {
                        Label(settings.t("刷新", "Reload"), systemImage: "arrow.clockwise")
                    }
                    .help(settings.t("手动无感刷新并保持当前位置 (⌘R)", "Hot Reload Preserving Position (⌘R)"))
                }

                // Preferences button (⌘,)
                Button {
                    openSettings()
                } label: {
                    Label(settings.t("设置", "Preferences"), systemImage: "gearshape")
                }
                .help(settings.t("偏好设置 (⌘,)", "Preferences (⌘,)"))
            }
        }
        .onChange(of: state.currentPageIndex) { _, newIdx in
            pageInput = "\(newIdx + 1)"
        }
        .onChange(of: state.showSearchBar) { _, shown in
            if shown { searchFieldFocused = true }
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleDrop(providers)
        }
        .frame(minWidth: 780, minHeight: 540)
    }

    private var windowTitle: String {
        let base = state.fileURL?.lastPathComponent ?? "Vellum"
        return state.hasUnsavedAnnotations ? "\(base) •" : base
    }

    private var windowSubtitle: String {
        if state.pageCount > 0 {
            return settings.t(
                "第 \(state.currentPageIndex + 1) / \(state.pageCount) 页",
                "Page \(state.currentPageIndex + 1) of \(state.pageCount)"
            )
        }
        return settings.t("macOS 原生 PDF 阅读器", "Native macOS PDF Reader")
    }

    private var findBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField(settings.t("搜索文档…", "Find in document…"), text: $state.searchQuery)
                .textFieldStyle(.plain)
                .frame(width: 220)
                .focused($searchFieldFocused)
                .onSubmit { state.performSearch(state.searchQuery) }
            if !state.searchHits.isEmpty {
                Text("\(state.activeSearchIndex + 1) / \(state.searchHits.count)")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                Button { state.previousSearchHit() } label: { Image(systemName: "chevron.up") }
                    .buttonStyle(.plain)
                Button { state.nextSearchHit() } label: { Image(systemName: "chevron.down") }
                    .buttonStyle(.plain)
            }
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    state.showSearchBar = false
                }
                state.pdfView?.highlightedSelections = nil
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .vellumGlassCapsule(interactive: true)
    }

    private var welcomeDropZone: some View {
        VStack(spacing: 16) {
            Image(systemName: "doc.text.magnifyingglass")
                .font(.system(size: 50, weight: .light))
                .foregroundStyle(.secondary)
            Text("Vellum")
                .font(.system(size: 28, weight: .semibold))
            Text(settings.t(
                "拖入任意 PDF 文件，或按 ⌘O 打开\n划词即弹彩色标注气泡（高亮 / 下划线 / 删除线 / 笔记）· 重编译自动保位 · ⇧⌘F 纯净全屏",
                "Drop any PDF here or press ⌘O to open\nSelect text to annotate (Highlight / Underline / Strikeout / Notes) · Auto hot-reload · ⇧⌘F Pure Full Screen"
            ))
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .lineSpacing(5)
            HStack(spacing: 12) {
                Button(settings.t("打开 PDF 文件…", "Open PDF…")) {
                    openFilePanel()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button(settings.t("偏好设置", "Preferences")) {
                    openSettings()
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }

    public func openFilePanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        if panel.runModal() == .OK {
            let urls = panel.urls.filter { $0.pathExtension.lowercased() == "pdf" }
            guard let first = urls.first else { return }
            if state.document == nil {
                state.openFile(first)
                for extra in urls.dropFirst() {
                    WindowRouter.shared.routeExternalURL(extra)
                }
            } else {
                for url in urls {
                    WindowRouter.shared.routeExternalURL(url)
                }
            }
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            guard let data = item as? Data,
                  let url = URL(dataRepresentation: data, relativeTo: nil),
                  url.pathExtension.lowercased() == "pdf" else { return }
            Task { @MainActor in
                state.openFile(url)
            }
        }
        return true
    }
}
