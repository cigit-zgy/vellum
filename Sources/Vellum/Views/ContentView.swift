import VellumCore
import AppKit
import SwiftUI
import UniformTypeIdentifiers

public struct ContentView: View {
    @ObservedObject public var workspace: WorkspaceController
    public var isActiveTab: Bool = true
    @Environment(\.colorScheme) private var colorScheme

    public init(workspace: WorkspaceController, isActiveTab: Bool = true) {
        self.workspace = workspace
        self.isActiveTab = isActiveTab
    }

    private var focusedState: ReaderState {
        workspace.focusedState
    }

    public var body: some View {
        GeometryReader { geometry in
            let readerMinimum: CGFloat = workspace.isSplitViewActive ? 560 : 480
            let availableWidth = geometry.size.width - readerMinimum
            // Both sidebar and reader stay full-height (zero NSView relayout jitter when the top bar
            // glides away on downward scroll); their scroll views reserve `chromeHeight` at the top so
            // page 1 & thumbnail 1 start cleanly beneath the unified Liquid Glass top bar.
            let chromeHeight = workspace.isPureFullScreen ? 0 : ReaderTopBar.height
            HStack(spacing: 0) {
                if workspace.showSidebar && !workspace.isPureFullScreen {
                    SidebarView(state: focusedState, topContentInset: chromeHeight, isActiveTab: isActiveTab)
                        .id(focusedState.windowID)
                        .frame(width: ReaderSidebarMetrics.width(
                            for: workspace.sidebarWidth,
                            availableWidth: availableWidth
                        ))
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
                            isActiveTab: isActiveTab,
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
                            isActiveTab: isActiveTab,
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
                        .overlay {
                            if workspace.isVisualDiffEnabled, let diffImg = workspace.visualDiffOverlayImage {
                                Image(nsImage: diffImg)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .opacity(0.75)
                                    .allowsHitTesting(false)
                            }
                        }
                        .id(rightState.windowID)
                        .frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    ReaderPaneView(
                        state: workspace.primaryState,
                        isPureFullScreen: workspace.isPureFullScreen,
                        topChromeHeight: chromeHeight,
                        isTopChromeVisible: chromeVisible,
                        isActiveTab: isActiveTab,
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

            // #4 Split Visual Diff floating control pill
            if workspace.isSplitViewActive && workspace.isVisualDiffEnabled && !workspace.isPureFullScreen {
                HStack(spacing: 10) {
                    Image(systemName: "square.on.square.intersection.dashed")
                        .foregroundStyle(VellumPalette.accentColor)
                    Text(String(format: "Diff %.2f%%", workspace.visualDiffChangedPercent))
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    Button {
                        workspace.isLeftPaneLocked.toggle()
                    } label: {
                        Image(systemName: workspace.isLeftPaneLocked ? "lock.fill" : "lock.open")
                            .foregroundStyle(workspace.isLeftPaneLocked ? VellumPalette.accentColor : .secondary)
                    }
                    .buttonStyle(.plain)
                    .help(AppSettings.shared.t("锁定左侧页码（固定图表/公式）", "Lock left pane (pin figure/equation)"))
                    Button {
                        workspace.refreshVisualDiff()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.plain)
                    .help(AppSettings.shared.t("刷新像素对比", "Refresh visual diff"))
                    Button {
                        workspace.toggleVisualDiff()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .vellumGlassRounded(VellumPalette.Radius.medium, interactive: true)
                .padding(.top, (chromeVisible ? chromeHeight : 0) + 10)
                .zIndex(45)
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

            // #10 ⌘K Quick Command Palette overlay
            if workspace.showCommandPalette {
                CommandPaletteView(workspace: workspace) {
                    workspace.showCommandPalette = false
                }
                .zIndex(90)
            }
        }
        .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $workspace.showPreflightSheet) {
            PreflightSheetView(state: workspace.focusedState)
        }
    }
}

enum ReaderWindowCoords {
    static let space = "vellumReaderWindowSpace"
}

@MainActor
final class TabSplitDragController: ObservableObject {
    @Published var isActive: Bool = false
    @Published var draggedTitle: String = ""
    @Published var targetSide: WorkspacePane = .right
    @Published var pointerLocation: CGPoint = .zero
    @Published var windowSize: CGSize = .zero

    func update(title: String, pointer: CGPoint, sidebarWidth: CGFloat) {
        draggedTitle = title
        pointerLocation = pointer
        let readerWidth = max(1, windowSize.width - sidebarWidth)
        let readerMidX = sidebarWidth + readerWidth * 0.5
        let nextSide: WorkspacePane = pointer.x < readerMidX ? .left : .right
        if targetSide != nextSide {
            targetSide = nextSide
        }
        if !isActive {
            isActive = true
        }
    }

    func reset() {
        guard isActive || !draggedTitle.isEmpty else { return }
        isActive = false
        draggedTitle = ""
    }
}

/// Classic horizontal trombone paperclip vector shape that spans across the seam of two paired
/// split-view tabs so they read as physically stitched/clamped together.
struct HorizontalPaperclipShape: Shape {
    func path(in rect: CGRect) -> Path {
        // Designed on a 24x10 canonical grid and scaled cleanly to `rect`.
        let sx = rect.width / 24.0
        let sy = rect.height / 10.0
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy)
        }
        var p = Path()
        // Outer top bar -> right U-turn (clamps Right Tab) -> outer bottom bar
        // -> left U-turn (clamps Left Tab) -> inner top bar -> inner right U-turn -> inner bottom tail
        p.move(to: pt(6.5, 1.0))
        p.addLine(to: pt(19.0, 1.0))
        p.addCurve(to: pt(19.0, 9.0), control1: pt(24.3, 1.0), control2: pt(24.3, 9.0))
        p.addLine(to: pt(4.2, 9.0))
        p.addCurve(to: pt(4.2, 3.0), control1: pt(0.2, 9.0), control2: pt(0.2, 3.0))
        p.addLine(to: pt(17.8, 3.0))
        p.addCurve(to: pt(17.8, 7.0), control1: pt(20.6, 3.0), control2: pt(20.6, 7.0))
        p.addLine(to: pt(7.8, 7.0))
        return p
    }
}

/// Full-window translucent Liquid Glass drop preview shown when a tab is dragged downward
/// into the left or right half of the reading area to compare two open PDFs side-by-side.
struct TabSplitDropOverlay: View {
    @ObservedObject var workspace: WorkspaceController
    @ObservedObject var splitDrag: TabSplitDragController
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        GeometryReader { geo in
            let sidebarW: CGFloat = (workspace.showSidebar && !workspace.isPureFullScreen)
                ? ReaderSidebarMetrics.width(
                    for: workspace.sidebarWidth,
                    availableWidth: max(0, geo.size.width - 480)
                )
                : 0
            let topInset: CGFloat = workspace.isPureFullScreen ? 0 : ReaderTopBar.height
            let readerW = max(120, geo.size.width - sidebarW)
            let readerH = max(120, geo.size.height - topInset)
            let halfW = readerW * 0.5
            let pad: CGFloat = 14
            let zoneW = max(80, halfW - pad * 1.5)
            let zoneH = max(80, readerH - pad * 2)
            let zoneX = splitDrag.targetSide == .left
                ? (sidebarW + pad + zoneW * 0.5)
                : (sidebarW + halfW + pad * 0.5 + zoneW * 0.5)
            let zoneY = topInset + pad + zoneH * 0.5

            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(VellumPalette.accentColor.opacity(0.11))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(VellumPalette.accentColor.opacity(0.65), lineWidth: 2)
                    )
                    .overlay {
                        VStack(spacing: 8) {
                            Image(systemName: "rectangle.split.2x1")
                                .font(.system(size: 22, weight: .medium))
                                .foregroundStyle(VellumPalette.accentColor)
                            Text(
                                splitDrag.targetSide == .left
                                    ? settings.t("松手放到左侧分屏对比", "Drop to Compare on Left")
                                    : settings.t("松手放到右侧分屏对比", "Drop to Compare on Right")
                            )
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(.primary)
                            if !splitDrag.draggedTitle.isEmpty {
                                Text(splitDrag.draggedTitle)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .frame(maxWidth: max(120, zoneW - 48))
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 14)
                        .vellumGlassRounded(14, interactive: false)
                    }
                    .frame(width: zoneW, height: zoneH)
                    .position(x: zoneX, y: zoneY)
                    .shadow(color: VellumPalette.accentColor.opacity(0.18), radius: 18, y: 6)
                    .animation(.spring(response: 0.24, dampingFraction: 0.84), value: splitDrag.targetSide)

                // Lifted floating tab pill tracking the cursor outside the 38pt clipped tab bar.
                HStack(spacing: 7) {
                    HorizontalPaperclipShape()
                        .stroke(
                            VellumPalette.onAccentColor,
                            style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
                        )
                        .frame(width: 18, height: 8)
                    Text(splitDrag.draggedTitle)
                        .font(.system(size: NSFont.systemFontSize(for: .regular), weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .foregroundStyle(VellumPalette.onAccentColor)
                .padding(.horizontal, 12)
                .frame(height: 27)
                .frame(maxWidth: 230)
                .background(VellumPalette.accentColor.opacity(0.92), in: Capsule())
                .shadow(color: .black.opacity(0.28), radius: 12, y: 5)
                .scaleEffect(1.04)
                .position(splitDrag.pointerLocation)
            }
            .allowsHitTesting(false)
        }
    }
}

struct ReaderTopBar: View {
    /// Height of the tab strip; `ContentView` reserves the same room above the reader.
    static let height: CGFloat = 38
    private static let tabSpacing: CGFloat = 5

    @ObservedObject var tabs: ReaderWindowTabs
    @ObservedObject var workspace: WorkspaceController
    @ObservedObject var splitDrag: TabSplitDragController
    @ObservedObject private var settings = AppSettings.shared

    // Live-reflow horizontal tab drag state (mirrors SidebarView thumbnail drag-reorder)
    @State private var tabFrames: [Int: CGRect] = [:]
    @State private var tabStripFrameInWindow: CGRect = .zero
    @State private var dragBaseFrames: [Int: CGRect] = [:]
    @State private var draggedTabIndex: Int? = nil
    @State private var draggedTabID: UUID? = nil
    @State private var dragTranslationX: CGFloat = 0
    @State private var activeDropSlot: Int? = nil
    @State private var settlingTabID: UUID? = nil
    @State private var settlingOffsetX: CGFloat = 0
    @State private var settleGeneration: Int = 0

    // Live-reflow intra-pair Left <-> Right swap state for paired Split View tabs
    @State private var pairSwapTabID: UUID? = nil
    @State private var pairSwapSourcePane: WorkspacePane? = nil
    @State private var pairSwapTranslationX: CGFloat = 0
    @State private var pairSwapWillSwap: Bool = false

    private let tabStripCoordSpace = "vellumTabStripSpace"

    private var focusedState: ReaderState { workspace.focusedState }
    private var isDraggingTabs: Bool { draggedTabID != nil || pairSwapTabID != nil }

    /// Chrome only: the sidebar and the reader column draw their own translucent material underneath,
    /// so the strip is transparent wherever Preview's title bar is.
    var body: some View {
        let liveOffsets: [Int: CGFloat] = {
            guard !splitDrag.isActive, let dragIdx = draggedTabIndex, let slot = activeDropSlot else { return [:] }
            return TabDragReflow.liveOffsets(
                count: tabs.tabs.count,
                movingIndex: dragIdx,
                to: slot,
                baseFrames: dragBaseFrames,
                spacing: Self.tabSpacing
            )
        }()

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
                    ZStack(alignment: .leading) {
                        // Subtle opened-gap landing outline matching SidebarView thumbnail drag
                        if !splitDrag.isActive,
                           let dragIdx = draggedTabIndex,
                           let slot = activeDropSlot,
                           let gapRect = TabDragReflow.landingGapRect(
                               count: tabs.tabs.count,
                               movingIndex: dragIdx,
                               to: slot,
                               baseFrames: dragBaseFrames,
                               spacing: Self.tabSpacing
                           ) {
                            Capsule()
                                .fill(VellumPalette.accentColor.opacity(0.09))
                                .overlay(
                                    Capsule()
                                        .strokeBorder(
                                            VellumPalette.accentColor.opacity(0.45),
                                            style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])
                                        )
                                )
                                .frame(width: max(40, gapRect.width - 4), height: max(20, gapRect.height - 4))
                                .offset(x: gapRect.minX + 2)
                                .animation(.spring(response: 0.25, dampingFraction: 0.85), value: slot)
                                .allowsHitTesting(false)
                                .zIndex(5)
                        }

                        HStack(spacing: Self.tabSpacing) {
                            ForEach(Array(tabs.tabs.enumerated()), id: \.element.tabID) { idx, tab in
                                let isBeingDragged = (draggedTabID == tab.tabID)
                                let isDetachedToSplit = isBeingDragged && splitDrag.isActive
                                let isSettling = (settlingTabID == tab.tabID)
                                let xOffset: CGFloat = {
                                    if isDetachedToSplit { return 0 }
                                    if isBeingDragged { return dragTranslationX }
                                    if isSettling { return settlingOffsetX }
                                    return liveOffsets[idx] ?? 0
                                }()

                                ReaderTabButton(
                                    tab: tab,
                                    tabs: tabs,
                                    dragCoordSpace: ReaderWindowCoords.space,
                                    pairSwapSourcePane: pairSwapTabID == tab.tabID ? pairSwapSourcePane : nil,
                                    pairSwapTranslationX: pairSwapTabID == tab.tabID ? pairSwapTranslationX : 0,
                                    pairSwapWillSwap: pairSwapTabID == tab.tabID ? pairSwapWillSwap : false,
                                    onDragChanged: { target, value in
                                        handleTabDragChanged(index: idx, tab: tab, target: target, value: value)
                                    },
                                    onDragEnded: { target, value in
                                        handleTabDragEnded(index: idx, tab: tab, target: target, value: value)
                                    }
                                )
                                .id(tab.tabID)
                                // Measure un-offset, un-scaled resting layout frame before lift/offset modifiers.
                                .onGeometryChange(for: CGRect.self) { geometry in
                                    geometry.frame(in: .named(tabStripCoordSpace))
                                } action: { frame in
                                    if !isDraggingTabs {
                                        tabFrames[idx] = frame
                                    }
                                }
                                .opacity(isDetachedToSplit ? 0.28 : 1.0)
                                .scaleEffect(isBeingDragged && !isDetachedToSplit ? 1.03 : 1.0)
                                .shadow(
                                    color: (isBeingDragged && !isDetachedToSplit) ? .black.opacity(0.24) : .clear,
                                    radius: (isBeingDragged && !isDetachedToSplit) ? 10 : 0,
                                    y: (isBeingDragged && !isDetachedToSplit) ? 4 : 0
                                )
                                .offset(x: xOffset)
                                .zIndex(isBeingDragged ? 30 : (isSettling ? 20 : 10))
                                .animation(
                                    isBeingDragged ? nil : (isDraggingTabs ? .spring(response: 0.25, dampingFraction: 0.85) : nil),
                                    value: activeDropSlot
                                )
                                .animation(.spring(response: 0.22, dampingFraction: 0.84), value: isBeingDragged)
                                .animation(.easeOut(duration: 0.14), value: isDetachedToSplit)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .coordinateSpace(name: tabStripCoordSpace)
                    .onGeometryChange(for: CGRect.self) { geometry in
                        geometry.frame(in: .named(ReaderWindowCoords.space))
                    } action: { frame in
                        tabStripFrameInWindow = frame
                    }
                }
                .scrollIndicators(.hidden)
                .onChange(of: tabs.active.tabID) { _, id in
                    proxy.scrollTo(id, anchor: .trailing)
                }
                .onChange(of: tabs.tabs.map(\.tabID)) { _, ids in
                    tabFrames = tabFrames.filter { $0.key < ids.count }
                    if let dragging = draggedTabID, !ids.contains(dragging) {
                        cancelTabDrag()
                    }
                    if let swapping = pairSwapTabID, !ids.contains(swapping) {
                        cancelTabDrag()
                    }
                }
                .layoutPriority(1)
            }

            WindowDragHandle()
                .frame(width: 18)
        }
        .frame(height: Self.height)
    }

    /// Partner tab for downward Split-Compare drop:
    /// - Dragging any inactive single-PDF tab pairs with the currently active single-PDF tab.
    /// - When exactly 2 tabs are open, dragging the active tab itself also pairs with the other tab.
    private func splitPartner(for tab: WorkspaceController) -> WorkspaceController? {
        guard !tab.isSplitViewActive, tab.primaryState.document != nil else { return nil }
        let candidate: WorkspaceController?
        if tab !== tabs.active {
            candidate = tabs.active
        } else if tabs.tabs.count == 2 {
            candidate = tabs.tabs.first { $0 !== tab }
        } else {
            candidate = nil
        }
        guard let partner = candidate,
              !partner.isSplitViewActive,
              partner.primaryState.document != nil else { return nil }
        return partner
    }

    private func handleTabDragChanged(index: Int, tab: WorkspaceController, target: ReaderTabTapTarget, value: DragGesture.Value) {
        let dist = hypot(value.translation.width, value.translation.height)

        // 1. Continue active intra-pair Left <-> Right swap drag on a paired Split View tab.
        if pairSwapTabID == tab.tabID, let pane = pairSwapSourcePane {
            let pairW = max(180, dragBaseFrames[index]?.width ?? tabFrames[index]?.width ?? 380)
            let dx = value.translation.width
            // If user pulls past the outer edge when other tabs exist, seamlessly hand off to whole-pair reorder.
            let pulledOutward = (pane == .left && (dx < -24 || dx > pairW * 0.94))
                || (pane == .right && (dx > 24 || dx < -pairW * 0.94))
            if tabs.tabs.count > 1 && pulledOutward {
                pairSwapTabID = nil
                pairSwapSourcePane = nil
                pairSwapTranslationX = 0
                pairSwapWillSwap = false
                draggedTabIndex = index
                draggedTabID = tab.tabID
                activeDropSlot = index
            } else {
                pairSwapTranslationX = dx
                let nextSwap: Bool
                if pane == .left {
                    nextSwap = pairSwapWillSwap ? (dx > pairW * 0.17) : (dx > pairW * 0.23)
                } else {
                    nextSwap = pairSwapWillSwap ? (dx < -pairW * 0.17) : (dx < -pairW * 0.23)
                }
                if pairSwapWillSwap != nextSwap {
                    pairSwapWillSwap = nextSwap
                }
                return
            }
        }

        // 2. Decide drag mode once movement passes 6pt dead zone.
        if draggedTabID == nil && pairSwapTabID == nil {
            guard dist >= 6 else { return }

            // Dragging either half of a paired Split View tab inward (or when it's the only tab)
            // swaps Left <-> Right with thumbnail-style live reflow!
            if tab.hasDistinctComparison, case let .pane(pane) = target {
                let movingInward = (pane == .left && value.translation.width > 0)
                    || (pane == .right && value.translation.width < 0)
                if tabs.tabs.count == 1 || movingInward {
                    settleGeneration += 1
                    settlingTabID = nil
                    settlingOffsetX = 0
                    dragBaseFrames = tabFrames
                    pairSwapTabID = tab.tabID
                    pairSwapSourcePane = pane
                    pairSwapTranslationX = value.translation.width
                    pairSwapWillSwap = false
                    WindowRouter.shared.draggingTabID = tab.tabID
                    return
                }
            }

            guard tabs.tabs.count > 1, tabFrames[index] != nil else { return }
            settleGeneration += 1
            settlingTabID = nil
            settlingOffsetX = 0
            dragBaseFrames = tabFrames
            draggedTabIndex = index
            draggedTabID = tab.tabID
            activeDropSlot = index
            WindowRouter.shared.draggingTabID = tab.tabID
        }
        guard draggedTabID == tab.tabID, let dragIdx = draggedTabIndex, let baseRect = dragBaseFrames[dragIdx] else { return }

        // Pull downward into the reader canvas -> Split-Compare Drop Mode (with 10pt hysteresis).
        let canSplit = splitPartner(for: tab) != nil
        let splitThreshold: CGFloat = splitDrag.isActive ? 26 : 36
        if canSplit && value.translation.height >= splitThreshold {
            if activeDropSlot != nil {
                activeDropSlot = nil
            }
            let sidebarW: CGFloat = (workspace.showSidebar && !workspace.isPureFullScreen)
                ? ReaderSidebarMetrics.width(
                    for: workspace.sidebarWidth,
                    availableWidth: max(0, splitDrag.windowSize.width - 480)
                )
                : 0
            splitDrag.update(
                title: tab.tabTitle(for: .left),
                pointer: value.location,
                sidebarWidth: sidebarW
            )
            return
        }

        if splitDrag.isActive {
            splitDrag.reset()
        }

        let minAllowed = -baseRect.minX
        let maxRight = (dragBaseFrames.values.map(\.maxX).max() ?? baseRect.maxX) + 12
        let maxAllowed = max(0, maxRight - baseRect.maxX)
        dragTranslationX = min(max(value.translation.width, minAllowed), maxAllowed)
        let pointerInStripX = value.location.x - tabStripFrameInWindow.minX
        if let slot = TabDragReflow.horizontalSlot(
            atX: pointerInStripX,
            frames: dragBaseFrames,
            count: tabs.tabs.count
        ), activeDropSlot != slot {
            activeDropSlot = slot
        }
    }

    private func handleTabDragEnded(index: Int, tab: WorkspaceController, target: ReaderTabTapTarget, value: DragGesture.Value) {
        if pairSwapTabID == tab.tabID {
            let shouldSwap = pairSwapWillSwap
            if shouldSwap {
                var noAnim = Transaction()
                noAnim.disablesAnimations = true
                withTransaction(noAnim) {
                    cancelTabDrag()
                    tab.swapSplitPanes()
                }
            } else {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                    pairSwapTranslationX = 0
                    pairSwapWillSwap = false
                }
                pairSwapTabID = nil
                pairSwapSourcePane = nil
                dragBaseFrames = [:]
                WindowRouter.shared.draggingTabID = nil
            }
            return
        }

        if draggedTabID == tab.tabID, let dragIdx = draggedTabIndex {
            if splitDrag.isActive, let partner = splitPartner(for: tab) {
                let side = splitDrag.targetSide
                var noAnim = Transaction()
                noAnim.disablesAnimations = true
                withTransaction(noAnim) {
                    cancelTabDrag()
                    tabs.mergeTabsForSplitView(dragged: tab, into: partner, placingDraggedOn: side)
                }
                return
            }

            let pointerInStripX = value.location.x - tabStripFrameInWindow.minX
            let slot = TabDragReflow.horizontalSlot(
                atX: pointerInStripX,
                frames: dragBaseFrames,
                count: tabs.tabs.count
            ) ?? activeDropSlot ?? dragIdx
            let baseRect = dragBaseFrames[dragIdx]
            let landingRect = TabDragReflow.landingGapRect(
                count: tabs.tabs.count,
                movingIndex: dragIdx,
                to: slot,
                baseFrames: dragBaseFrames,
                spacing: Self.tabSpacing
            )
            let currentVisualMinX = (baseRect?.minX ?? 0) + dragTranslationX
            let targetMinX = landingRect?.minX ?? (baseRect?.minX ?? 0)
            let residualX = currentVisualMinX - targetMinX

            var noAnim = Transaction()
            noAnim.disablesAnimations = true
            withTransaction(noAnim) {
                tabs.move(tab, toSlot: slot)
                cancelTabDrag()
                if abs(residualX) > 0.5 {
                    settlingTabID = tab.tabID
                    settlingOffsetX = residualX
                }
            }

            if abs(residualX) > 0.5 {
                settleGeneration += 1
                let gen = settleGeneration
                DispatchQueue.main.async {
                    guard settleGeneration == gen else { return }
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                        settlingOffsetX = 0
                    }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
                    guard settleGeneration == gen else { return }
                    settlingTabID = nil
                    settlingOffsetX = 0
                }
            }
        } else {
            switch target {
            case let .pane(pane):
                tabs.select(tab)
                if tab.hasDistinctComparison { tab.activePane = pane }
            case .unlinkPair:
                tabs.separateSplitViewIntoTabs(tab)
            }
        }
    }

