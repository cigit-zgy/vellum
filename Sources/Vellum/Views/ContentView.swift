import AppKit
import SwiftUI
import UniformTypeIdentifiers

public struct ContentView: View {
    @ObservedObject public var workspace: WorkspaceController
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.openSettings) private var openSettings
    @State private var pageInput: String = "1"

    public init(workspace: WorkspaceController) {
        self.workspace = workspace
    }

    private var focusedState: ReaderState {
        workspace.focusedState
    }

    private var isPureFullScreen: Bool {
        workspace.activeLeftTab.isPureFullScreen
    }

    public var body: some View {
        NavigationSplitView(columnVisibility: Binding(
            get: { (workspace.activeLeftTab.showSidebar && !isPureFullScreen) ? .all : .detailOnly },
            set: { if !isPureFullScreen { workspace.activeLeftTab.showSidebar = ($0 != .detailOnly) } }
        )) {
            SidebarView(state: focusedState)
        } detail: {
            VStack(spacing: 0) {
                // PDF Expert-style document tab strip (right-click filename for Show in Finder / Close Tab / Split View)
                if !isPureFullScreen && (workspace.tabs.count > 1 || workspace.activeLeftTab.document != nil || workspace.isSplitViewActive) {
                    DocumentTabStrip(workspace: workspace)
                    Divider()
                }

                // Single pane OR Left + Right side-by-side Split View comparison
                if let rightState = workspace.splitState {
                    HSplitView {
                        ReaderPaneView(
                            state: workspace.activeLeftTab,
                            isFocusedPane: workspace.activePane == .left,
                            onActivatePane: { workspace.activePane = .left },
                            onOpenFilePanel: { openFilePanel(forSplit: false) }
                        )
                        .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)

                        VStack(spacing: 0) {
                            if !isPureFullScreen {
                                SplitPaneHeaderBar(
                                    workspace: workspace,
                                    rightState: rightState,
                                    isFocused: workspace.activePane == .right
                                )
                                Divider()
                            }
                            ReaderPaneView(
                                state: rightState,
                                isFocusedPane: workspace.activePane == .right,
                                onActivatePane: { workspace.activePane = .right },
                                onOpenFilePanel: { workspace.promptOpenFileInSplitView() }
                            )
                        }
                        .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    ReaderPaneView(
                        state: workspace.activeLeftTab,
                        isFocusedPane: true,
                        onActivatePane: { workspace.activePane = .left },
                        onOpenFilePanel: { openFilePanel(forSplit: false) }
                    )
                }
            }
        }
        .background(PureFullScreenBridge(workspace: workspace))
        .toolbar(isPureFullScreen ? .hidden : .visible, for: .windowToolbar)
        .navigationTitle(windowTitle)
        .navigationSubtitle(windowSubtitle)
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button {
                    openFilePanel(forSplit: false)
                } label: {
                    Label(settings.t("打开", "Open"), systemImage: "folder")
                }
                .help(settings.t("打开文档 (⌘O)", "Open PDF (⌘O)"))

                if focusedState.document != nil {
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            focusedState.togglePageThumbnails()
                        }
                    } label: {
                        Label(
                            settings.t("页面缩略图", "Page Thumbnails"),
                            systemImage: focusedState.showPageThumbnails ? "square.grid.2x2.fill" : "square.grid.2x2"
                        )
                        .foregroundStyle(focusedState.showPageThumbnails ? Color.accentColor : .primary)
                    }
                    .help(settings.t("页面缩略图管理 (⇧⌘T)", "Page Thumbnails Manager (⇧⌘T)"))
                }
            }

            ToolbarItemGroup(placement: .principal) {
                if focusedState.document != nil {
                    HStack(spacing: 4) {
                        Button { focusedState.goToPreviousPage() } label: {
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
                                    focusedState.jumpToPage(num)
                                }
                            }

                        Text("/ \(focusedState.pageCount)")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.secondary)

                        Button { focusedState.goToNextPage() } label: {
                            Image(systemName: "chevron.right")
                        }
                        .help(settings.t("下一页", "Next Page"))
                    }
                }
            }
            // Top-right toolbar group intentionally kept completely empty for a clean minimalist interface.
        }
        .onChange(of: focusedState.currentPageIndex) { _, newIdx in
            pageInput = "\(newIdx + 1)"
        }
        .onChange(of: workspace.activeTabID) { _, _ in
            pageInput = "\(focusedState.currentPageIndex + 1)"
        }
        .onChange(of: workspace.activePane) { _, _ in
            pageInput = "\(focusedState.currentPageIndex + 1)"
        }
        .frame(minWidth: 780, minHeight: 540)
    }

    private var windowTitle: String {
        let base = focusedState.fileURL?.lastPathComponent ?? "Vellum"
        return focusedState.hasUnsavedAnnotations ? "\(base) •" : base
    }

    private var windowSubtitle: String {
        if focusedState.pageCount > 0 {
            return settings.t(
                "第 \(focusedState.currentPageIndex + 1) / \(focusedState.pageCount) 页",
                "Page \(focusedState.currentPageIndex + 1) of \(focusedState.pageCount)"
            )
        }
        return settings.t("原生文档阅读器", "Native PDF Reader")
    }

    private func openFilePanel(forSplit: Bool) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = !forSplit
        panel.canChooseDirectories = false
        if panel.runModal() == .OK {
            let urls = panel.urls.filter { $0.pathExtension.lowercased() == "pdf" }
            if forSplit, let first = urls.first {
                workspace.openURLInSplitPane(first)
            } else {
                for url in urls {
                    workspace.openURL(url)
                }
            }
        }
    }
}

