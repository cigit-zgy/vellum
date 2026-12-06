import AppKit
import SwiftUI
import UniformTypeIdentifiers

public struct ContentView: View {
    @ObservedObject public var workspace: WorkspaceController
    private let windowRequestID: UUID?
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.openSettings) private var openSettings

    public init(workspace: WorkspaceController, windowRequestID: UUID? = nil) {
        self.workspace = workspace
        self.windowRequestID = windowRequestID
    }

    private var focusedState: ReaderState {
        workspace.focusedState
    }

    public var body: some View {
        HSplitView {
            if workspace.showSidebar && !workspace.isPureFullScreen {
                SidebarView(state: focusedState)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }

            ZStack(alignment: .top) {
                VStack(spacing: 0) {
                    if let rightState = workspace.splitState {
                        HSplitView {
                            ReaderPaneView(
                                state: workspace.primaryState,
                                isPureFullScreen: workspace.isPureFullScreen,
                                isFocusedPane: workspace.activePane == .left,
                                onActivatePane: { workspace.activePane = .left },
                                onOpenFilePanel: { WindowRouter.shared.promptOpenFiles() },
                                onCloseContactSheet: {
                                    withAnimation(.spring(response: 0.34, dampingFraction: 0.87)) {
                                        workspace.setContactSheetVisible(false, for: workspace.primaryState)
                                    }
                                }
                            )
                            .id(workspace.primaryState.windowID)
                            .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)

                            VStack(spacing: 0) {
                                if !workspace.isPureFullScreen {
                                    SplitPaneHeaderBar(
                                        workspace: workspace,
                                        rightState: rightState,
                                        isFocused: workspace.activePane == .right
                                    )
                                    Divider()
                                }
                                ReaderPaneView(
                                    state: rightState,
                                    isPureFullScreen: workspace.isPureFullScreen,
                                    isFocusedPane: workspace.activePane == .right,
                                    onActivatePane: { workspace.activePane = .right },
                                    onOpenFilePanel: { workspace.promptOpenFileInSplitView() },
                                    onCloseContactSheet: {
                                        withAnimation(.spring(response: 0.34, dampingFraction: 0.87)) {
                                            workspace.setContactSheetVisible(false, for: rightState)
                                        }
                                    }
                                )
                                .id(rightState.windowID)
                            }
                            .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
                        }
                    } else {
                        ReaderPaneView(
                            state: workspace.primaryState,
                            isPureFullScreen: workspace.isPureFullScreen,
                            isFocusedPane: true,
                            onActivatePane: { workspace.activePane = .left },
                            onOpenFilePanel: { WindowRouter.shared.promptOpenFiles() },
                            onCloseContactSheet: {
                                withAnimation(.spring(response: 0.34, dampingFraction: 0.87)) {
                                    workspace.setContactSheetVisible(false, for: workspace.primaryState)
                                }
                            }
                        )
                        .id(workspace.primaryState.windowID)
                    }
                }

                // Window-level Pure Full Screen hover-reveal bar (works cleanly in single & Split View)
                if workspace.isPureFullScreen && workspace.showFullScreenHoverBar && focusedState.document != nil {
                    PureFullScreenTopBar(
                        state: focusedState,
                        onExitFullScreen: { workspace.togglePureFullScreen() }
                    )
                    .padding(.top, 14)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(50)
                }
            }
            .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(PureFullScreenBridge(workspace: workspace, windowRequestID: windowRequestID))
        .toolbar(workspace.isPureFullScreen ? .hidden : .visible, for: .windowToolbar)
        .navigationTitle(workspace.windowTitle)
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                // 1:1 Apple Preview View / Hide Sidebar dropdown menu (⌥⌘1 / ⌥⌘2 / ⌥⌘3 / ⌥⌘4 / ⌥⌘6)
                Menu {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            workspace.setSidebarMode(visible: false)
                        }
                    } label: {
                        previewMenuItem(
                            title: settings.t("隐藏边栏", "Hide Sidebar"),
                            icon: "sidebar.leading",
                            selected: !workspace.showSidebar && !focusedState.showPageThumbnails
                        )
                    }

                    Divider()

                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            workspace.setSidebarMode(visible: true, tab: .thumbnails)
                        }
                    } label: {
                        previewMenuItem(
                            title: settings.t("缩略图", "Thumbnails"),
                            icon: "rectangle.grid.1x2",
                            selected: workspace.showSidebar && !focusedState.showPageThumbnails && focusedState.sidebarTab == .thumbnails
                        )
                    }

                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            workspace.setSidebarMode(visible: true, tab: .outline)
                        }
                    } label: {
                        previewMenuItem(
                            title: settings.t("目录", "Table of Contents"),
                            icon: "list.bullet.indent",
                            selected: workspace.showSidebar && !focusedState.showPageThumbnails && focusedState.sidebarTab == .outline
                        )
                    }

                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            workspace.setSidebarMode(visible: true, tab: .annotations)
                        }
                    } label: {
                        previewMenuItem(
                            title: settings.t("高亮与笔记", "Highlights and Notes"),
                            icon: "highlighter",
                            selected: workspace.showSidebar && !focusedState.showPageThumbnails && focusedState.sidebarTab == .annotations
                        )
                    }

                    Divider()

                    Button {
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.87)) {
                            workspace.setContactSheetVisible(true)
                        }
                    } label: {
                        previewMenuItem(
                            title: settings.t("缩略图网格", "Contact Sheet"),
                            icon: "square.grid.2x2",
                            selected: focusedState.showPageThumbnails
                        )
                    }
                    .disabled(focusedState.document == nil)
                } label: {
                    Image(systemName: "sidebar.leading")
                }
                .accessibilityLabel(settings.t("边栏与视图切换", "Sidebar & View Options"))
                .help(settings.t("边栏与视图切换", "Sidebar & View Options"))

                // Preserved 6 core actions menu
                Menu {
                    Button {
                        WindowRouter.shared.promptOpenFiles()
                    } label: {
                        Label(settings.t("打开文件…", "Open File…"), systemImage: "folder")
                    }

                    Button {
                        workspace.showFileInFinder(focusedState.fileURL)
                    } label: {
                        Label(settings.t("在访达中显示", "Show File in Finder"), systemImage: "magnifyingglass.circle")
                    }
                    .disabled(focusedState.fileURL == nil)

                    Button {
                        WindowRouter.shared.closeWindow(for: workspace)
                    } label: {
                        Label(settings.t("关闭标签页", "Close Tab"), systemImage: "xmark.square")
                    }

                    Divider()

                    Button {
                        workspace.toggleSplitView()
                    } label: {
                        Label(
                            workspace.isSplitViewActive
                                ? settings.t("关闭左右分屏对比", "Close Split View")
                                : settings.t("左右分屏对比当前文档", "Split View (Compare Same PDF)"),
                            systemImage: "rectangle.split.2x1"
                        )
                    }
                    .disabled(workspace.primaryState.document == nil && !workspace.isSplitViewActive)

                    Button {
                        workspace.promptOpenFileInSplitView()
                    } label: {
                        Label(settings.t("在右侧分屏打开其他文档…", "Open Another PDF in Split View…"), systemImage: "doc.badge.plus")
                    }

                    Divider()

                    Button {
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.87)) {
                            workspace.toggleContactSheet()
                        }
                    } label: {
                        Label(settings.t("页面缩略图管理", "Page Thumbnails"), systemImage: "square.grid.2x2")
                    }
                    .disabled(focusedState.document == nil)
                } label: {
                    Image(systemName: "folder")
                }
                .menuIndicator(.hidden)
                .accessibilityLabel(settings.t("文件与分屏菜单", "File & Split View Menu"))
                .help(settings.t("文件与分屏菜单", "File & Split View Menu"))
            }
        }
        .frame(minWidth: 780, minHeight: 540)
    }

    @ViewBuilder
    private func previewMenuItem(title: String, icon: String, selected: Bool) -> some View {
        if selected {
            Label(title, systemImage: "checkmark")
        } else {
            Label(title, systemImage: icon)
        }
    }
}

