import AppKit
import SwiftUI
import VellumCore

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
        if targetSide != nextSide { targetSide = nextSide }
        if !isActive { isActive = true }
    }

    func reset() {
        guard isActive || !draggedTitle.isEmpty else { return }
        isActive = false
        draggedTitle = ""
    }
}

/// Horizontal trombone paperclip vector shape spanning across the seam of two paired split-view tabs.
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

/// Full-window Liquid Glass drop preview shown when dragging a tab downward to compare side-by-side.
struct TabSplitDropOverlay: View {
    @ObservedObject var workspace: WorkspaceController
    @ObservedObject var splitDrag: TabSplitDragController
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        GeometryReader { geo in
            let sidebarW: CGFloat = (workspace.showSidebar && !workspace.isPureFullScreen)
                ? ReaderSidebarMetrics.width(for: workspace.sidebarWidth, availableWidth: max(0, geo.size.width - 480))
                : 0
            let topInset: CGFloat = workspace.isPureFullScreen ? 0 : ReaderTopBar.height
            let halfW = max(120, geo.size.width - sidebarW) * 0.5
            let readerH = max(120, geo.size.height - topInset)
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

struct ReaderTopBar: View {
    static let height: CGFloat = 38
    private static let tabSpacing: CGFloat = 5

    @ObservedObject var tabs: ReaderWindowTabs
    @ObservedObject var workspace: WorkspaceController
    @ObservedObject var splitDrag: TabSplitDragController
    @ObservedObject private var settings = AppSettings.shared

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

    @State private var pairSwapTabID: UUID? = nil
    @State private var pairSwapSourcePane: WorkspacePane? = nil
    @State private var pairSwapTranslationX: CGFloat = 0
    @State private var pairSwapWillSwap: Bool = false

    private let tabStripCoordSpace = "vellumTabStripSpace"
    private var focusedState: ReaderState { workspace.focusedState }
    private var isDraggingTabs: Bool { draggedTabID != nil || pairSwapTabID != nil }

    var body: some View {
        let liveOffsets: [Int: CGFloat] = {
            guard !splitDrag.isActive, let dragIdx = draggedTabIndex, let slot = activeDropSlot else { return [:] }
            return TabDragReflow.liveOffsets(
                count: tabs.tabs.count, movingIndex: dragIdx, to: slot, baseFrames: dragBaseFrames, spacing: Self.tabSpacing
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
                        if !splitDrag.isActive, let dragIdx = draggedTabIndex, let slot = activeDropSlot,
                           let gapRect = TabDragReflow.landingGapRect(
                               count: tabs.tabs.count, movingIndex: dragIdx, to: slot, baseFrames: dragBaseFrames, spacing: Self.tabSpacing
                           ) {
                            Capsule()
                                .fill(VellumPalette.accentColor.opacity(0.09))
                                .overlay(
                                    Capsule().strokeBorder(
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
                                let xOffset: CGFloat = isDetachedToSplit ? 0
                                    : (isBeingDragged ? dragTranslationX : (isSettling ? settlingOffsetX : (liveOffsets[idx] ?? 0)))

                                ReaderTabButton(
                                    tab: tab,
                                    tabs: tabs,
                                    dragCoordSpace: ReaderWindowCoords.space,
                                    pairSwapSourcePane: pairSwapTabID == tab.tabID ? pairSwapSourcePane : nil,
                                    pairSwapTranslationX: pairSwapTabID == tab.tabID ? pairSwapTranslationX : 0,
                                    pairSwapWillSwap: pairSwapTabID == tab.tabID ? pairSwapWillSwap : false,
                                    onDragChanged: { handleTabDragChanged(index: idx, tab: tab, target: $0, value: $1) },
                                    onDragEnded: { handleTabDragEnded(index: idx, tab: tab, target: $0, value: $1) }
                                )
                                .id(tab.tabID)
                                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(tabStripCoordSpace)) } action: { frame in
                                    if !isDraggingTabs { tabFrames[idx] = frame }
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
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(ReaderWindowCoords.space)) } action: {
                        tabStripFrameInWindow = $0
                    }
                }
                .scrollIndicators(.hidden)
                .onChange(of: tabs.active.tabID) { _, id in proxy.scrollTo(id, anchor: .trailing) }
                .onChange(of: tabs.tabs.map(\.tabID)) { _, ids in
                    tabFrames = tabFrames.filter { $0.key < ids.count }
                    if let dragging = draggedTabID, !ids.contains(dragging) { cancelTabDrag() }
                    if let swapping = pairSwapTabID, !ids.contains(swapping) { cancelTabDrag() }
                }
                .layoutPriority(1)
            }

            WindowDragHandle().frame(width: 18)
        }
        .frame(height: Self.height)
    }

    private func splitPartner(for tab: WorkspaceController) -> WorkspaceController? {
        guard !tab.isSplitViewActive, tab.primaryState.document != nil else { return nil }
        let candidate: WorkspaceController? = if tab !== tabs.active {
            tabs.active
        } else if tabs.tabs.count == 2 {
            tabs.tabs.first { $0 !== tab }
        } else {
            nil
        }
        guard let partner = candidate, !partner.isSplitViewActive, partner.primaryState.document != nil else { return nil }
        return partner
    }

    private func handleTabDragChanged(index: Int, tab: WorkspaceController, target: ReaderTabTapTarget, value: DragGesture.Value) {
        let dist = hypot(value.translation.width, value.translation.height)

        if pairSwapTabID == tab.tabID, let pane = pairSwapSourcePane {
            let pairW = max(180, dragBaseFrames[index]?.width ?? tabFrames[index]?.width ?? 380)
            let dx = value.translation.width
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
                let nextSwap = pane == .left
                    ? (pairSwapWillSwap ? dx > pairW * 0.17 : dx > pairW * 0.23)
                    : (pairSwapWillSwap ? dx < -pairW * 0.17 : dx < -pairW * 0.23)
                if pairSwapWillSwap != nextSwap { pairSwapWillSwap = nextSwap }
                return
            }
        }

        if draggedTabID == nil && pairSwapTabID == nil {
            guard dist >= 6 else { return }
            if tab.hasDistinctComparison, case let .pane(pane) = target {
                let movingInward = (pane == .left && value.translation.width > 0) || (pane == .right && value.translation.width < 0)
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

        let canSplit = splitPartner(for: tab) != nil
        let splitThreshold: CGFloat = splitDrag.isActive ? 26 : 36
        if canSplit && value.translation.height >= splitThreshold {
            activeDropSlot = nil
            let sidebarW: CGFloat = (workspace.showSidebar && !workspace.isPureFullScreen)
                ? ReaderSidebarMetrics.width(for: workspace.sidebarWidth, availableWidth: max(0, splitDrag.windowSize.width - 480))
                : 0
            splitDrag.update(title: tab.tabTitle(for: .left), pointer: value.location, sidebarWidth: sidebarW)
            return
        }

        if splitDrag.isActive { splitDrag.reset() }

        let minAllowed = -baseRect.minX
        let maxRight = (dragBaseFrames.values.map(\.maxX).max() ?? baseRect.maxX) + 12
        dragTranslationX = min(max(value.translation.width, minAllowed), max(0, maxRight - baseRect.maxX))
        let pointerInStripX = value.location.x - tabStripFrameInWindow.minX
        if let slot = TabDragReflow.horizontalSlot(atX: pointerInStripX, frames: dragBaseFrames, count: tabs.tabs.count),
           activeDropSlot != slot {
            activeDropSlot = slot
        }
    }

    private func handleTabDragEnded(index: Int, tab: WorkspaceController, target: ReaderTabTapTarget, value: DragGesture.Value) {
        if pairSwapTabID == tab.tabID {
            if pairSwapWillSwap {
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
            let slot = TabDragReflow.horizontalSlot(atX: pointerInStripX, frames: dragBaseFrames, count: tabs.tabs.count)
                ?? activeDropSlot ?? dragIdx
            let baseRect = dragBaseFrames[dragIdx]
            let landingRect = TabDragReflow.landingGapRect(
                count: tabs.tabs.count, movingIndex: dragIdx, to: slot, baseFrames: dragBaseFrames, spacing: Self.tabSpacing
            )
            let residualX = ((baseRect?.minX ?? 0) + dragTranslationX) - (landingRect?.minX ?? (baseRect?.minX ?? 0))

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
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) { settlingOffsetX = 0 }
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
            Button(settings.t("隐藏边栏", "Hide Sidebar")) {
                withAnimation(.easeInOut(duration: 0.18)) { workspace.setSidebarMode(visible: false) }
            }
            Divider()
            ForEach([SidebarTab.thumbnails, .outline, .annotations, .bookmarks], id: \.self) { tab in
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
        } label: {
            Image(systemName: "sidebar.leading")
        }
        .accessibilityLabel(settings.t("边栏与视图切换", "Sidebar & View Options"))
        .help(settings.t("边栏与视图切换", "Sidebar & View Options"))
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
            pairSegment(.left, state: tab.primaryState, offset: leftOffset) { leftSegmentWidth = $0 }
            if hasPair, let right = tab.splitState {
                pairSegment(.right, state: right, offset: rightOffset) { rightSegmentWidth = $0 }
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

    private func pairSegment(
        _ pane: WorkspacePane,
        state: ReaderState,
        offset: CGFloat,
        onWidth: @escaping (CGFloat) -> Void
    ) -> some View {
        let isDraggingThis = (pairSwapSourcePane == pane)
        return tabSegment(pane, state: state)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { onWidth($0) }
            .scaleEffect(isDraggingThis ? 1.03 : 1.0)
            .shadow(color: isDraggingThis ? .black.opacity(0.24) : .clear, radius: isDraggingThis ? 8 : 0, y: isDraggingThis ? 3 : 0)
            .offset(x: offset)
            .zIndex(isDraggingThis ? 30 : 10)
            .animation(isDraggingThis ? nil : (isSwappingPair ? .spring(response: 0.25, dampingFraction: 0.85) : nil), value: pairSwapWillSwap)
    }

    private var horizontalStitchPaperclip: some View {
        ZStack {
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
                .stroke(
                    hoveredPaperclip
                        ? AnyShapeStyle(VellumPalette.accentColor)
                        : AnyShapeStyle(LinearGradient(
                            colors: colorScheme == .dark
                                ? [Color.white.opacity(0.98), Color.white.opacity(0.76)]
                                : [Color.white.opacity(0.98), Color(white: 0.80)],
                            startPoint: .top, endPoint: .bottom
                        )),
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
            .foregroundStyle(selected ? VellumPalette.onAccentColor : Color.secondary)
            .opacity(selected || hoveredPane == pane ? 1 : 0)
            .accessibilityLabel(settings.t("关闭标签页", "Close Tab"))
        }
        .padding(.trailing, (hasPair && pane == .left) ? 7 : 0)
        .foregroundStyle(selected ? VellumPalette.onAccentColor : Color.primary)
        .frame(minWidth: 102, idealWidth: 200, maxWidth: 238)
        .modifier(ReaderTabPillSurface(selected: selected, hovered: hoveredPane == pane, enableLiquidGlass: settings.enableLiquidGlass))
        .onHover { inside in
            if inside { hoveredPane = pane } else if hoveredPane == pane { hoveredPane = nil }
        }
        .contextMenu { tabMenu(pane, state: state) }
    }

    @ViewBuilder
    private func tabMenu(_ pane: WorkspacePane, state: ReaderState) -> some View {
        Button(settings.t("在访达中显示", "Show File in Finder")) { tab.showFileInFinder(state.fileURL) }
            .disabled(state.fileURL == nil)
        Button(settings.t("打开文件…", "Open File…")) { WindowRouter.shared.promptOpenFiles(from: tab) }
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
            Button(settings.t("交换左右视图", "Swap Left & Right")) { tab.swapSplitPanes() }
            if hasPair {
                Button(settings.t("拆分为两个标签页", "Separate into Two Tabs")) { tabs.separateSplitViewIntoTabs(tab) }
            }
            Button(settings.t("关闭分屏", "Close Split View")) { tab.closeSplitView() }
        }
        if tabs.tabs.count > 1 {
            Button(settings.t("移到新窗口", "Move to New Window")) { WindowRouter.shared.detachTab(tab) }
        }
        Button(settings.t("缩图清单", "Contact Sheet")) {
            tabs.select(tab)
            if hasPair { tab.activePane = pane }
            tab.toggleContactSheet()
        }
        .disabled(state.document == nil)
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
            } else if hovered {
                content.glassEffect(.regular.interactive(), in: Capsule())
            } else {
                content.glassEffect(.clear.interactive(), in: Capsule())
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
