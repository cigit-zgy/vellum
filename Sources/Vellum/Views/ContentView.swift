import AppKit
import SwiftUI
import UniformTypeIdentifiers
import VellumCore

public struct ContentView: View {
    @ObservedObject public var workspace: WorkspaceController
    public var isActiveTab: Bool = true
    @Environment(\.colorScheme) private var colorScheme

    public init(workspace: WorkspaceController, isActiveTab: Bool = true) {
        self.workspace = workspace
        self.isActiveTab = isActiveTab
    }

    private var focusedState: ReaderState { workspace.focusedState }

    static let previewContactSheetCurve = Animation.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.34)
    static let topChromeSlideCurve = Animation.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.28)

    public var body: some View {
        GeometryReader { geometry in
            let availableWidth = geometry.size.width - (workspace.isSplitViewActive ? 560 : 480)
            let chromeHeight = workspace.isPureFullScreen ? 0 : ReaderTopBar.height
            HStack(spacing: 0) {
                if workspace.showSidebar && !workspace.isPureFullScreen {
                    SidebarView(state: focusedState, topContentInset: chromeHeight, isActiveTab: isActiveTab)
                        .id(focusedState.windowID)
                        .frame(width: ReaderSidebarMetrics.width(for: workspace.sidebarWidth, availableWidth: availableWidth))
                }
                readerBody(chromeHeight: chromeHeight)
                    .background(VellumPalette.canvasBackground(colorScheme))
            }
        }
    }

    private func makePane(
        state: ReaderState,
        pane: WorkspacePane,
        chromeHeight: CGFloat,
        chromeVisible: Bool,
        isSplit: Bool
    ) -> some View {
        ReaderPaneView(
            state: state,
            isPureFullScreen: workspace.isPureFullScreen,
            topChromeHeight: chromeHeight,
            isTopChromeVisible: chromeVisible,
            isActiveTab: isActiveTab,
            isFocusedPane: !isSplit || workspace.activePane == pane,
            onActivatePane: { workspace.activePane = pane },
            onOpenFilePanel: {
                if pane == .right {
                    workspace.promptOpenFileInSplitView()
                } else {
                    WindowRouter.shared.promptOpenFiles()
                }
            },
            onCloseContactSheet: {
                if isSplit {
                    workspace.setContactSheetVisible(false, for: state)
                } else {
                    withAnimation(Self.previewContactSheetCurve) {
                        workspace.setContactSheetVisible(false, for: state)
                    }
                }
            },
            onClosePane: isSplit ? { workspace.closePane(pane) } : nil,
            onScrollChromeHiddenChanged: { workspace.setTopChromeHidden($0) }
        )
        .id(state.windowID)
    }

    private func readerBody(chromeHeight: CGFloat) -> some View {
        let chromeVisible = !workspace.isPureFullScreen && !workspace.isTopChromeHidden
        return ZStack(alignment: .top) {
            VStack(spacing: 0) {
                if let rightState = workspace.splitState {
                    HSplitView {
                        makePane(state: workspace.primaryState, pane: .left, chromeHeight: chromeHeight, chromeVisible: chromeVisible, isSplit: true)
                            .frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity)
                        makePane(state: rightState, pane: .right, chromeHeight: chromeHeight, chromeVisible: chromeVisible, isSplit: true)
                            .overlay {
                                if workspace.isVisualDiffEnabled, let diffImg = workspace.visualDiffOverlayImage {
                                    Image(nsImage: diffImg)
                                        .resizable()
                                        .aspectRatio(contentMode: .fit)
                                        .opacity(0.75)
                                        .allowsHitTesting(false)
                                }
                            }
                            .frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    makePane(state: workspace.primaryState, pane: .left, chromeHeight: chromeHeight, chromeVisible: chromeVisible, isSplit: false)
                }
            }

            if workspace.isSplitViewActive && workspace.isVisualDiffEnabled && !workspace.isPureFullScreen {
                visualDiffPill
                    .padding(.top, (chromeVisible ? chromeHeight : 0) + 10)
                    .zIndex(45)
            }

            if workspace.isPureFullScreen && workspace.showFullScreenHoverBar && focusedState.document != nil {
                PureFullScreenTopBar(state: focusedState, onExitFullScreen: { workspace.togglePureFullScreen() })
                    .padding(.top, 14)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(50)
            }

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
        .sheet(isPresented: $workspace.showCompressionSheet) {
            CompressionSheetView(workspace: workspace)
        }
    }

    private var visualDiffPill: some View {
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
        let readerMidX = sidebarWidth + max(1, windowSize.width - sidebarWidth) * 0.5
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

struct HorizontalPaperclipShape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 24.0
        let sy = rect.height / 10.0
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy)
        }
        var p = Path()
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