// MARK: - Split View Right Pane Header

private struct SplitPaneHeaderBar: View {
    @ObservedObject var workspace: WorkspaceController
    @ObservedObject var rightState: ReaderState
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.colorScheme) private var colorScheme
    let isFocused: Bool

    var body: some View {
        HStack(spacing: 10) {
            Text(rightState.fileURL?.lastPathComponent ?? settings.t("右侧对比视图", "Comparison Pane"))
                .font(.system(size: 12.5, weight: isFocused ? .semibold : .regular))
                .foregroundStyle(isFocused ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer()

            Button {
                withAnimation(.spring(response: 0.34, dampingFraction: 0.87)) {
                    workspace.toggleContactSheet(for: rightState)
                }
            } label: {
                Image(systemName: rightState.showPageThumbnails ? "square.grid.2x2.fill" : "square.grid.2x2")
                    .font(.system(size: 11.5))
                    .foregroundStyle(rightState.showPageThumbnails ? VellumPalette.accent(colorScheme) : .secondary)
            }
            .buttonStyle(.plain)
            .help(settings.t("右侧页面缩略图", "Right Pane Page Thumbnails"))

            Button {
                workspace.promptOpenFileInSplitView()
            } label: {
                Image(systemName: "folder")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help(settings.t("在右侧打开其他文档对比", "Open another PDF in split pane"))

            Button {
                workspace.closeSplitView()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help(settings.t("关闭左右分屏对比", "Close Split View"))
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(VellumPalette.canvasBackground(colorScheme))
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
                Label(settings.t("打开其他文档对比…", "Open Another PDF…"), systemImage: "doc.badge.plus")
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
                Label(settings.t("关闭左右分屏对比", "Close Split View"), systemImage: "xmark.square")
            }
        }
    }
}

// MARK: - Reusable Single Reader Pane

private struct ReaderPaneView: View {
    @ObservedObject var state: ReaderState
    let isPureFullScreen: Bool
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.openSettings) private var openSettings
    @FocusState private var searchFieldFocused: Bool

    let isFocusedPane: Bool
    let onActivatePane: () -> Void
    let onOpenFilePanel: () -> Void
    let onCloseContactSheet: () -> Void

    private var contactSheetSpring: Animation {
        .spring(response: 0.34, dampingFraction: 0.87)
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                if state.document != nil {
                    VellumPDFView(state: state, isPureFullScreen: isPureFullScreen)
                        .ignoresSafeArea(isPureFullScreen ? .all : .container, edges: isPureFullScreen ? .all : .bottom)
                        .scaleEffect(state.showPageThumbnails ? 1.045 : 1.0)
                        .opacity(state.showPageThumbnails ? 0 : 1)
                        .allowsHitTesting(!state.showPageThumbnails)
                        .animation(contactSheetSpring, value: state.showPageThumbnails)

                    if state.showPageThumbnails {
                        PageThumbnailsView(state: state, onCloseContactSheet: onCloseContactSheet)
                            .transition(.scale(scale: 0.93).combined(with: .opacity))
                            .zIndex(18)
                    }
                } else {
                    welcomeDropZone
                }

                if let selCtx = state.selectionPopover, state.document != nil, !state.showPageThumbnails {
                    SelectionAnnotationBubble(
                        state: state,
                        context: selCtx,
                        containerSize: geo.size
                    )
                    .transition(.scale(scale: 0.94).combined(with: .opacity))
                    .zIndex(30)
                }

                if let editCtx = state.editingAnnotation, state.document != nil, !state.showPageThumbnails {
                    EditAnnotationBubble(
                        state: state,
                        context: editCtx,
                        containerSize: geo.size
                    )
                    .transition(.scale(scale: 0.94).combined(with: .opacity))
                    .zIndex(31)
                }

                if state.isAreaSelectionMode && !state.showSearchBar && !isPureFullScreen {
                    HStack(spacing: 8) {
                        Image(systemName: "rectangle.dashed")
                            .foregroundStyle(settings.defaultAnnotationColor.swiftUIColor)
                        Text(settings.t("拖动框选公式或图表区域 · 按 Esc 退出", "Drag to box an equation or figure · Press Esc to exit"))
                            .font(.system(size: 12, weight: .medium))
                        Button {
                            state.isAreaSelectionMode = false
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .vellumGlassRounded(5, interactive: true)
                    .padding(.top, 12)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(25)
                }

                if state.showSearchBar && state.document != nil {
                    findBar
                        .padding(.top, 12)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .zIndex(35)
                }

                if let msg = state.statusMessage {
                    VStack {
                        Spacer()
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                            Text(msg)
                                .font(.system(size: 12, weight: .medium))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .vellumGlassRounded(5)
                        .padding(.bottom, 18)
                    }
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                    .zIndex(20)
                }
            }
            .animation(contactSheetSpring, value: state.showPageThumbnails)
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
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .vellumGlassRounded(5, interactive: true)
    }

    private var welcomeDropZone: some View {
        VStack(spacing: 16) {
            Image(systemName: "doc.text.magnifyingglass")
                .font(.system(size: 48, weight: .light))
                .foregroundStyle(.secondary)
            Text("Vellum")
                .font(.system(size: 26, weight: .semibold))
            Text(settings.t(
                "拖入任意文档，或按 ⌘O 打开\n划词即弹彩色标注 · 顶部菜单支持左右分屏对比 · ⌃⌘F 纯净全屏",
                "Drop any PDF here or press ⌘O to open\nSelect text to annotate · Split View in top menu · ⌃⌘F Pure Full Screen"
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
        guard providers.contains(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        Task { @MainActor in
            let urls = await loadOrderedPDFURLs(from: providers)
            if let first = urls.first {
                onActivatePane()
                state.openFile(first)
            }
        }
        return true
    }
}
