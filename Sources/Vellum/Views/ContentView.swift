import AppKit
import SwiftUI
import UniformTypeIdentifiers

public struct ContentView: View {
    @ObservedObject public var workspace: WorkspaceController
    @State private var sidebarDragWidth: CGFloat?
    @Environment(\.colorScheme) private var colorScheme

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
            // The tab bar floats above the sidebar and the reader, which each draw their own material.
            let chromeHeight = workspace.isPureFullScreen ? 0 : ReaderTopBar.height
            HStack(spacing: 0) {
                if workspace.showSidebar && !workspace.isPureFullScreen {
                    SidebarView(state: focusedState)
                        .id(focusedState.windowID)
                        // The sidebar material runs up to the top edge; only its content sits below the tab bar.
                        // The inset is flexible in width, so the fixed width has to wrap it, not the other way round.
                        .safeAreaInset(edge: .top, spacing: 0) {
                            Color.clear.frame(height: chromeHeight)
                        }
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
                    // No separator line: as in Preview, the sidebar material meets the canvas directly.
                    .frame(width: 5)
                    .frame(maxHeight: .infinity)
                    .background {
                        ZStack(alignment: .top) {
                            VellumPalette.canvasBackground(colorScheme)
                            if chromeHeight > 0 {
                                ReaderMaterialSurface(material: .titlebar)
                                    .frame(height: chromeHeight)
                            }
                        }
                    }
                }

                readerBody
                    .padding(.top, chromeHeight)
                    .background {
                        // Opaque reader surface with the translucent title strip on top,
                        // so nothing behind the window shows through except where Preview shows it too.
                        ZStack(alignment: .top) {
                            VellumPalette.canvasBackground(colorScheme)
                            if chromeHeight > 0 {
                                ReaderMaterialSurface(material: .titlebar)
                                    .frame(height: chromeHeight)
                                    .allowsHitTesting(false)
                            }
                        }
                    }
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
    /// Height of the tab strip; `ContentView` reserves the same room above the reader.
    static let height: CGFloat = 38

    @ObservedObject var tabs: ReaderWindowTabs
    @ObservedObject var workspace: WorkspaceController
    @ObservedObject private var settings = AppSettings.shared

    private var focusedState: ReaderState { workspace.focusedState }

    /// Chrome only: the sidebar and the reader column draw their own translucent material underneath,
    /// so the strip is transparent wherever Preview's title bar is.
    var body: some View {
        HStack(spacing: 5) {
            WindowDragHandle()
                .frame(width: 76)
            sidebarMenu
                .menuStyle(.borderlessButton)
                .fixedSize()
                .frame(height: 30)
                .padding(.horizontal, 4)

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

            // Empty strip after the last tab: dropping here moves the tab to the end.
            WindowDragHandle()
                .frame(width: 18)
                .onDrop(of: [ReaderTabDrag.contentType], isTargeted: nil) { providers in
                    guard let provider = providers.first else { return false }
                    let count = tabs.tabs.count
                    Task { @MainActor in
                        await ReaderTabDrag.move(provider, toSlot: count, in: tabs)
                    }
                    return true
                }
        }
        .frame(height: Self.height)
    }

    private var sidebarMenu: some View {
        Menu {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    workspace.setSidebarMode(visible: false)
                }
            } label: {
                Text(settings.t("隐藏边栏", "Hide Sidebar"))
            }

            Divider()

            // Preview's order, text only; the current mode carries the system checkmark.
            sidebarModeButton(.thumbnails)
            sidebarModeButton(.outline)
            sidebarModeButton(.annotations)
            sidebarModeButton(.bookmarks)
        } label: {
            Image(systemName: "sidebar.leading")
        }
        .accessibilityLabel(settings.t("边栏与视图切换", "Sidebar & View Options"))
        .help(settings.t("边栏与视图切换", "Sidebar & View Options"))
    }

    @ViewBuilder
    private func sidebarModeButton(_ tab: SidebarTab) -> some View {
        let selected = workspace.showSidebar && !focusedState.showPageThumbnails && focusedState.sidebarTab == tab
        Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                workspace.setSidebarMode(visible: true, tab: tab)
            }
        } label: {
            if selected {
                Label(tab.label(english: settings.isEnglish), systemImage: "checkmark")
            } else {
                Text(tab.label(english: settings.isEnglish))
            }
        }
    }
}

/// Tab-bar drag payload: the tab id under an app-private type, so it can only be dropped on Vellum's own tabs.
enum ReaderTabDrag {
    static let contentType = UTType(exportedAs: "local.vellum.reader-tab")

    /// Provider handed to the drag session when the drag starts.
    static func provider(for id: UUID) -> NSItemProvider {
        let provider = NSItemProvider()
        let data = Data(id.uuidString.utf8)
        provider.registerDataRepresentation(forTypeIdentifier: contentType.identifier, visibility: .all) { completion in
            completion(data, nil)
            return nil
        }
        return provider
    }

    @MainActor
    static func id(from provider: NSItemProvider) async -> UUID? {
        let data: Data? = await withCheckedContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: contentType.identifier) { data, _ in
                continuation.resume(returning: data)
            }
        }
        guard let data else { return nil }
        return UUID(uuidString: String(decoding: data, as: UTF8.self))
    }

    /// Moves the dragged tab into insertion slot `slot` (`0...count`) of `tabs` once its id has loaded.
    @MainActor
    static func move(_ provider: NSItemProvider, toSlot slot: Int, in tabs: ReaderWindowTabs) async {
        guard let id = await id(from: provider) else { return }
        WindowRouter.shared.moveTab(id: id, to: tabs, slot: slot)
        WindowRouter.shared.draggingTabID = nil
    }
}