// MARK: - PDF Expert Document Tab Strip (Right-Click: Show File in Finder / Close Tab / Split View)

private struct DocumentTabStrip: View {
    @ObservedObject var workspace: WorkspaceController
    @ObservedObject private var settings = AppSettings.shared
    @State private var hoveredTabID: UUID? = nil

    var body: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(workspace.tabs, id: \.windowID) { tab in
                        tabChip(tab)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
            }

            Divider().frame(height: 16)

            Button {
                workspace.openNewEmptyTab()
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 11.5, weight: .medium))
                    .frame(width: 28, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(settings.t("新建标签页 (⌘T)", "New Tab (⌘T)"))
            .padding(.trailing, 4)
        }
        .frame(height: 34)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.65))
    }

    private func tabChip(_ tab: ReaderState) -> some View {
        let isActive = tab.windowID == workspace.activeTabID
        let isHovered = hoveredTabID == tab.windowID
        let title = tab.fileURL?.lastPathComponent ?? settings.t("未命名标签页", "Untitled Tab")

        return HStack(spacing: 6) {
            Image(systemName: "doc.text")
                .font(.system(size: 11))
                .foregroundStyle(isActive ? Color.accentColor : .secondary)

            Text(tab.hasUnsavedAnnotations ? "\(title) •" : title)
                .font(.system(size: 12, weight: isActive ? .semibold : .regular))
                .lineLimit(1)
                .frame(maxWidth: 220, alignment: .leading)

            Button {
                workspace.closeTab(tab.windowID)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 16)
                    .background(isHovered ? Color.primary.opacity(0.10) : Color.clear, in: Circle())
            }
            .buttonStyle(.plain)
            .opacity(isHovered || isActive ? 1.0 : 0.0)
            .help(settings.t("关闭标签页", "Close Tab"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(
            isActive ? Color(nsColor: .windowBackgroundColor) : (isHovered ? Color.primary.opacity(0.05) : Color.clear),
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(
                    isActive && workspace.activePane == .left ? Color.accentColor.opacity(0.45) : Color.primary.opacity(isActive ? 0.12 : 0),
                    lineWidth: 0.9
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .onHover { inside in
            hoveredTabID = inside ? tab.windowID : (hoveredTabID == tab.windowID ? nil : hoveredTabID)
        }
        .onTapGesture {
            workspace.activeTabID = tab.windowID
            workspace.activePane = .left
        }
        .contextMenu {
            Button {
                workspace.showFileInFinder(tab.fileURL)
            } label: {
                Label(settings.t("在访达中显示", "Show File in Finder"), systemImage: "folder")
            }
            .disabled(tab.fileURL == nil)

            Button {
                workspace.closeTab(tab.windowID)
            } label: {
                Label(settings.t("关闭标签页", "Close Tab"), systemImage: "xmark.square")
            }

            Divider()

            Button {
                workspace.toggleSplitView(referenceTab: tab)
            } label: {
                Label(
                    workspace.isSplitViewActive
                        ? settings.t("关闭分屏对比", "Close Split View")
                        : settings.t("分屏对比", "Split View"),
                    systemImage: "rectangle.split.2x1"
                )
            }

            Button {
                workspace.promptOpenFileInSplitView()
            } label: {
                Label(settings.t("在右侧分屏打开其他文件…", "Open File in Split View…"), systemImage: "doc.badge.plus")
            }
        }
    }
}

// MARK: - Split View Right Pane Header

private struct SplitPaneHeaderBar: View {
    @ObservedObject var workspace: WorkspaceController
    @ObservedObject var rightState: ReaderState
    @ObservedObject private var settings = AppSettings.shared
    let isFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "rectangle.split.2x1")
                .font(.system(size: 11))
                .foregroundStyle(isFocused ? Color.accentColor : .secondary)

            Text(rightState.fileURL?.lastPathComponent ?? settings.t("右侧对比视图", "Comparison Pane"))
                .font(.system(size: 12, weight: isFocused ? .semibold : .regular))
                .lineLimit(1)

            if rightState.pageCount > 0 {
                Text("\(rightState.currentPageIndex + 1) / \(rightState.pageCount)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                workspace.promptOpenFileInSplitView()
            } label: {
                Image(systemName: "folder")
                    .font(.system(size: 11.5))
            }
            .buttonStyle(.plain)
            .help(settings.t("在右侧打开其他文件对比", "Open another file in split pane"))

            Button {
                workspace.swapSplitPanes()
            } label: {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 11))
            }
            .buttonStyle(.plain)
            .help(settings.t("交换左右文件", "Swap left & right panes"))

            Button {
                workspace.closeSplitView()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .semibold))
            }
            .buttonStyle(.plain)
            .help(settings.t("关闭分屏对比", "Close Split View"))
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(
            isFocused ? Color.accentColor.opacity(0.08) : Color(nsColor: .controlBackgroundColor).opacity(0.55)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            workspace.activePane = .right
        }
        .contextMenu {
            Button {
                workspace.showFileInFinder(rightState.fileURL)
            } label: {
                Label(settings.t("在访达中显示", "Show File in Finder"), systemImage: "folder")
            }
            .disabled(rightState.fileURL == nil)

            Button {
                workspace.promptOpenFileInSplitView()
            } label: {
                Label(settings.t("打开其他文件对比…", "Open Another File…"), systemImage: "doc.badge.plus")
            }

            Button {
                workspace.swapSplitPanes()
            } label: {
                Label(settings.t("交换左右视图", "Swap Left & Right"), systemImage: "arrow.left.arrow.right")
            }

            Divider()

            Button {
                workspace.closeSplitView()
            } label: {
                Label(settings.t("关闭分屏对比", "Close Split View"), systemImage: "xmark.square")
            }
        }
    }
}

