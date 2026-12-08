import AppKit
import SwiftUI
import UniformTypeIdentifiers

public struct ContentView: View {
    @ObservedObject public var workspace: WorkspaceController
    @State private var sidebarDragWidth: CGFloat?

    public init(workspace: WorkspaceController) {
        self.workspace = workspace
    }

    private var focusedState: ReaderState {
        workspace.focusedState
    }

    public var body: some View {
        GeometryReader { geometry in
            let readerMinimum: CGFloat = workspace.isSplitViewActive ? 560 : 480
            let availableWidth = geometry.size.width - readerMinimum - 5
            HStack(spacing: 0) {
                if workspace.showSidebar && !workspace.isPureFullScreen {
                    SidebarView(state: focusedState)
                        .id(focusedState.windowID)
                        .frame(width: ReaderSidebarMetrics.width(
                            for: sidebarDragWidth ?? workspace.sidebarWidth,
                            availableWidth: availableWidth
                        ))
                    SidebarResizeDivider { delta, ended in
                        let initialWidth = ReaderSidebarMetrics.width(
                            for: workspace.sidebarWidth,
                            availableWidth: availableWidth
                        )
                        let requestedWidth = initialWidth + delta
                        if ended {
                            sidebarDragWidth = nil
                            if requestedWidth <= ReaderSidebarMetrics.collapseWidth {
                                workspace.sidebarWidth = ReaderSidebarMetrics.minimumWidth
                                workspace.setSidebarMode(visible: false)
                            } else {
                                workspace.sidebarWidth = ReaderSidebarMetrics.width(
                                    for: requestedWidth,
                                    availableWidth: availableWidth
                                )
                            }
                        } else {
                            sidebarDragWidth = requestedWidth
                        }
                    }
                    .overlay { Divider().frame(width: 1).allowsHitTesting(false) }
                    .frame(width: 5)
                    .frame(maxHeight: .infinity)
                }

                readerBody
            }
        }
    }

    private var readerBody: some View {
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
                            },
                            onClosePane: { workspace.closePane(.left) }
                        )
                        .id(workspace.primaryState.windowID)
                        .frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity)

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
                            },
                            onClosePane: { workspace.closePane(.right) }
                        )
                        .id(rightState.windowID)
                        .frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity)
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
}

struct ReaderTopBar: View {
    @ObservedObject var tabs: ReaderWindowTabs
    @ObservedObject var workspace: WorkspaceController
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.colorScheme) private var colorScheme

    private var focusedState: ReaderState { workspace.focusedState }

    var body: some View {
        HStack(spacing: 5) {
            WindowDragHandle()
                .frame(width: 76)
            sidebarMenu
                .menuStyle(.borderlessButton)
                .fixedSize()
                .frame(height: 30)
                .padding(.horizontal, 4)
                .modifier(ReaderChromeSurface())

            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 5) {
                        ForEach(tabs.tabs, id: \.tabID) { tab in
                            ReaderTabButton(tab: tab, tabs: tabs)
                                .id(tab.tabID)
                        }
                    }
                    .padding(.vertical, 3)
                }
                .scrollIndicators(.hidden)
                .onChange(of: tabs.active.tabID) { _, id in
                    proxy.scrollTo(id, anchor: .trailing)
                }
                .layoutPriority(1)
            }

            WindowDragHandle()
                .frame(width: 18)
                .dropDestination(for: ReaderTabDrag.self) { items, _ in
                    guard let item = items.first else { return false }
                    return WindowRouter.shared.moveTab(id: item.id, to: tabs, before: nil)
                }
        }
        .frame(height: 38)
        .background {
            ZStack {
                Rectangle().fill(.bar)
                VellumPalette.sidebarBackground(colorScheme).opacity(0.55)
            }
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(VellumPalette.hairlineBorder(colorScheme)).frame(height: 0.5)
        }
    }

    private var sidebarMenu: some View {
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

        } label: {
            Image(systemName: "sidebar.leading")
        }
        .accessibilityLabel(settings.t("边栏与视图切换", "Sidebar & View Options"))
        .help(settings.t("边栏与视图切换", "Sidebar & View Options"))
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

private struct ReaderChromeSurface: ViewModifier {
    @ObservedObject private var settings = AppSettings.shared

    func body(content: Content) -> some View {
        if settings.enableLiquidGlass, #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: Capsule())
        } else if settings.enableLiquidGlass {
            content.background(.regularMaterial, in: Capsule())
        } else {
            content.background(Color.primary.opacity(0.06), in: Capsule())
        }
    }
}

private struct ReaderTabDrag: Codable, Transferable {
    let id: UUID

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: UTType(exportedAs: "local.vellum.reader-tab"))
    }
}

private struct ReaderTabButton: View {
    @ObservedObject var tab: WorkspaceController
    @ObservedObject var tabs: ReaderWindowTabs
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var dropTargeted = false
    @State private var hoveredPane: WorkspacePane?