private struct ReaderTabButton: View {
    @ObservedObject var tab: WorkspaceController
    @ObservedObject var tabs: ReaderWindowTabs
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var dropSide: DropInsertSide?
    @State private var hoveredPane: WorkspacePane?
    @State private var width: CGFloat = 0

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
        // Insertion marker in the gap before / after this tab.
        .overlay(alignment: .leading) {
            if dropSide == .before {
                ReaderTabDropIndicator().offset(x: -4)
            }
        }
        .overlay(alignment: .trailing) {
            if dropSide == .after {
                ReaderTabDropIndicator().offset(x: 4)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onDrop(of: [ReaderTabDrag.contentType], delegate: ReaderTabDropDelegate(
            tabs: tabs,
            target: tab,
            width: width,
            indicatorSide: $dropSide
        ))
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
            .onDrag {
                // Recorded when the drag starts so every drop target can skip no-op slots.
                WindowRouter.shared.draggingTabID = tab.tabID
                return ReaderTabDrag.provider(for: tab.tabID)
            }

            Button {
                WindowRouter.shared.closeTab(tab, pane: hasPair ? pane : nil)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .frame(width: 23, height: 25)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(selected ? VellumPalette.onAccentColor : Color.secondary)
            .opacity(selected || hoveredPane == pane ? 1 : 0)
            .accessibilityLabel(settings.t("关闭标签页", "Close Tab"))
        }
        .foregroundStyle(selected ? VellumPalette.onAccentColor : Color.primary)
        .frame(minWidth: 102, idealWidth: 200, maxWidth: 238)
        .background {
            if selected {
                // The system accent, as for a selected control: no border, no shadow.
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(VellumPalette.accentColor)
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

    /// The tab menu: Preview's Finder / export / split-view / contact-sheet / close items in that fixed order.
    /// No separators, so the list reads as one; the split-view extras only appear while they apply.
    @ViewBuilder
    private func tabMenu(_ pane: WorkspacePane, state: ReaderState) -> some View {
        Button(settings.t("在访达中显示", "Show File in Finder")) {
            tab.showFileInFinder(state.fileURL)
        }
        .disabled(state.fileURL == nil)
        Button(settings.t("打开文件…", "Open File…")) {
            WindowRouter.shared.promptOpenFiles(from: tab)
        }
        Button(settings.t("导出…", "Export…")) {
            tabs.select(tab)
            if hasPair { tab.activePane = pane }
            state.exportDocument()
        }
        .disabled(state.document == nil)
        Button(settings.t("在分屏视图中对比 PDF", "Compare PDF in Split View")) {
            tabs.select(tab)
            tab.compareSamePDF()
        }
        .disabled(tab.primaryState.document == nil || (tab.isSplitViewActive && !hasPair))
        Button(settings.t("在分屏视图中打开 PDF…", "Open PDF in Split View…")) {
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
        if tabs.tabs.count > 1 {
            Button(settings.t("移到新窗口", "Move to New Window")) {
                WindowRouter.shared.detachTab(tab)
            }
        }
        Button(settings.t("缩图清单", "Contact Sheet")) {
            tabs.select(tab)
            if hasPair { tab.activePane = pane }
            tab.toggleContactSheet()
        }
        .disabled(state.document == nil)
        Button(settings.t("关闭标签页", "Close Tab")) {
            WindowRouter.shared.closeTab(tab, pane: pane)
        }
    }
}

/// Accent insertion marker drawn in the gap between two tabs.
private struct ReaderTabDropIndicator: View {
    var body: some View {
        Capsule()
            .fill(VellumPalette.accentColor)
            .frame(width: 3, height: 18)
    }
}

/// Side-aware tab drop target: the left half of a tab drops before it, the right half after it,
/// so two neighbouring tabs can be swapped. A drop that would not change the order shows no marker.
@MainActor
private struct ReaderTabDropDelegate: DropDelegate {
    let tabs: ReaderWindowTabs
    let target: WorkspaceController
    let width: CGFloat
    @Binding var indicatorSide: DropInsertSide?

    private func side(atX x: CGFloat) -> DropInsertSide {
        x < max(1, width) / 2 ? .before : .after
    }

    private func slot(at location: CGPoint) -> Int {
        tabs.dropSlot(relativeTo: target, side: side(atX: location.x))
    }

    private func showMarker(at location: CGPoint) {
        let side = side(atX: location.x)
        indicatorSide = WindowRouter.shared.dropChangesOrder(in: tabs, slot: slot(at: location)) ? side : nil
    }

    func dropEntered(info: DropInfo) {
        rememberDraggedTab(info)
        showMarker(at: info.location)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        rememberDraggedTab(info)
        showMarker(at: info.location)
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        indicatorSide = nil
    }

    func performDrop(info: DropInfo) -> Bool {
        let slot = slot(at: info.location)
        indicatorSide = nil
        guard let provider = info.itemProviders(for: [ReaderTabDrag.contentType]).first else { return false }
        let tabs = self.tabs
        Task { @MainActor in
            await ReaderTabDrag.move(provider, toSlot: slot, in: tabs)
        }
        return true
    }

    /// The drag source normally records the id when the drag starts; load it if that has not happened yet.
    private func rememberDraggedTab(_ info: DropInfo) {
        guard WindowRouter.shared.draggingTabID == nil,
              let provider = info.itemProviders(for: [ReaderTabDrag.contentType]).first else { return }
        Task { @MainActor in
            if let id = await ReaderTabDrag.id(from: provider) {
                WindowRouter.shared.draggingTabID = id
            }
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