// MARK: - Reusable Single Reader Pane (Used for Both Left Main Pane & Right Split Pane)

private struct ReaderPaneView: View {
    @ObservedObject var state: ReaderState
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.openSettings) private var openSettings
    @FocusState private var searchFieldFocused: Bool

    let isFocusedPane: Bool
    let onActivatePane: () -> Void
    let onOpenFilePanel: () -> Void

    var body: some View {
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

                // Pure Full Screen hover-reveal top bar
                if state.isPureFullScreen && state.showFullScreenHoverBar && state.document != nil {
                    PureFullScreenTopBar(state: state)
                        .padding(.top, 14)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .zIndex(40)
                }

                // Area-box mode hint pill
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

                // Inline Find bar (Cmd+F)
                if state.showSearchBar && state.document != nil {
                    findBar
                        .padding(.top, 12)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .zIndex(35)
                }

                // Bottom status feedback pill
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
        .simultaneousGesture(TapGesture().onEnded {
            if !isFocusedPane {
                onActivatePane()
            }
        })
        .onChange(of: state.showSearchBar) { _, shown in
            if shown { searchFieldFocused = true }
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleDrop(providers)
        }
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
                .font(.system(size: 48, weight: .light))
                .foregroundStyle(.secondary)
            Text("Vellum")
                .font(.system(size: 26, weight: .semibold))
            Text(settings.t(
                "拖入任意文档，或按 ⌘O 打开\n划词即弹彩色荧光标注 · 右键顶部文件名可分屏对比 · ⇧⌘F 纯净全屏",
                "Drop any PDF here or press ⌘O to open\nSelect text to highlight · Right-click filename tab for Split View · ⇧⌘F Pure Full Screen"
            ))
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .lineSpacing(5)
            HStack(spacing: 12) {
                Button(settings.t("打开文件…", "Open File…")) {
                    onOpenFilePanel()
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

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            guard let data = item as? Data,
                  let url = URL(dataRepresentation: data, relativeTo: nil),
                  url.pathExtension.lowercased() == "pdf" else { return }
            Task { @MainActor in
                onActivatePane()
                state.openFile(url)
            }
        }
        return true
    }
}
