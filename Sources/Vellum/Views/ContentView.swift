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
            // Both sidebar and reader stay full-height (zero NSView relayout jitter when the top bar
            // glides away on downward scroll); their scroll views reserve `chromeHeight` at the top so
            // page 1 & thumbnail 1 start cleanly beneath the unified Liquid Glass top bar.
            let chromeHeight = workspace.isPureFullScreen ? 0 : ReaderTopBar.height
            HStack(spacing: 0) {
                if workspace.showSidebar && !workspace.isPureFullScreen {
                    SidebarView(state: focusedState, topContentInset: chromeHeight)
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
                    // No separator line: as in Preview, the sidebar material meets the canvas directly.
                    .frame(width: 5)
                    .frame(maxHeight: .infinity)
                    .background(VellumPalette.canvasBackground(colorScheme))
                }

                readerBody(chromeHeight: chromeHeight)
                    .background(VellumPalette.canvasBackground(colorScheme))
            }
        }
    }

    static let previewContactSheetCurve = Animation.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.34)
    static let topChromeSlideCurve = Animation.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.28)

    private func readerBody(chromeHeight: CGFloat) -> some View {
        let chromeVisible = !workspace.isPureFullScreen && !workspace.isTopChromeHidden
        return ZStack(alignment: .top) {
            VStack(spacing: 0) {
                if let rightState = workspace.splitState {
                    HSplitView {
                        ReaderPaneView(
                            state: workspace.primaryState,
                            isPureFullScreen: workspace.isPureFullScreen,
                            topChromeHeight: chromeHeight,
                            isTopChromeVisible: chromeVisible,
                            isFocusedPane: workspace.activePane == .left,
                            onActivatePane: { workspace.activePane = .left },
                            onOpenFilePanel: { WindowRouter.shared.promptOpenFiles() },
                            onCloseContactSheet: {
                                workspace.setContactSheetVisible(false, for: workspace.primaryState)
                            },
                            onClosePane: { workspace.closePane(.left) },
                            onScrollChromeHiddenChanged: { hidden in
                                workspace.setTopChromeHidden(hidden)
                            }
                        )
                        .id(workspace.primaryState.windowID)
                        .frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity)

                        ReaderPaneView(
                            state: rightState,
                            isPureFullScreen: workspace.isPureFullScreen,
                            topChromeHeight: chromeHeight,
                            isTopChromeVisible: chromeVisible,
                            isFocusedPane: workspace.activePane == .right,
                            onActivatePane: { workspace.activePane = .right },
                            onOpenFilePanel: { workspace.promptOpenFileInSplitView() },
                            onCloseContactSheet: {
                                workspace.setContactSheetVisible(false, for: rightState)
                            },
                            onClosePane: { workspace.closePane(.right) },
                            onScrollChromeHiddenChanged: { hidden in
                                workspace.setTopChromeHidden(hidden)
                            }
                        )
                        .id(rightState.windowID)
                        .frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    ReaderPaneView(
                        state: workspace.primaryState,
                        isPureFullScreen: workspace.isPureFullScreen,
                        topChromeHeight: chromeHeight,
                        isTopChromeVisible: chromeVisible,
                        isFocusedPane: true,
                        onActivatePane: { workspace.activePane = .left },
                        onOpenFilePanel: { WindowRouter.shared.promptOpenFiles() },
                        onCloseContactSheet: {
                            withAnimation(Self.previewContactSheetCurve) {
                                workspace.setContactSheetVisible(false, for: workspace.primaryState)
                            }
                        },
                        onScrollChromeHiddenChanged: { hidden in
                            workspace.setTopChromeHidden(hidden)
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
        HStack(spacing: 6) {
            WindowDragHandle()
                .frame(width: 74)

            sidebarMenu
                .menuStyle(.borderlessButton)
                .fixedSize()
                .padding(.horizontal, 7)
                .frame(height: 26)
                .vellumGlassControl(in: Capsule())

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
        .background {
            if hasPair {
                Rectangle()
                    .fill(VellumPalette.selectionFill(colorScheme).opacity(settings.enableLiquidGlass ? 0.45 : 1.0))
            }
        }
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
        .modifier(ReaderTabPillSurface(
            selected: selected,
            hovered: hoveredPane == pane,
            enableLiquidGlass: settings.enableLiquidGlass
        ))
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

/// Applies Liquid Glass directly on the tab content view (not inside `.background`) with sharp
/// square corners (`Rectangle()`, 0pt radius) so macOS 26 keeps the filename crisp inside `contentView`.
private struct ReaderTabPillSurface: ViewModifier {
    let selected: Bool
    let hovered: Bool
    let enableLiquidGlass: Bool
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        if enableLiquidGlass, #available(macOS 26.0, *) {
            if selected {
                content
                    .glassEffect(.regular.tint(VellumPalette.accentColor.opacity(0.86)).interactive(), in: Rectangle())
            } else if hovered {
                content
                    .glassEffect(.regular.interactive(), in: Rectangle())
            } else {
                content
                    .glassEffect(.clear.interactive(), in: Rectangle())
            }
        } else {
            content
                .background {
                    if selected {
                        Rectangle().fill(VellumPalette.accentColor)
                    } else if hovered {
                        Rectangle().fill(VellumPalette.selectionFill(colorScheme))
                    }
                }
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
    let topChromeHeight: CGFloat
    let isTopChromeVisible: Bool
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.openSettings) private var openSettings
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var searchFieldFocused: Bool

    let isFocusedPane: Bool
    let onActivatePane: () -> Void
    let onOpenFilePanel: () -> Void
    let onCloseContactSheet: () -> Void
    var onClosePane: (() -> Void)? = nil
    var onScrollChromeHiddenChanged: ((Bool) -> Void)? = nil
    @State private var isHovering = false

    // Apple Preview-faithful Contact Sheet hero zoom transition state
    @State private var paneSize: CGSize = .zero
    @State private var contactSheetCardFrames: [Int: CGRect] = [:]
    @State private var contactSheetMounted: Bool = false
    @State private var gridProgress: CGFloat = 0
    @State private var heroAnchor: UnitPoint = .center
    @State private var heroPageIndex: Int? = nil
    @State private var heroImage: NSImage? = nil
    @State private var heroRect: CGRect = .zero
    @State private var heroCornerRadius: CGFloat = 0
    @State private var heroShadowOpacity: Double = 0.12
    @State private var pendingCloseTargetIndex: Int? = nil
    @State private var transitionGeneration: Int = 0
    @State private var isTransitioningContactSheet: Bool = false

    private let paneCoordSpace = "vellumReaderPaneSpace"

    private var previewOpenAnimation: Animation {
        .timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.34)
    }

    private var previewCloseAnimation: Animation {
        .timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.30)
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                if state.document != nil {
                    let readerHidden = contactSheetMounted && (gridProgress > 0.02 || heroPageIndex != nil)
                    VellumPDFView(
                        state: state,
                        isPureFullScreen: isPureFullScreen,
                        topContentInset: topChromeHeight,
                        onActivate: isFocusedPane ? nil : onActivatePane,
                        onScrollChromeHiddenChanged: onScrollChromeHiddenChanged
                    )
                        .ignoresSafeArea(isPureFullScreen ? .all : .container, edges: isPureFullScreen ? .all : .bottom)
                        .opacity(readerHidden ? Double(max(0, 1 - gridProgress * 2.4)) : 1)
                        .allowsHitTesting(!state.showPageThumbnails && !contactSheetMounted)

                    if contactSheetMounted {
                        let gridScale = 1.0 + (1.0 - gridProgress) * 0.24
                        PageThumbnailsView(
                            state: state,
                            onCloseContactSheet: { targetIdx in
                                pendingCloseTargetIndex = targetIdx
                                onCloseContactSheet()
                            },
                            paneCoordSpaceName: paneCoordSpace,
                            onCardFrameChanged: { idx, frame in
                                contactSheetCardFrames[idx] = frame
                            },
                            hiddenHeroIndex: heroPageIndex,
                            deferThumbnailRendering: isTransitioningContactSheet
                        )
                        .padding(.top, topChromeHeight)
                        .compositingGroup()
                        .scaleEffect(gridScale, anchor: heroAnchor)
                        .opacity(Double(gridProgress))
                        .allowsHitTesting(state.showPageThumbnails)
                        .zIndex(18)
                    }

                    if let heroImage, heroPageIndex != nil, heroRect.width > 1, heroRect.height > 1 {
                        Image(nsImage: heroImage)
                            .resizable()
                            .scaledToFill()
                            .frame(width: heroRect.width, height: heroRect.height)
                            .background(Color.white)
                            .clipShape(RoundedRectangle(cornerRadius: heroCornerRadius, style: .continuous))
                            .shadow(color: .black.opacity(heroShadowOpacity), radius: 14, y: 4)
                            .position(x: heroRect.midX, y: heroRect.midY)
                            .allowsHitTesting(false)
                            .zIndex(19)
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
                    .padding(.top, (isTopChromeVisible ? topChromeHeight : 0) + 12)
                    .animation(ContentView.topChromeSlideCurve, value: isTopChromeVisible)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(25)
                }

                if state.showSearchBar && state.document != nil {
                    findBar
                        .padding(.top, (isTopChromeVisible ? topChromeHeight : 0) + 12)
                        .animation(ContentView.topChromeSlideCurve, value: isTopChromeVisible)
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
            .coordinateSpace(name: paneCoordSpace)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { paneSize = $0 }
            .onChange(of: state.showPageThumbnails) { _, shown in
                if shown {
                    beginPreviewOpenAnimation(paneSize: geo.size)
                } else {
                    beginPreviewCloseAnimation(paneSize: geo.size)
                }
            }
            .onAppear {
                paneSize = geo.size
                if state.showPageThumbnails {
                    contactSheetMounted = true
                    gridProgress = 1
                }
            }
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
                    .padding(.top, (isTopChromeVisible ? topChromeHeight : 0) + 10)
                    .padding(.trailing, 22)
                    .animation(ContentView.topChromeSlideCurve, value: isTopChromeVisible)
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
            if shown {
                onScrollChromeHiddenChanged?(false)
                searchFieldFocused = true
            }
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
                .frame(width: 200)
                .focused($searchFieldFocused)
                .onSubmit { state.submitSearch() }

            Button {
                state.toggleSearchExactMatch()
            } label: {
                Text(settings.t("精确匹配", "Exact Match"))
                    .font(.system(size: 11, weight: state.searchExactMatch ? .semibold : .regular))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .foregroundStyle(state.searchExactMatch ? VellumPalette.onAccentColor : Color.secondary)
                    .background(
                        state.searchExactMatch ? VellumPalette.accentColor : Color.primary.opacity(0.07),
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
            .help(settings.t("精确匹配（区分大小写且全词匹配）", "Exact Match (case-sensitive, whole word)"))

            if !state.searchHits.isEmpty {
                Text("\(state.activeSearchIndex + 1) / \(state.searchHits.count)")
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Button { state.previousSearchHit() } label: { Image(systemName: "chevron.up") }
                    .buttonStyle(.plain)
                Button { state.nextSearchHit() } label: { Image(systemName: "chevron.down") }
                    .buttonStyle(.plain)
            } else if state.hasSearchedCurrentQuery && !state.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("0 / 0")
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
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

    // MARK: - Apple Preview Contact Sheet Hero Zoom Transition

    private func readerPageRect(for pageIndex: Int, paneSize: CGSize) -> CGRect {
        let fallbackRatio: CGFloat = {
            if let page = state.document?.page(at: pageIndex) {
                let b = page.bounds(for: .cropBox)
                if b.height > 0 { return b.width / b.height }
            }
            return 0.72
        }()
        if let pdfView = state.pdfView,
           let doc = pdfView.document,
           pageIndex >= 0, pageIndex < doc.pageCount,
           let page = doc.page(at: pageIndex) {
            let pageBounds = page.bounds(for: pdfView.displayBox)
            let appKitRect = pdfView.convert(pageBounds, from: page)
            let swiftRect = CGRect(
                x: appKitRect.minX,
                y: pdfView.bounds.height - appKitRect.maxY,
                width: appKitRect.width,
                height: appKitRect.height
            )
            if swiftRect.width > 40, swiftRect.height > 40,
               swiftRect.intersects(CGRect(origin: .zero, size: paneSize).insetBy(dx: -120, dy: -120)) {
                return swiftRect
            }
        }
        let maxH = max(120, paneSize.height - 40)
        let maxW = max(120, paneSize.width - 40)
        let w = min(maxW, maxH * fallbackRatio)
        let h = w / max(0.2, fallbackRatio)
        return CGRect(x: (paneSize.width - w) * 0.5, y: (paneSize.height - h) * 0.5, width: w, height: h)
    }

    private func fallbackCardRect(for pageIndex: Int, paneSize: CGSize) -> CGRect {
        let w: CGFloat = 164
        let ratio: CGFloat = {
            if let page = state.document?.page(at: pageIndex) {
                let b = page.bounds(for: .cropBox)
                if b.height > 0 { return b.width / b.height }
            }
            return 0.72
        }()
        let h = min(w * 1.42, w / max(0.2, ratio))
        return CGRect(x: (paneSize.width - w) * 0.5, y: (paneSize.height - h) * 0.5, width: w, height: h)
    }

    private func unitAnchor(for rect: CGRect, in size: CGSize) -> UnitPoint {
        guard size.width > 1, size.height > 1 else { return .center }
        let x = max(0.05, min(0.95, rect.midX / size.width))
        let y = max(0.05, min(0.95, rect.midY / size.height))
        return UnitPoint(x: x, y: y)
    }

    private func renderHeroSnapshot(for pageIndex: Int, targetRect: CGRect) -> NSImage? {
        guard let doc = state.document, pageIndex >= 0, pageIndex < doc.pageCount,
              let page = doc.page(at: pageIndex) else { return nil }
        // Prefer an already-cached thumbnail (0ms, zero main-thread PDF rasterization during animation).
        if let cached = ThumbnailImageCache.shared.anyCachedThumbnail(
            docID: ThumbnailImageCache.docKey(doc),
            mutationToken: state.pageMutationToken,
            index: pageIndex,
            rotation: page.rotation
        ) {
            return cached
        }
        // Lightweight fallback if page was never cached yet.
        let sz = CGSize(width: 280, height: 392)
        return page.thumbnail(of: sz, for: .cropBox)
    }

    private func beginPreviewOpenAnimation(paneSize size: CGSize) {
        transitionGeneration += 1
        let gen = transitionGeneration
        let idx = max(0, min(max(0, state.pageCount - 1), state.currentPageIndex))
        let srcRect = readerPageRect(for: idx, paneSize: size)

        isTransitioningContactSheet = true
        heroPageIndex = idx
        heroImage = renderHeroSnapshot(for: idx, targetRect: srcRect)
        heroRect = srcRect
        heroCornerRadius = 0
        heroShadowOpacity = 0.14
        gridProgress = 0
        contactSheetMounted = true

        // Allow one layout pass so PageThumbnailsView reports its exact card frame before GPU zoom starts.
        DispatchQueue.main.async {
            guard transitionGeneration == gen, state.showPageThumbnails else { return }
            let liveSize = paneSize.width > 1 ? paneSize : size
            let dstRect = contactSheetCardFrames[idx] ?? fallbackCardRect(for: idx, paneSize: liveSize)
            heroAnchor = unitAnchor(for: dstRect, in: liveSize)
            withAnimation(previewOpenAnimation) {
                heroRect = dstRect
                heroCornerRadius = VellumPalette.Radius.small
                heroShadowOpacity = 0.24
                gridProgress = 1
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.36) {
                guard transitionGeneration == gen else { return }
                heroPageIndex = nil
                heroImage = nil
                isTransitioningContactSheet = false
            }
        }
    }

    private func beginPreviewCloseAnimation(paneSize size: CGSize) {
        transitionGeneration += 1
        let gen = transitionGeneration
        let idx = max(0, min(max(0, state.pageCount - 1), pendingCloseTargetIndex ?? state.currentPageIndex))
        pendingCloseTargetIndex = nil

        isTransitioningContactSheet = true
        let cardRect = contactSheetCardFrames[idx] ?? fallbackCardRect(for: idx, paneSize: size)
        let dstRect = readerPageRect(for: idx, paneSize: size)
        heroAnchor = unitAnchor(for: cardRect, in: size)
        heroPageIndex = idx
        heroImage = renderHeroSnapshot(for: idx, targetRect: dstRect)
        heroRect = cardRect
        heroCornerRadius = VellumPalette.Radius.small
        heroShadowOpacity = 0.24
        contactSheetMounted = true

        withAnimation(previewCloseAnimation) {
            heroRect = dstRect
            heroCornerRadius = 0
            heroShadowOpacity = 0.08
            gridProgress = 0
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) {
            guard transitionGeneration == gen, !state.showPageThumbnails else { return }
            contactSheetMounted = false
            heroPageIndex = nil
            heroImage = nil
            isTransitioningContactSheet = false
        }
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