    private var isActive: Bool { tabs.active === tab }
    private var hasPair: Bool { tab.hasDistinctComparison }

    var body: some View {
        HStack(spacing: 2) {
            tabSegment(.left, state: tab.primaryState)
            if hasPair, let right = tab.splitState {
                Image(systemName: "paperclip")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(VellumPalette.accentColor)
                    .rotationEffect(.degrees(-45))
                    .frame(width: 14, height: 14)
                    .padding(.horizontal, 2)
                    .accessibilityLabel(settings.t("已配对的分屏对比", "Linked comparison"))
                    .help(settings.t("拖动任一标签可一起移动", "Drag either tab to move the pair"))
                tabSegment(.right, state: right)
            }
        }
        .padding(2)
        .background(
            hasPair ? VellumPalette.selectionFill(colorScheme) : Color.clear,
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .overlay(alignment: .leading) {
            if dropTargeted { Capsule().fill(VellumPalette.accentColor).frame(width: 2) }
        }
        .dropDestination(for: ReaderTabDrag.self) { items, _ in
            guard let item = items.first else { return false }
            return WindowRouter.shared.moveTab(id: item.id, to: tabs, before: tab)
        } isTargeted: { dropTargeted = $0 }
    }

    private func tabSegment(_ pane: WorkspacePane, state: ReaderState) -> some View {
        let selected = isActive && (!hasPair || tab.activePane == pane)
        let title = tab.tabTitle(for: pane)
        return HStack(spacing: 0) {
            Button {
                tabs.select(tab)
                if hasPair { tab.activePane = pane }
            } label: {
                Text(title)
                    .font(.system(size: NSFont.systemFontSize(for: .regular), weight: selected ? .medium : .regular))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 9)
                    .frame(height: 25)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .help(state.fileURL?.path ?? title)
            .draggable(ReaderTabDrag(id: tab.tabID))

            Button {
                WindowRouter.shared.closeTab(tab, pane: hasPair ? pane : nil)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .frame(width: 23, height: 25)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .opacity(selected || hoveredPane == pane ? 1 : 0)
            .accessibilityLabel(settings.t("关闭标签页", "Close Tab"))
        }
        .foregroundStyle(selected ? Color.primary : Color.secondary)
        .frame(minWidth: 102, idealWidth: 200, maxWidth: 238)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(VellumPalette.floatingSurface(colorScheme).opacity(colorScheme == .dark ? 0.9 : 1))
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.28 : 0.08), radius: 1.5, y: 0.5)
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(VellumPalette.hairlineBorder(colorScheme), lineWidth: 0.5)
                    )
            } else if hoveredPane == pane {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(VellumPalette.selectionFill(colorScheme))
            }
        }
        .onHover { inside in
            if inside { hoveredPane = pane } else if hoveredPane == pane { hoveredPane = nil }
        }
        .contextMenu { tabMenu(pane, state: state) }
    }

    @ViewBuilder
    private func tabMenu(_ pane: WorkspacePane, state: ReaderState) -> some View {
        Button(settings.t("新建标签页", "New Tab")) {
            WindowRouter.shared.openNewTab(from: tab)
        }
        Button(settings.t("打开文件…", "Open File…")) {
            WindowRouter.shared.promptOpenFiles(from: tab)
        }
        Button(settings.t("在访达中显示", "Show File in Finder")) {
            tab.showFileInFinder(state.fileURL)
        }
        .disabled(state.fileURL == nil)
        Button(settings.t("导出…", "Export…")) {
            tabs.select(tab)
            if hasPair { tab.activePane = pane }
            state.exportDocument()
        }
        .disabled(state.document == nil)

        Divider()

        Button(settings.t("在右侧对比同一份 PDF", "Compare Same PDF in Split View")) {
            tabs.select(tab)
            tab.compareSamePDF()
        }
        .disabled(tab.primaryState.document == nil || (tab.isSplitViewActive && !hasPair))
        Button(settings.t("在右侧分屏打开其他文档…", "Open Another PDF in Split View…")) {
            tabs.select(tab)
            tab.promptOpenFileInSplitView()
        }
        if tab.isSplitViewActive {
            Button(settings.t("交换左右视图", "Swap Left & Right")) {
                tab.swapSplitPanes()
            }
            Button(settings.t("关闭分屏", "Close Split View")) {
                tab.closeSplitView()
            }
        }
        Button(settings.t("页面缩略图管理", "Page Thumbnails")) {
            tabs.select(tab)
            if hasPair { tab.activePane = pane }
            tab.toggleContactSheet()
        }
        .disabled(state.document == nil)

        Divider()
        if tabs.tabs.count > 1 {
            Button(settings.t("移到新窗口", "Move to New Window")) {
                WindowRouter.shared.detachTab(tab)
            }
        }
        Button(settings.t("关闭标签页", "Close Tab")) {
            WindowRouter.shared.closeTab(tab, pane: pane)
        }
    }
}