struct TabSplitDropOverlay: View {
    @ObservedObject var workspace: WorkspaceController
    @ObservedObject var splitDrag: TabSplitDragController
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        GeometryReader { geo in
            let sidebarW: CGFloat = (workspace.showSidebar && !workspace.isPureFullScreen)
                ? ReaderSidebarMetrics.width(for: workspace.sidebarWidth, availableWidth: max(0, geo.size.width - 480))
                : 0
            let zone = ViewportOverlayGeometry.splitDropZoneRect(
                windowSize: geo.size,
                sidebarWidth: sidebarW,
                topInset: workspace.isPureFullScreen ? 0 : ReaderTopBar.height,
                isLeftSide: splitDrag.targetSide == .left
            )

            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(VellumPalette.accentColor.opacity(0.11)))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(VellumPalette.accentColor.opacity(0.65), lineWidth: 2))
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
                            if !splitDrag.draggedTitle.isEmpty {
                                Text(splitDrag.draggedTitle)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .frame(maxWidth: max(120, zone.width - 48))
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 14)
                        .vellumGlassRounded(14, interactive: false)
                    }
                    .frame(width: zone.width, height: zone.height)
                    .position(x: zone.midX, y: zone.midY)
                    .shadow(color: VellumPalette.accentColor.opacity(0.18), radius: 18, y: 6)
                    .animation(.spring(response: 0.24, dampingFraction: 0.84), value: splitDrag.targetSide)

                HStack(spacing: 7) {
                    HorizontalPaperclipShape()
                        .stroke(VellumPalette.onAccentColor, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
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

/// Explicit state machine for horizontal tab reordering and intra-pair Split-View swapping.
private struct TabBarDragState {
    var baseFrames: [Int: CGRect] = [:]
    var draggedIndex: Int?
    var draggedID: UUID?
    var translationX: CGFloat = 0
    var dropSlot: Int?
    var pairSwapTabID: UUID?
    var pairSwapPane: WorkspacePane?
    var pairSwapTranslationX: CGFloat = 0
    var pairSwapWillSwap: Bool = false

    var isActive: Bool { draggedID != nil || pairSwapTabID != nil }
}

struct ReaderTopBar: View {
    static let height: CGFloat = 38
    private static let tabSpacing: CGFloat = 5

    @ObservedObject var tabs: ReaderWindowTabs
    @ObservedObject var workspace: WorkspaceController
    @ObservedObject var splitDrag: TabSplitDragController
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.colorScheme) private var colorScheme

    @State private var tabFrames: [Int: CGRect] = [:]
    @State private var tabStripFrameInWindow: CGRect = .zero
    @State private var isOpenButtonHovered = false
    @State private var drag = TabBarDragState()
    @State private var settlingTabID: UUID?
    @State private var settlingOffsetX: CGFloat = 0
    @State private var settleGeneration: Int = 0

    private let tabStripCoordSpace = "vellumTabStripSpace"
    private var focusedState: ReaderState { workspace.focusedState }

    var body: some View {
        let liveOffsets: [Int: CGFloat] = {
            guard !splitDrag.isActive, let dragIdx = drag.draggedIndex, let slot = drag.dropSlot else { return [:] }
            return TabDragReflow.liveOffsets(
                count: tabs.tabs.count,
                movingIndex: dragIdx,
                to: slot,
                baseFrames: drag.baseFrames,
                spacing: Self.tabSpacing
            )
        }()

        HStack(spacing: 6) {
            WindowDragHandle().frame(width: 74)
            sidebarMenu
                .menuStyle(.borderlessButton)
                .fixedSize()
                .padding(.horizontal, 7)
                .frame(height: 26)
                .vellumGlassControl(in: Capsule())

            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    ZStack(alignment: .leading) {
                        if !splitDrag.isActive,
                           let dragIdx = drag.draggedIndex,
                           let slot = drag.dropSlot,
                           let gapRect = TabDragReflow.landingGapRect(
                               count: tabs.tabs.count,
                               movingIndex: dragIdx,
                               to: slot,
                               baseFrames: drag.baseFrames,
                               spacing: Self.tabSpacing
                           ) {
                            Capsule()
                                .fill(VellumPalette.accentColor.opacity(0.09))
                                .overlay(Capsule().strokeBorder(VellumPalette.accentColor.opacity(0.45), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
                                .frame(width: max(40, gapRect.width - 4), height: max(20, gapRect.height - 4))
                                .offset(x: gapRect.minX + 2)
                                .animation(.spring(response: 0.25, dampingFraction: 0.85), value: slot)
                                .allowsHitTesting(false)
                                .zIndex(5)
                        }

                        HStack(spacing: Self.tabSpacing) {
                            ForEach(Array(tabs.tabs.enumerated()), id: \.element.tabID) { idx, tab in
                                tabCell(idx: idx, tab: tab, liveOffset: liveOffsets[idx] ?? 0)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .coordinateSpace(name: tabStripCoordSpace)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(ReaderWindowCoords.space)) } action: { tabStripFrameInWindow = $0 }
                }
                .scrollIndicators(.hidden)
                .onChange(of: tabs.active.tabID) { _, id in proxy.scrollTo(id, anchor: .trailing) }
                .onChange(of: tabs.tabs.map(\.tabID)) { _, ids in
                    tabFrames = tabFrames.filter { $0.key < ids.count }
                    if let d = drag.draggedID, !ids.contains(d) { cancelTabDrag() }
                    if let s = drag.pairSwapTabID, !ids.contains(s) { cancelTabDrag() }
                }
                .layoutPriority(1)
            }
            if workspace.isSplitViewActive {
                splitViewMenu
            }
            openFileButton
            WindowDragHandle().frame(width: 18)
        }
        .frame(height: Self.height)
    }

    private var openFileButton: some View {
        let title = settings.t("打开文件…", "Open File…")
        return Button {
            WindowRouter.shared.promptOpenFiles(from: workspace)
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isOpenButtonHovered ? Color.primary : Color.secondary)
                .frame(width: 30, height: 25)
                .background {
                    if isOpenButtonHovered {
                        RoundedRectangle(cornerRadius: 8).fill(VellumPalette.selectionFill(colorScheme))
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { isOpenButtonHovered = $0 }
        .accessibilityLabel(title)
        .help("\(title) (⌘O)")
    }

    private var splitViewMenu: some View {
        let title = settings.t("分屏视图选项", "Split View Options")
        return Menu {
            Button(settings.t("交换左右视图", "Swap Left & Right")) { workspace.swapSplitPanes() }
            if workspace.hasDistinctComparison {
                Button(settings.t("拆分为两个标签页", "Separate into Two Tabs")) {
                    tabs.separateSplitViewIntoTabs(workspace)
                }
            }
            Divider()
            Button(settings.t("关闭分屏", "Close Split View")) { workspace.closeSplitView() }
        } label: {
            Image(systemName: "rectangle.split.2x1")
                .font(.system(size: 13, weight: .medium))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .frame(width: 30, height: 25)
        .accessibilityLabel(title)
        .help(title)
    }

    private func tabCell(idx: Int, tab: WorkspaceController, liveOffset: CGFloat) -> some View {
        let isBeingDragged = (drag.draggedID == tab.tabID)
        let isDetached = isBeingDragged && splitDrag.isActive
        let isSettling = (settlingTabID == tab.tabID)
        let xOffset: CGFloat = isDetached ? 0 : (isBeingDragged ? drag.translationX : (isSettling ? settlingOffsetX : liveOffset))

        return ReaderTabButton(
            tab: tab,
            tabs: tabs,
            dragCoordSpace: ReaderWindowCoords.space,
            pairSwapSourcePane: drag.pairSwapTabID == tab.tabID ? drag.pairSwapPane : nil,
            pairSwapTranslationX: drag.pairSwapTabID == tab.tabID ? drag.pairSwapTranslationX : 0,
            pairSwapWillSwap: drag.pairSwapTabID == tab.tabID ? drag.pairSwapWillSwap : false,
            onDragChanged: { handleTabDragChanged(index: idx, tab: tab, target: $0, value: $1) },
            onDragEnded: { handleTabDragEnded(index: idx, tab: tab, target: $0, value: $1) }
        )
        .id(tab.tabID)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(tabStripCoordSpace)) } action: { frame in
            if !drag.isActive { tabFrames[idx] = frame }
        }
        .opacity(isDetached ? 0.28 : 1.0)
        .scaleEffect(isBeingDragged && !isDetached ? 1.03 : 1.0)
        .shadow(color: (isBeingDragged && !isDetached) ? .black.opacity(0.24) : .clear, radius: (isBeingDragged && !isDetached) ? 10 : 0, y: 4)
        .offset(x: xOffset)
        .zIndex(isBeingDragged ? 30 : (isSettling ? 20 : 10))
        .animation(isBeingDragged ? nil : (drag.isActive ? .spring(response: 0.25, dampingFraction: 0.85) : nil), value: drag.dropSlot)
        .animation(.spring(response: 0.22, dampingFraction: 0.84), value: isBeingDragged)
        .animation(.easeOut(duration: 0.14), value: isDetached)
    }

    private func splitPartner(for tab: WorkspaceController) -> WorkspaceController? {
        guard !tab.isSplitViewActive, tab.primaryState.document != nil else { return nil }
        let candidate: WorkspaceController? = (tab !== tabs.active)
            ? tabs.active
            : (tabs.tabs.count == 2 ? tabs.tabs.first { $0 !== tab } : nil)
        guard let partner = candidate, !partner.isSplitViewActive, partner.primaryState.document != nil else { return nil }
        return partner
    }

    private func clearSettleAnimation() {
        settleGeneration += 1
        settlingTabID = nil
        settlingOffsetX = 0
    }

    private func handleTabDragChanged(index: Int, tab: WorkspaceController, target: ReaderTabTapTarget, value: DragGesture.Value) {
        if drag.pairSwapTabID == tab.tabID, let pane = drag.pairSwapPane {
            let pairW = drag.baseFrames[index]?.width ?? tabFrames[index]?.width ?? 380
            let eval = TabDragReflow.evaluatePairSwap(
                isLeftPane: pane == .left,
                translationX: value.translation.width,
                pairWidth: pairW,
                currentlySwapped: drag.pairSwapWillSwap,
                tabCount: tabs.tabs.count
            )
            if eval.handoffToWholeTabDrag {
                drag = TabBarDragState(
                    baseFrames: drag.baseFrames,
                    draggedIndex: index,
                    draggedID: tab.tabID,
                    dropSlot: index
                )
            } else {
                drag.pairSwapTranslationX = value.translation.width
                if drag.pairSwapWillSwap != eval.willSwap {
                    drag.pairSwapWillSwap = eval.willSwap
                }
                return
            }
        }

        if !drag.isActive {
            guard hypot(value.translation.width, value.translation.height) >= 6 else { return }
            if tab.hasDistinctComparison, case let .pane(pane) = target {
                let inward = (pane == .left && value.translation.width > 0) || (pane == .right && value.translation.width < 0)
                if tabs.tabs.count == 1 || inward {
                    clearSettleAnimation()
                    drag = TabBarDragState(
                        baseFrames: tabFrames,
                        pairSwapTabID: tab.tabID,
                        pairSwapPane: pane,
                        pairSwapTranslationX: value.translation.width
                    )
                    WindowRouter.shared.draggingTabID = tab.tabID
                    return
                }
            }
            guard tabs.tabs.count > 1, tabFrames[index] != nil else { return }
            clearSettleAnimation()
            drag = TabBarDragState(
                baseFrames: tabFrames,
                draggedIndex: index,
                draggedID: tab.tabID,
                dropSlot: index
            )
            WindowRouter.shared.draggingTabID = tab.tabID
        }
        guard drag.draggedID == tab.tabID, let dragIdx = drag.draggedIndex, let baseRect = drag.baseFrames[dragIdx] else { return }

        if splitPartner(for: tab) != nil && value.translation.height >= (splitDrag.isActive ? 26 : 36) {
            if drag.dropSlot != nil { drag.dropSlot = nil }
            let sidebarW: CGFloat = (workspace.showSidebar && !workspace.isPureFullScreen)
                ? ReaderSidebarMetrics.width(for: workspace.sidebarWidth, availableWidth: max(0, splitDrag.windowSize.width - 480))
                : 0
            splitDrag.update(title: tab.tabTitle(for: .left), pointer: value.location, sidebarWidth: sidebarW)
            return
        }
        if splitDrag.isActive { splitDrag.reset() }

        let maxRight = (drag.baseFrames.values.map(\.maxX).max() ?? baseRect.maxX) + 12
        drag.translationX = min(max(value.translation.width, -baseRect.minX), max(0, maxRight - baseRect.maxX))
        let pointerInStripX = value.location.x - tabStripFrameInWindow.minX
        if let slot = TabDragReflow.horizontalSlot(atX: pointerInStripX, frames: drag.baseFrames, count: tabs.tabs.count),
           drag.dropSlot != slot {
            drag.dropSlot = slot
        }
    }

    private func handleTabDragEnded(index: Int, tab: WorkspaceController, target: ReaderTabTapTarget, value: DragGesture.Value) {
        if drag.pairSwapTabID == tab.tabID {
            if drag.pairSwapWillSwap {
                var noAnim = Transaction()
                noAnim.disablesAnimations = true
                withTransaction(noAnim) {
                    cancelTabDrag()
                    tab.swapSplitPanes()
                }
            } else {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                    drag.pairSwapTranslationX = 0
                    drag.pairSwapWillSwap = false
                }
                cancelTabDrag()
            }
            return
        }

        if drag.draggedID == tab.tabID, let dragIdx = drag.draggedIndex {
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
            let slot = TabDragReflow.horizontalSlot(
                atX: value.location.x - tabStripFrameInWindow.minX,
                frames: drag.baseFrames,
                count: tabs.tabs.count
            ) ?? drag.dropSlot ?? dragIdx
            let baseMinX = drag.baseFrames[dragIdx]?.minX ?? 0
            let targetMinX = TabDragReflow.landingGapRect(
                count: tabs.tabs.count,
                movingIndex: dragIdx,
                to: slot,
                baseFrames: drag.baseFrames,
                spacing: Self.tabSpacing
            )?.minX ?? baseMinX
            let residualX = (baseMinX + drag.translationX) - targetMinX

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
        drag = TabBarDragState()
        WindowRouter.shared.draggingTabID = nil
    }

    private var sidebarMenu: some View {
        Menu {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) { workspace.setSidebarMode(visible: false) }
            } label: {
                Text(settings.t("隐藏边栏", "Hide Sidebar"))
            }
            Divider()
            ForEach([SidebarTab.thumbnails, .outline, .annotations, .bookmarks]) { sidebarModeButton($0) }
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
            withAnimation(.easeInOut(duration: 0.18)) { workspace.setSidebarMode(visible: true, tab: tab) }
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
    @State private var hoveredPaperclip = false
    @State private var leftSegmentWidth: CGFloat = 180
    @State private var rightSegmentWidth: CGFloat = 180

    private var isActive: Bool { tabs.active === tab }
    private var hasPair: Bool { tab.hasDistinctComparison }
    private var isSwappingPair: Bool { pairSwapSourcePane != nil }

    var body: some View {
        let leftOffset: CGFloat = {
            guard hasPair, let src = pairSwapSourcePane else { return 0 }
            return src == .left
                ? min(max(pairSwapTranslationX, -12), rightSegmentWidth + Self.pairSpacing + 12)
                : (pairSwapWillSwap ? (rightSegmentWidth + Self.pairSpacing) : 0)
        }()
        let rightOffset: CGFloat = {
            guard hasPair, let src = pairSwapSourcePane else { return 0 }
            return src == .right
                ? min(max(pairSwapTranslationX, -(leftSegmentWidth + Self.pairSpacing + 12)), 12)
                : (pairSwapWillSwap ? -(leftSegmentWidth + Self.pairSpacing) : 0)
        }()

        HStack(spacing: hasPair ? Self.pairSpacing : 0) {
            styledSegment(.left, state: tab.primaryState, offset: leftOffset) { leftSegmentWidth = $0 }
            if hasPair, let right = tab.splitState {
                styledSegment(.right, state: right, offset: rightOffset) { rightSegmentWidth = $0 }
            }
        }
        .overlay(alignment: .leading) {
            if hasPair {
                horizontalStitchPaperclip
                    .offset(x: leftSegmentWidth + Self.pairSpacing * 0.5 - 13)
                    .opacity(isSwappingPair ? 0.30 : 1.0)
                    .animation(.easeOut(duration: 0.14), value: isSwappingPair)
                    .zIndex(25)
            }
        }
        .padding(2)
        .background {
            if hasPair {
                Capsule().fill(VellumPalette.selectionFill(colorScheme).opacity(settings.enableLiquidGlass ? 0.45 : 1.0))
            }
        }
    }

    private func styledSegment(_ pane: WorkspacePane, state: ReaderState, offset: CGFloat, onWidth: @escaping (CGFloat) -> Void) -> some View {
        let isLifted = (pairSwapSourcePane == pane)
        return tabSegment(pane, state: state)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }, action: onWidth)
            .scaleEffect(isLifted ? 1.03 : 1.0)
            .shadow(color: isLifted ? .black.opacity(0.24) : .clear, radius: isLifted ? 8 : 0, y: 3)
            .offset(x: offset)
            .zIndex(isLifted ? 30 : 10)
            .animation(isLifted ? nil : (isSwappingPair ? .spring(response: 0.25, dampingFraction: 0.85) : nil), value: pairSwapWillSwap)
    }

    private var horizontalStitchPaperclip: some View {
        let metallic = LinearGradient(
            colors: colorScheme == .dark ? [Color.white.opacity(0.98), Color.white.opacity(0.76)] : [Color.white.opacity(0.98), Color(white: 0.80)],
            startPoint: .top,
            endPoint: .bottom
        )
        return ZStack {
            if hoveredPaperclip {
                Capsule()
                    .fill(VellumPalette.floatingSurface(colorScheme).opacity(0.86))
                    .frame(width: 26, height: 15)
                    .shadow(color: .black.opacity(0.16), radius: 3, y: 1)
            }
            HorizontalPaperclipShape()
                .stroke(Color.black.opacity(colorScheme == .dark ? 0.62 : 0.40), style: StrokeStyle(lineWidth: 3.0, lineCap: .round, lineJoin: .round))
                .frame(width: 22, height: 9.5)
                .offset(y: 0.5)
            HorizontalPaperclipShape()
                .stroke(hoveredPaperclip ? AnyShapeStyle(VellumPalette.accentColor) : AnyShapeStyle(metallic), style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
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
            .onChanged { onDragChanged(target, $0) }
            .onEnded { onDragEnded(target, $0) }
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
            .foregroundStyle(selected ? VellumPalette.onAccentColor : .secondary)
            .opacity(selected || hoveredPane == pane ? 1 : 0)
            .accessibilityLabel(settings.t("关闭标签页", "Close Tab"))
        }
        .padding(.trailing, (hasPair && pane == .left) ? 7 : 0)
        .foregroundStyle(selected ? VellumPalette.onAccentColor : .primary)
        .frame(minWidth: 102, idealWidth: 200, maxWidth: 238)
        .modifier(ReaderTabPillSurface(selected: selected, hovered: hoveredPane == pane, enableLiquidGlass: settings.enableLiquidGlass))
        .onHover { inside in
            if inside {
                hoveredPane = pane
            } else if hoveredPane == pane {
                hoveredPane = nil
            }
        }
        .contextMenu { tabMenu(pane, state: state) }
    }

    private func focusSegment(_ pane: WorkspacePane) {
        tabs.select(tab)
        if hasPair { tab.activePane = pane }
    }

    @ViewBuilder
    private func tabMenu(_ pane: WorkspacePane, state: ReaderState) -> some View {
        Button(settings.t("在访达中显示", "Show File in Finder")) { tab.showFileInFinder(state.fileURL) }
            .disabled(state.fileURL == nil)
        Button(settings.t("导出…", "Export…")) {
            focusSegment(pane)
            state.exportDocument()
        }
        .disabled(state.document == nil)
        Button(settings.t("缩图清单", "Contact Sheet")) {
            focusSegment(pane)
            tab.toggleContactSheet()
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
        Divider()
        Button(settings.t("关闭标签页", "Close Tab")) { WindowRouter.shared.closeTab(tab, pane: pane) }
    }
}

private struct ReaderTabPillSurface: ViewModifier {
    let selected: Bool
    let hovered: Bool
    let enableLiquidGlass: Bool
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        if enableLiquidGlass, #available(macOS 26.0, *) {
            if selected {
                content.glassEffect(.regular.tint(VellumPalette.accentColor.opacity(0.86)).interactive(), in: Capsule())
            } else {
                content.glassEffect((hovered ? Glass.regular : Glass.clear).interactive(), in: Capsule())
            }
        } else {
            content.background {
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
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }
}

// MARK: - Reusable Single Reader Pane

private struct ContactSheetTransitionState {
    var mounted: Bool = false
    var isAnimating: Bool = false
    var gridProgress: CGFloat = 0
    var anchor: UnitPoint = .center
    var heroPageIndex: Int?
    var heroImage: NSImage?
    var heroRect: CGRect = .zero
    var heroCornerRadius: CGFloat = 0
    var heroShadowOpacity: Double = 0.12
    var pendingCloseTargetIndex: Int?
    var generation: Int = 0
}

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
    @State private var paneSize: CGSize = .zero
    @State private var contactSheetCardFrames: [Int: CGRect] = [:]
    @State private var transition = ContactSheetTransitionState()

    private let paneCoordSpace = "vellumReaderPaneSpace"

    var body: some View {
        let topBannerOffset = (isTopChromeVisible ? topChromeHeight : 0) + 12
        GeometryReader { geo in
            ZStack(alignment: .top) {
                if state.document != nil {
                    let readerHidden = transition.mounted && (transition.gridProgress > 0.02 || transition.heroPageIndex != nil)
                    VellumPDFView(
                        state: state,
                        isPureFullScreen: isPureFullScreen,
                        topContentInset: topChromeHeight,
                        isActiveTab: isActiveTab,
                        onActivate: isFocusedPane ? nil : onActivatePane,
                        onScrollChromeHiddenChanged: onScrollChromeHiddenChanged
                    )
                    .ignoresSafeArea(isPureFullScreen ? .all : .container, edges: isPureFullScreen ? .all : .bottom)
                    .opacity(readerHidden ? Double(max(0, 1 - transition.gridProgress * 2.4)) : 1)
                    .allowsHitTesting(!state.showPageThumbnails && !transition.mounted)

                    if transition.mounted {
                        PageThumbnailsView(
                            state: state,
                            onCloseContactSheet: { targetIdx in
                                transition.pendingCloseTargetIndex = targetIdx
                                onCloseContactSheet()
                            },
                            paneCoordSpaceName: paneCoordSpace,
                            onCardFrameChanged: { contactSheetCardFrames[$0] = $1 },
                            hiddenHeroIndex: transition.heroPageIndex,
                            deferThumbnailRendering: transition.isAnimating
                        )
                        .padding(.top, topChromeHeight)
                        .compositingGroup()
                        .scaleEffect(1.0 + (1.0 - transition.gridProgress) * 0.24, anchor: transition.anchor)
                        .opacity(Double(transition.gridProgress))
                        .allowsHitTesting(state.showPageThumbnails)
                        .zIndex(18)
                    }

                    if let heroImage = transition.heroImage,
                       transition.heroPageIndex != nil,
                       transition.heroRect.width > 1,
                       transition.heroRect.height > 1 {
                        Image(nsImage: heroImage)
                            .resizable()
                            .scaledToFill()
                            .frame(width: transition.heroRect.width, height: transition.heroRect.height)
                            .background(Color.white)
                            .clipShape(RoundedRectangle(cornerRadius: transition.heroCornerRadius, style: .continuous))
                            .shadow(color: .black.opacity(transition.heroShadowOpacity), radius: 14, y: 4)
                            .position(x: transition.heroRect.midX, y: transition.heroRect.midY)
                            .allowsHitTesting(false)
                            .zIndex(19)
                    }
                } else if state.hasLoadedContent {
                    ScientificAssetView(state: state)
                        .padding(.top, isPureFullScreen ? 0 : topChromeHeight)
                } else {
                    welcomeDropZone
                }

                if let peek = state.hoverPeek, !peek.items.isEmpty, state.document != nil, !state.showPageThumbnails {
                    HoverPeekOverlayCard(peek: peek, paneSize: geo.size, topChromeHeight: topChromeHeight)
                        .allowsHitTesting(false)
                        .zIndex(34)
                }

                if state.forwardSyncPulseToken > 0, let syncText = state.forwardSyncLabel {
                    ForwardSyncPulseBanner(token: state.forwardSyncPulseToken, label: syncText)
                        .padding(.top, topBannerOffset + 2)
                        .allowsHitTesting(false)
                        .zIndex(36)
                }

                if let selCtx = state.selectionPopover, state.document != nil, !state.showPageThumbnails {
                    SelectionAnnotationBubble(state: state, context: selCtx, containerSize: geo.size)
                        .transition(.scale(scale: 0.94).combined(with: .opacity))
                        .zIndex(30)
                }

                if let editCtx = state.editingAnnotation, state.document != nil, !state.showPageThumbnails {
                    EditAnnotationBubble(state: state, context: editCtx, containerSize: geo.size)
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
                    .padding(.top, topBannerOffset)
                    .animation(ContentView.topChromeSlideCurve, value: isTopChromeVisible)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(25)
                }

                if state.showSearchBar && state.document != nil {
                    findBar
                        .padding(.top, topBannerOffset)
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
            .onChange(of: state.showPageThumbnails) { _, shown in animateContactSheet(opening: shown, paneSize: geo.size) }
            .onAppear {
                paneSize = geo.size
                if state.showPageThumbnails {
                    transition.mounted = true
                    transition.gridProgress = 1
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
                    .padding(.top, topBannerOffset - 2)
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
            if !isFocusedPane { onActivatePane() }
        })
        .onChange(of: state.showSearchBar) { _, shown in
            if shown {
                onScrollChromeHiddenChanged?(false)
                searchFieldFocused = true
            }
        }
        .onChange(of: state.searchFocusToken) { _, _ in searchFieldFocused = true }
        .onDrop(of: [.fileURL], isTargeted: nil) { handleDrop($0) }
    }

    private var findBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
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
                    .foregroundStyle(state.searchExactMatch ? VellumPalette.onAccentColor : .secondary)
                    .background(state.searchExactMatch ? VellumPalette.accentColor : Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
            .buttonStyle(.plain)
            .help(settings.t("精确匹配（区分大小写且全词匹配）", "Exact Match (case-sensitive, whole word)"))

            if !state.searchHits.isEmpty {
                Text("\(state.activeSearchIndex + 1) / \(state.searchHits.count)")
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Button { state.previousSearchHit() } label: { Image(systemName: "chevron.up") }.buttonStyle(.plain)
                Button { state.nextSearchHit() } label: { Image(systemName: "chevron.down") }.buttonStyle(.plain)
            } else if state.hasSearchedCurrentQuery && !state.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("0 / 0")
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { state.showSearchBar = false }
                state.pdfView?.highlightedSelections = nil
            } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .vellumGlassRounded(VellumPalette.Radius.medium, interactive: true)
    }

    private func pageAspectRatio(_ pageIndex: Int) -> CGFloat {
        if let b = state.document?.page(at: pageIndex)?.bounds(for: .cropBox), b.height > 0 {
            return b.width / b.height
        }
        return 0.72
    }

    private func readerPageRect(for pageIndex: Int, paneSize: CGSize) -> CGRect {
        if let pdfView = state.pdfView,
           let doc = pdfView.document,
           pageIndex >= 0,
           pageIndex < doc.pageCount,
           let page = doc.page(at: pageIndex) {
            let r = pdfView.convert(page.bounds(for: pdfView.displayBox), from: page)
            let swiftRect = CGRect(x: r.minX, y: pdfView.bounds.height - r.maxY, width: r.width, height: r.height)
            if swiftRect.width > 40,
               swiftRect.height > 40,
               swiftRect.intersects(CGRect(origin: .zero, size: paneSize).insetBy(dx: -120, dy: -120)) {
                return swiftRect
            }
        }
        return ViewportOverlayGeometry.centeredAspectFitRect(
            aspectRatio: pageAspectRatio(pageIndex),
            maxWidth: max(120, paneSize.width - 40),
            maxHeight: max(120, paneSize.height - 40),
            in: paneSize
        )
    }

    private func fallbackCardRect(for pageIndex: Int, paneSize: CGSize) -> CGRect {
        ViewportOverlayGeometry.centeredAspectFitRect(
            aspectRatio: pageAspectRatio(pageIndex),
            maxWidth: 164,
            maxHeight: 164 * 1.42,
            in: paneSize
        )
    }

    private func renderHeroSnapshot(for pageIndex: Int) -> NSImage? {
        guard let doc = state.document, pageIndex >= 0, pageIndex < doc.pageCount, let page = doc.page(at: pageIndex) else { return nil }
        return ThumbnailImageCache.shared.anyCachedThumbnail(
            docID: ThumbnailImageCache.docKey(doc),
            mutationToken: state.pageMutationToken,
            index: pageIndex,
            rotation: page.rotation
        ) ?? page.thumbnail(of: CGSize(width: 280, height: 392), for: .cropBox)
    }

    private func animateContactSheet(opening: Bool, paneSize size: CGSize) {
        let nextGen = transition.generation + 1
        let idx = max(0, min(max(0, state.pageCount - 1), (opening ? nil : transition.pendingCloseTargetIndex) ?? state.currentPageIndex))
        if !opening {
            transition.pendingCloseTargetIndex = nil
        }

        transition.generation = nextGen
        transition.isAnimating = true
        transition.heroPageIndex = idx
        transition.heroImage = renderHeroSnapshot(for: idx)
        transition.mounted = true

        if opening {
            transition.heroRect = readerPageRect(for: idx, paneSize: size)
            transition.heroCornerRadius = 0
            transition.heroShadowOpacity = 0.14
            transition.gridProgress = 0
            DispatchQueue.main.async {
                guard transition.generation == nextGen, state.showPageThumbnails else { return }
                let liveSize = paneSize.width > 1 ? paneSize : size
                let dstRect = contactSheetCardFrames[idx] ?? fallbackCardRect(for: idx, paneSize: liveSize)
                let anchorPt = ViewportOverlayGeometry.clampedUnitAnchor(for: dstRect, in: liveSize)
                transition.anchor = UnitPoint(x: anchorPt.x, y: anchorPt.y)
                withAnimation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.34)) {
                    transition.heroRect = dstRect
                    transition.heroCornerRadius = VellumPalette.Radius.small
                    transition.heroShadowOpacity = 0.24
                    transition.gridProgress = 1
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.36) {
                    guard transition.generation == nextGen else { return }
                    transition.heroPageIndex = nil
                    transition.heroImage = nil
                    transition.isAnimating = false
                }
            }
        } else {
            let cardRect = contactSheetCardFrames[idx] ?? fallbackCardRect(for: idx, paneSize: size)
            let anchorPt = ViewportOverlayGeometry.clampedUnitAnchor(for: cardRect, in: size)
            transition.anchor = UnitPoint(x: anchorPt.x, y: anchorPt.y)
            transition.heroRect = cardRect
            transition.heroCornerRadius = VellumPalette.Radius.small
            transition.heroShadowOpacity = 0.24
            withAnimation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.30)) {
                transition.heroRect = readerPageRect(for: idx, paneSize: size)
                transition.heroCornerRadius = 0
                transition.heroShadowOpacity = 0.08
                transition.gridProgress = 0
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) {
                guard transition.generation == nextGen, !state.showPageThumbnails else { return }
                transition.mounted = false
                transition.heroPageIndex = nil
                transition.heroImage = nil
                transition.isAnimating = false
            }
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
                Button(settings.t("打开文件…", "Open File…"), action: onOpenFilePanel)
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                Button(settings.t("偏好设置", "Preferences")) { openSettings() }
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
        guard providers.contains(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else { return false }
        Task { @MainActor in
            let urls = await loadOrderedSupportedURLs(from: providers)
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

// MARK: - 300 DPI Single & Multi-Row Grid Cross-Reference Hover Peek Overlay

private struct HoverPeekOverlayCard: View {
    private static let kindIcons: [HoverPeekTargetKind: String] = [
        .figure: "photo",
        .table: "tablecells",
        .equation: "function",
        .reference: "eye",
        .generic: "eye",
    ]

    let peek: HoverPeekContext
    let paneSize: CGSize
    let topChromeHeight: CGFloat
    @ObservedObject private var settings = AppSettings.shared

    private func itemTitle(_ item: HoverPeekItem, compact: Bool) -> String {
        let p = item.targetPageIndex + 1
        guard let lbl = item.displayLabel, !lbl.isEmpty else {
            return settings.t("第 \(p) 页", "Page \(p)")
        }
        return compact
            ? settings.t("\(lbl) · 第\(p)页", "\(lbl) · P.\(p)")
            : settings.t("\(lbl) · 第 \(p) 页", "\(lbl) · Page \(p)")
    }

    var body: some View {
        if peek.items.count == 1, let single = peek.items.first {
            singleCardBody(single)
        } else {
            multiGridCardBody(peek.items)
        }
    }

    private func singleCardBody(_ item: HoverPeekItem) -> some View {
        let spec = HoverPeekCardLayout.single(
            imagePixelSize: item.previewImage.size,
            targetKind: item.targetKind,
            focusRatioFromTop: item.focusRatioFromTop,
            anchor: peek.anchorPoint,
            paneSize: paneSize,
            topChromeHeight: topChromeHeight
        )
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Label(itemTitle(item, compact: false), systemImage: Self.kindIcons[item.targetKind] ?? "eye")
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
                    .frame(width: spec.imageSize.width, height: spec.imageSize.height)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                if item.targetKind.showsFocusBand {
                    Rectangle()
                        .fill(VellumPalette.accentColor.opacity(0.18))
                        .frame(width: spec.imageSize.width, height: 16)
                        .offset(y: spec.focusBandOffsetY)
                }
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 6)
        }
        .frame(width: spec.cardSize.width, height: spec.cardSize.height)
        .vellumGlassRounded(VellumPalette.Radius.medium, interactive: false)
        .shadow(color: .black.opacity(0.24), radius: 16, y: 6)
        .position(x: spec.center.x, y: spec.center.y)
    }

    private func multiGridCardBody(_ items: [HoverPeekItem]) -> some View {
        let spec = HoverPeekCardLayout.multiGrid(
            items: items.map { ($0.previewImage.size, $0.targetKind) },
            anchor: peek.anchorPoint,
            paneSize: paneSize,
            topChromeHeight: topChromeHeight
        )
        let summary = peek.groupSummaryLabel ?? items.compactMap(\.displayLabel).joined(separator: " · ")
        let headerText = settings.t("\(summary)（并列 \(items.count) 项）", "\(summary) (\(items.count) items)")

        let rowsGrid = VStack(alignment: .center, spacing: 8) {
            ForEach(Array(spec.rows.enumerated()), id: \.offset) { rIdx, rowIndices in
                HStack(alignment: .top, spacing: 8) {
                    ForEach(rowIndices, id: \.self) { itemIdx in
                        let item = items[itemIdx]
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 4) {
                                Image(systemName: Self.kindIcons[item.targetKind] ?? "eye")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                Text(itemTitle(item, compact: true))
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .frame(height: 19)
                            .padding(.horizontal, 6)

                            Image(nsImage: item.previewImage)
                                .resizable()
                                .interpolation(.high)
                                .antialiased(true)
                                .aspectRatio(contentMode: .fit)
                                .frame(width: spec.cellWidth - 8, height: spec.rowImageHeights[rIdx])
                                .frame(maxWidth: .infinity)
                                .background(Color.white)
                                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                                .padding(.horizontal, 4)
                                .padding(.bottom, 4)
                        }
                        .frame(width: spec.cellWidth)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.045)))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.7))
                    }
                }
            }
        }

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Label(headerText, systemImage: "square.grid.2x2")
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.top, 7)

            Group {
                if spec.needsVerticalScroll {
                    ScrollView(.vertical, showsIndicators: true) { rowsGrid }
                } else {
                    rowsGrid
                }
            }
            .frame(width: spec.gridWidth, height: spec.visibleContentHeight)
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
        }
        .frame(width: spec.cardSize.width, height: spec.cardSize.height)
        .vellumGlassRounded(VellumPalette.Radius.medium, interactive: false)
        .shadow(color: .black.opacity(0.26), radius: 18, y: 7)
        .position(x: spec.center.x, y: spec.center.y)
    }
}