    private func cancelTabDrag() {
        splitDrag.reset()
        draggedTabIndex = nil
        draggedTabID = nil
        dragTranslationX = 0
        activeDropSlot = nil
        pairSwapTabID = nil
        pairSwapSourcePane = nil
        pairSwapTranslationX = 0
        pairSwapWillSwap = false
        dragBaseFrames = [:]
        WindowRouter.shared.draggingTabID = nil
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
            Divider()
            sidebarModeButton(.research)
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

private enum ReaderTabTapTarget {
    case pane(WorkspacePane)
    case unlinkPair
}

private struct ReaderTabButton: View {
    private static let pairSpacing: CGFloat = 6

    @ObservedObject var tab: WorkspaceController
    @ObservedObject var tabs: ReaderWindowTabs
    let dragCoordSpace: String
    let pairSwapSourcePane: WorkspacePane?
    let pairSwapTranslationX: CGFloat
    let pairSwapWillSwap: Bool
    let onDragChanged: (ReaderTabTapTarget, DragGesture.Value) -> Void
    let onDragEnded: (ReaderTabTapTarget, DragGesture.Value) -> Void
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var hoveredPane: WorkspacePane?
    @State private var hoveredPaperclip: Bool = false
    @State private var leftSegmentWidth: CGFloat = 180
    @State private var rightSegmentWidth: CGFloat = 180

    private var isActive: Bool { tabs.active === tab }
    private var hasPair: Bool { tab.hasDistinctComparison }
    private var isSwappingPair: Bool { pairSwapSourcePane != nil }

    var body: some View {
        let leftOffset: CGFloat = {
            guard hasPair, let src = pairSwapSourcePane else { return 0 }
            if src == .left {
                return min(max(pairSwapTranslationX, -12), rightSegmentWidth + Self.pairSpacing + 12)
            }
            return pairSwapWillSwap ? (rightSegmentWidth + Self.pairSpacing) : 0
        }()
        let rightOffset: CGFloat = {
            guard hasPair, let src = pairSwapSourcePane else { return 0 }
            if src == .right {
                return min(max(pairSwapTranslationX, -(leftSegmentWidth + Self.pairSpacing + 12)), 12)
            }
            return pairSwapWillSwap ? -(leftSegmentWidth + Self.pairSpacing) : 0
        }()

        HStack(spacing: hasPair ? Self.pairSpacing : 0) {
            tabSegment(.left, state: tab.primaryState)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { leftSegmentWidth = $0 }
                .scaleEffect(pairSwapSourcePane == .left ? 1.03 : 1.0)
                .shadow(
                    color: pairSwapSourcePane == .left ? .black.opacity(0.24) : .clear,
                    radius: pairSwapSourcePane == .left ? 8 : 0,
                    y: pairSwapSourcePane == .left ? 3 : 0
                )
                .offset(x: leftOffset)
                .zIndex(pairSwapSourcePane == .left ? 30 : 10)
                .animation(
                    pairSwapSourcePane == .left ? nil : (isSwappingPair ? .spring(response: 0.25, dampingFraction: 0.85) : nil),
                    value: pairSwapWillSwap
                )

            if hasPair, let right = tab.splitState {
                tabSegment(.right, state: right)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { rightSegmentWidth = $0 }
                    .scaleEffect(pairSwapSourcePane == .right ? 1.03 : 1.0)
                    .shadow(
                        color: pairSwapSourcePane == .right ? .black.opacity(0.24) : .clear,
                        radius: pairSwapSourcePane == .right ? 8 : 0,
                        y: pairSwapSourcePane == .right ? 3 : 0
                    )
                    .offset(x: rightOffset)
                    .zIndex(pairSwapSourcePane == .right ? 30 : 10)
                    .animation(
                        pairSwapSourcePane == .right ? nil : (isSwappingPair ? .spring(response: 0.25, dampingFraction: 0.85) : nil),
                        value: pairSwapWillSwap
                    )
            }
        }
        // Horizontal paperclip physically stitched across the inner edges of both paired pills.
        .overlay(alignment: .leading) {
            if hasPair {
                let seamCenterX = leftSegmentWidth + Self.pairSpacing * 0.5
                horizontalStitchPaperclip
                    .offset(x: seamCenterX - 13)
                    .opacity(isSwappingPair ? 0.30 : 1.0)
                    .animation(.easeOut(duration: 0.14), value: isSwappingPair)
                    .zIndex(25)
            }
        }
        .padding(2)
        .background {
            if hasPair {
                Capsule()
                    .fill(VellumPalette.selectionFill(colorScheme).opacity(settings.enableLiquidGlass ? 0.45 : 1.0))
            }
        }
    }

    /// Crisp horizontal metallic paperclip spanning across the seam between Left & Right paired tabs.
    private var horizontalStitchPaperclip: some View {
        ZStack {
            if hoveredPaperclip {
                Capsule()
                    .fill(VellumPalette.floatingSurface(colorScheme).opacity(0.86))
                    .frame(width: 26, height: 15)
                    .shadow(color: .black.opacity(0.16), radius: 3, y: 1)
            }
            HorizontalPaperclipShape()
                .stroke(
                    Color.black.opacity(colorScheme == .dark ? 0.62 : 0.40),
                    style: StrokeStyle(lineWidth: 3.0, lineCap: .round, lineJoin: .round)
                )
                .frame(width: 22, height: 9.5)
                .offset(y: 0.5)
            HorizontalPaperclipShape()
                .stroke(
                    hoveredPaperclip
                        ? AnyShapeStyle(VellumPalette.accentColor)
                        : AnyShapeStyle(
                            LinearGradient(
                                colors: colorScheme == .dark
                                    ? [Color.white.opacity(0.98), Color.white.opacity(0.76)]
                                    : [Color.white.opacity(0.98), Color(white: 0.80)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        ),
                    style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round)
                )
                .frame(width: 22, height: 9.5)
        }
        .frame(width: 26, height: 24)
        .scaleEffect(hoveredPaperclip ? 1.12 : 1.0)
        .animation(.spring(response: 0.20, dampingFraction: 0.78), value: hoveredPaperclip)
        .contentShape(Rectangle())
        .onHover { hoveredPaperclip = $0 }
        .gesture(tabDragOrTapGesture(for: .unlinkPair))
        .accessibilityLabel(settings.t("已缝合的分屏对比（点击拆分）", "Stitched comparison (click to unlink)"))
        .help(settings.t("点击拆分为两个独立标签 · 拖动任一标签跨过别针可交换左右", "Click to unlink · Drag either tab across the paperclip to swap left & right"))
    }

    private func tabDragOrTapGesture(for target: ReaderTabTapTarget) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(dragCoordSpace))
            .onChanged { value in
                onDragChanged(target, value)
            }
            .onEnded { value in
                onDragEnded(target, value)
            }
    }

    private func tabSegment(_ pane: WorkspacePane, state: ReaderState) -> some View {
        let selected = isActive && (!hasPair || tab.activePane == pane)
        let title = tab.tabTitle(for: pane)
        return HStack(spacing: 0) {
            Text(title)
                .font(.system(size: NSFont.systemFontSize(for: .regular), weight: selected ? .medium : .regular))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, (hasPair && pane == .right) ? 14 : 9)
                .frame(height: 25)
                .contentShape(Rectangle())
                .gesture(tabDragOrTapGesture(for: .pane(pane)))
                .accessibilityAddTraits(.isButton)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help(state.fileURL?.path ?? title)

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
        .padding(.trailing, (hasPair && pane == .left) ? 7 : 0)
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
            if hasPair {
                Button(settings.t("拆分为两个标签页", "Separate into Two Tabs")) {
                    tabs.separateSplitViewIntoTabs(tab)
                }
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

/// Applies Liquid Glass directly on the tab content view (not inside `.background`) so macOS 26's
/// `NSGlassEffectView` places the filename text inside `contentView` rather than covering it.
private struct ReaderTabPillSurface: ViewModifier {
    let selected: Bool
    let hovered: Bool
    let enableLiquidGlass: Bool
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        if enableLiquidGlass, #available(macOS 26.0, *) {
            if selected {
                content
                    .glassEffect(.regular.tint(VellumPalette.accentColor.opacity(0.86)).interactive(), in: Capsule())
            } else if hovered {
                content
                    .glassEffect(.regular.interactive(), in: Capsule())
            } else {
                content
                    .glassEffect(.clear.interactive(), in: Capsule())
            }
        } else {
            content
                .background {
                    if selected {
                        Capsule().fill(VellumPalette.accentColor)
                    } else if hovered {
                        Capsule().fill(VellumPalette.selectionFill(colorScheme))
                    }
                }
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
    let isActiveTab: Bool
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
                        isActiveTab: isActiveTab,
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
                } else if state.hasLoadedContent {
                    ScientificAssetView(state: state)
                        .padding(.top, isPureFullScreen ? 0 : topChromeHeight)
                } else {
                    welcomeDropZone
                }

                // #1 Cross-Reference Hover Peek Card (300 DPI + Adaptive Multi-Row Grid <= 3/row, Zero Clutter)
                if let peek = state.hoverPeek, !peek.items.isEmpty, state.document != nil, !state.showPageThumbnails {
                    HoverPeekOverlayCard(
                        peek: peek,
                        paneSize: geo.size,
                        topChromeHeight: topChromeHeight
                    )
                    .allowsHitTesting(false)
                    .zIndex(34)
                }

                // #7 LaTeX Forward Sync animated pulse highlight band
                if state.forwardSyncPulseToken > 0, let syncText = state.forwardSyncLabel {
                    ForwardSyncPulseBanner(token: state.forwardSyncPulseToken, label: syncText)
                        .padding(.top, (isTopChromeVisible ? topChromeHeight : 0) + 14)
                        .allowsHitTesting(false)
                        .zIndex(36)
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


// MARK: - 300 DPI Single & Multi-Row Grid (<= 3 per Row) Cross-Reference Hover Peek Overlay

private struct HoverPeekOverlayCard: View {
    let peek: HoverPeekContext
    let paneSize: CGSize
    let topChromeHeight: CGFloat
    @ObservedObject private var settings = AppSettings.shared

    private func iconName(for kind: HoverPeekTargetKind) -> String {
        switch kind {
        case .figure: return "photo"
        case .table: return "tablecells"
        case .equation: return "function"
        case .reference, .generic: return "eye"
        }
    }

    private func itemTitle(_ item: HoverPeekItem, compact: Bool) -> String {
        let p = item.targetPageIndex + 1
        if let lbl = item.displayLabel, !lbl.isEmpty {
            if compact {
                return settings.t("\(lbl) · 第\(p)页", "\(lbl) · P.\(p)")
            }
            return settings.t("\(lbl) · 第 \(p) 页", "\(lbl) · Page \(p)")
        }
        return settings.t("第 \(p) 页", "Page \(p)")
    }

    private func clampedPosition(cardW: CGFloat, cardH: CGFloat) -> CGPoint {
        let minX = cardW * 0.5 + 12
        let maxX = max(minX, paneSize.width - cardW * 0.5 - 12)
        let px = min(max(peek.anchorPoint.x, minX), maxX)

        let topLimit = topChromeHeight + 10 + cardH * 0.5
        let botLimit = max(topLimit, paneSize.height - 12 - cardH * 0.5)
        let aboveY = peek.anchorPoint.y - cardH * 0.5 - 20
        let belowY = peek.anchorPoint.y + cardH * 0.5 + 20

        let py: CGFloat
        if aboveY >= topLimit {
            py = min(aboveY, botLimit)
        } else if belowY <= botLimit {
            py = max(belowY, topLimit)
        } else {
            // Large multi-row grid: center cleanly inside available vertical viewport
            py = (topLimit + botLimit) * 0.5
        }
        return CGPoint(x: px, y: py)
    }

    var body: some View {
        if peek.items.count == 1, let single = peek.items.first {
            singleCardBody(single)
        } else {
            multiGridCardBody(peek.items)
        }
    }

    private func singleCardBody(_ item: HoverPeekItem) -> some View {
        let imgSz = item.previewImage.size
        let aspect = (imgSz.width > 1 && imgSz.height > 1) ? (imgSz.width / imgSz.height) : 1.65
        let headerH: CGFloat = 27
        let pad: CGFloat = 12
        let isFloat = item.targetKind == .figure || item.targetKind == .table
        let paneCapW = max(240, paneSize.width * 0.90 - pad)
        let naturalEqCapW = max(240, imgSz.width * 1.72)
        let maxImgW = isFloat ? min(740, paneCapW) : min(600, min(paneCapW, naturalEqCapW))
        let maxImgH = min(isFloat ? 680 : 380, max(130, paneSize.height * (isFloat ? 0.78 : 0.60) - headerH - pad))
        let minImgH: CGFloat = item.targetKind == .equation ? 34 : 58
        let fittedSize: CGSize = {
            let wIfMaxH = maxImgH * aspect
            if wIfMaxH <= maxImgW {
                return CGSize(width: max(180, wIfMaxH), height: maxImgH)
            } else {
                return CGSize(width: maxImgW, height: max(minImgH, maxImgW / max(0.22, aspect)))
            }
        }()
        let cardW = fittedSize.width + pad
        let cardH = fittedSize.height + headerH + 8
        let pos = clampedPosition(cardW: cardW, cardH: cardH)

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Label(itemTitle(item, compact: false), systemImage: iconName(for: item.targetKind))
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.top, 7)

            ZStack(alignment: .top) {
                Image(nsImage: item.previewImage)
                    .resizable()
                    .interpolation(.high)
                    .antialiased(true)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: fittedSize.width, height: fittedSize.height)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                if item.targetKind.showsFocusBand {
                    Rectangle()
                        .fill(VellumPalette.accentColor.opacity(0.18))
                        .frame(width: fittedSize.width, height: 16)
                        .offset(y: max(0, min(fittedSize.height - 16, fittedSize.height * item.focusRatioFromTop - 8)))
                }
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 6)
        }
        .frame(width: cardW, height: cardH)
        .vellumGlassRounded(VellumPalette.Radius.medium, interactive: false)
        .shadow(color: .black.opacity(0.24), radius: 16, y: 6)
        .position(x: pos.x, y: pos.y)
    }

    private func multiGridCardBody(_ items: [HoverPeekItem]) -> some View {
        // Strictly <= 3 items per row; wraps vertically onto multiple rows when >= 4 items!
        let rows = HoverPeekGeometry.partitionGridRows(count: items.count, maxPerRow: 3)
        let maxCols = max(1, rows.map(\.count).max() ?? 2)
        let outerPad: CGFloat = 10
        let cellGap: CGFloat = 8
        let topBarH: CGFloat = 26
        let cellHeaderH: CGFloat = 19

        let maxAllowedGridW = max(320, min(1120, paneSize.width * 0.94) - outerPad * 2)
        let idealCellW: CGFloat = maxCols == 2 ? 430 : 340
        let gridW = min(maxAllowedGridW, CGFloat(maxCols) * idealCellW + CGFloat(maxCols - 1) * cellGap)
        let baseCellW = max(140, (gridW - CGFloat(maxCols - 1) * cellGap) / CGFloat(maxCols))

        let rawRowImgHeights: [CGFloat] = rows.map { rowIndices in
            var rowMax: CGFloat = 80
            for idx in rowIndices {
                let it = items[idx]
                let sz = it.previewImage.size
                let asp = (sz.width > 1 && sz.height > 1) ? (sz.width / sz.height) : 1.5
                let minH: CGFloat = it.targetKind == .equation ? 46 : 115
                let naturalH = min(390, max(minH, (baseCellW - 8) / max(0.28, asp)))
                if naturalH > rowMax { rowMax = naturalH }
            }
            return rowMax
        }

        let maxViewportCardH = max(240, min(820, paneSize.height * 0.84 - topChromeHeight * 0.35))
        let maxContentH = max(180, maxViewportCardH - topBarH - outerPad - 6)
        let unscaledContentH = rawRowImgHeights.reduce(0, +)
            + CGFloat(rows.count) * (cellHeaderH + 10)
            + CGFloat(max(0, rows.count - 1)) * cellGap

        // Gently scale row heights down so 2-row and 3-row grids fit cleanly without clipping
        let scaleDown: CGFloat = {
            guard unscaledContentH > maxContentH else { return 1.0 }
            let chromePerRow = CGFloat(rows.count) * (cellHeaderH + 10) + CGFloat(max(0, rows.count - 1)) * cellGap
            let availImgSum = max(CGFloat(rows.count) * 115, maxContentH - chromePerRow)
            let rawImgSum = max(1, rawRowImgHeights.reduce(0, +))
            return max(0.50, min(1.0, availImgSum / rawImgSum))
        }()

        let finalRowImgHeights = rawRowImgHeights.map { max(52, ($0 * scaleDown).rounded()) }
        let totalRowsContentH = finalRowImgHeights.reduce(0, +)
            + CGFloat(rows.count) * (cellHeaderH + 10)
            + CGFloat(max(0, rows.count - 1)) * cellGap
        let visibleContentH = min(maxContentH, totalRowsContentH)

        let cardW = gridW + outerPad * 2
        let cardH = visibleContentH + topBarH + outerPad + 2
        let pos = clampedPosition(cardW: cardW, cardH: cardH)

        let groupHeaderText: String = {
            let summary = peek.groupSummaryLabel ?? items.compactMap(\.displayLabel).joined(separator: " · ")
            return settings.t("\(summary)（并列 \(items.count) 项）", "\(summary) (\(items.count) items)")
        }()

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Label(groupHeaderText, systemImage: "square.grid.2x2")
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, outerPad + 2)
            .padding(.top, 7)

            let rowsGrid = VStack(alignment: .center, spacing: cellGap) {
                ForEach(Array(rows.enumerated()), id: \.offset) { rIdx, rowIndices in
                    let imgH = finalRowImgHeights[rIdx]
                    HStack(alignment: .top, spacing: cellGap) {
                        ForEach(rowIndices, id: \.self) { itemIdx in
                            let item = items[itemIdx]
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 4) {
                                    Image(systemName: iconName(for: item.targetKind))
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                    Text(itemTitle(item, compact: true))
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .frame(height: cellHeaderH)
                                .padding(.horizontal, 6)

                                Image(nsImage: item.previewImage)
                                    .resizable()
                                    .interpolation(.high)
                                    .antialiased(true)
                                    .aspectRatio(contentMode: .fit)
                                    .frame(width: baseCellW - 8, height: imgH)
                                    .frame(maxWidth: .infinity)
                                    .background(Color.white)
                                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                                    .padding(.horizontal, 4)
                                    .padding(.bottom, 4)
                            }
                            .frame(width: baseCellW)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.primary.opacity(0.045))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.7)
                            )
                        }
                    }
                }
            }

            if totalRowsContentH > maxContentH + 2 {
                ScrollView(.vertical, showsIndicators: true) {
                    rowsGrid
                }
                .frame(width: gridW, height: visibleContentH)
                .padding(.horizontal, outerPad)
                .padding(.bottom, 6)
            } else {
                rowsGrid
                    .frame(width: gridW, height: visibleContentH)
                    .padding(.horizontal, outerPad)
                    .padding(.bottom, 6)
            }
        }
        .frame(width: cardW, height: cardH)
        .vellumGlassRounded(VellumPalette.Radius.medium, interactive: false)
        .shadow(color: .black.opacity(0.26), radius: 18, y: 7)
        .position(x: pos.x, y: pos.y)
    }
}