private struct SidebarResizeDivider: NSViewRepresentable {
    let onResize: (CGFloat, Bool) -> Void

    func makeNSView(context: Context) -> ResizeView { ResizeView() }
    func updateNSView(_ view: ResizeView, context: Context) { view.onResize = onResize }

    final class ResizeView: NSView {
        var onResize: ((CGFloat, Bool) -> Void)?
        private var dragStartX: CGFloat = 0

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .resizeLeftRight)
        }

        override func mouseDown(with event: NSEvent) {
            dragStartX = event.locationInWindow.x
        }

        override func mouseDragged(with event: NSEvent) {
            onResize?(event.locationInWindow.x - dragStartX, false)
        }

        override func mouseUp(with event: NSEvent) {
            onResize?(event.locationInWindow.x - dragStartX, true)
        }
    }
}

private struct WindowDragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}

    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}

// MARK: - Reusable Single Reader Pane

private struct ReaderPaneView: View {
    @ObservedObject var state: ReaderState
    let isPureFullScreen: Bool
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.openSettings) private var openSettings
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var searchFieldFocused: Bool

    let isFocusedPane: Bool
    let onActivatePane: () -> Void
    let onOpenFilePanel: () -> Void
    let onCloseContactSheet: () -> Void
    var onClosePane: (() -> Void)? = nil
    @State private var isHovering = false

    private var contactSheetSpring: Animation {
        .spring(response: 0.34, dampingFraction: 0.87)
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                if state.document != nil {
                    VellumPDFView(
                        state: state,
                        isPureFullScreen: isPureFullScreen,
                        onActivate: isFocusedPane ? nil : onActivatePane
                    )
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
                    .vellumGlassRounded(VellumPalette.Radius.medium, interactive: true)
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
                            Image(systemName: state.statusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                .foregroundStyle(state.statusIsError ? Color.orange : VellumPalette.accentColor)
                            Text(msg)
                                .font(.system(size: 12, weight: .medium))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .vellumGlassRounded(VellumPalette.Radius.medium)
                        .padding(.bottom, 18)
                    }
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                    .zIndex(20)
                }
            }
            .animation(contactSheetSpring, value: state.showPageThumbnails)
            .overlay(alignment: .topTrailing) {
                if let onClosePane, !isPureFullScreen {
                    Button(action: onClosePane) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .frame(width: 24, height: 24)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .vellumGlassCapsule(interactive: true)
                    .padding(.top, 10)
                    .padding(.trailing, 22)
                    .opacity(isHovering || isFocusedPane ? 1 : 0)
                    .help(settings.t("关闭此侧分屏", "Close This Side"))
                    .accessibilityLabel(settings.t("关闭此侧分屏", "Close This Side"))
                    .zIndex(40)
                }
            }
        }
        .onHover { isHovering = $0 }
        .simultaneousGesture(TapGesture().onEnded {
            if !isFocusedPane {
                onActivatePane()
            }
        })
        .onChange(of: state.showSearchBar) { _, shown in
            if shown { searchFieldFocused = true }
        }
        .onChange(of: state.searchFocusToken) { _, _ in
            searchFieldFocused = true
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
                .onSubmit { state.submitSearch() }
            if !state.searchHits.isEmpty {
                Text("\(state.activeSearchIndex + 1) / \(state.searchHits.count)")
                    .font(.system(size: 11.5))
                    .monospacedDigit()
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
        .vellumGlassRounded(VellumPalette.Radius.medium, interactive: true)
    }

    private var welcomeDropZone: some View {
        VStack(spacing: 18) {
            Image(systemName: "text.book.closed")
                .font(.system(size: 44, weight: .ultraLight))
                .foregroundStyle(VellumPalette.accentColor)
            Text("Vellum")
                .font(.system(size: 34, weight: .regular, design: .serif))
            Text(settings.t(
                "拖入任意文档，或按 ⌘O 打开\n划词即弹彩色标注 · 右键标签可左右分屏对比 · ⌃⌘F 纯净全屏",
                "Drop any PDF here or press ⌘O to open\nSelect text to annotate · Right-click a tab for Split View · ⌃⌘F Pure Full Screen"
            ))
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .lineSpacing(6)
            HStack(spacing: 12) {
                Button(settings.t("打开文件…", "Open File…")) {
                    onOpenFilePanel()
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.large)

                Button(settings.t("偏好设置", "Preferences")) {
                    openSettings()
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
            }
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
        .background(VellumPalette.canvasBackground(colorScheme))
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
            for extra in urls.dropFirst() {
                WindowRouter.shared.routeExternalURL(extra)
            }
        }
        return true
    }
}
