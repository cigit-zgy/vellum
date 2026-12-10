import AppKit
import PDFKit
import SwiftUI

// MARK: - Pure Hit-Test Math (Shared by Sidebar & Contact Sheet)

public struct VerticalDropTarget: Equatable {
    public let slot: Int
    public let indicatorY: CGFloat
}

public struct GridDropTarget: Equatable {
    public let slot: Int
    public let indicatorX: CGFloat
    public let indicatorMinY: CGFloat
    public let indicatorMaxY: CGFloat
}

public enum PageDragHitTest {
    /// Computes the exact insertion slot (`0...pageCount`) and horizontal guide Y for a 1D vertical thumbnail list.
    public static func verticalSlot(
        at point: CGPoint,
        frames: [Int: CGRect],
        pageCount: Int
    ) -> VerticalDropTarget? {
        guard pageCount > 0, !frames.isEmpty else { return nil }
        let sorted = frames
            .filter { $0.key >= 0 && $0.key < pageCount && $0.value.height > 1 }
            .sorted { $0.key < $1.key }
        guard let first = sorted.first, let last = sorted.last else { return nil }

        if point.y < first.value.midY {
            return VerticalDropTarget(slot: first.key, indicatorY: first.value.minY)
        }
        for i in 0..<(sorted.count - 1) {
            let cur = sorted[i]
            let next = sorted[i + 1]
            if point.y < next.value.midY {
                let y = (cur.value.maxY + next.value.minY) * 0.5
                return VerticalDropTarget(slot: cur.key + 1, indicatorY: y)
            }
        }
        return VerticalDropTarget(slot: min(pageCount, last.key + 1), indicatorY: last.value.maxY)
    }

    /// Computes the exact insertion slot (`0...pageCount`) and vertical guide segment for a 2D Contact Sheet grid.
    public static func gridSlot(
        at point: CGPoint,
        frames: [Int: CGRect],
        pageCount: Int
    ) -> GridDropTarget? {
        guard pageCount > 0, !frames.isEmpty else { return nil }
        let items: [(index: Int, rect: CGRect)] = frames
            .filter { $0.key >= 0 && $0.key < pageCount && $0.value.width > 1 && $0.value.height > 1 }
            .map { ($0.key, $0.value) }
            .sorted { $0.index < $1.index }
        guard !items.isEmpty else { return nil }

        // Group items into visual rows by midY proximity.
        var rows: [[(index: Int, rect: CGRect)]] = []
        for item in items {
            if var lastRow = rows.last,
               let ref = lastRow.first,
               abs(item.rect.midY - ref.rect.midY) < max(28, ref.rect.height * 0.45) {
                lastRow.append(item)
                rows[rows.count - 1] = lastRow
            } else {
                rows.append([item])
            }
        }
        for r in rows.indices {
            rows[r].sort { $0.rect.minX < $1.rect.minX }
        }
        rows.sort {
            ($0.first?.rect.midY ?? 0) < ($1.first?.rect.midY ?? 0)
        }

        // Select the row closest to point.y.
        let selectedRow: [(index: Int, rect: CGRect)] = rows.min { a, b in
            let ay = a.reduce(CGFloat(0)) { $0 + $1.rect.midY } / CGFloat(a.count)
            let by = b.reduce(CGFloat(0)) { $0 + $1.rect.midY } / CGFloat(b.count)
            return abs(point.y - ay) < abs(point.y - by)
        } ?? rows[0]

        guard let rowFirst = selectedRow.first, let rowLast = selectedRow.last else { return nil }
        let barTop = (selectedRow.map(\.rect.minY).min() ?? rowFirst.rect.minY) + 6
        let barBottom = max(barTop + 24, (selectedRow.map(\.rect.maxY).max() ?? rowFirst.rect.maxY) - 28)

        for (i, item) in selectedRow.enumerated() {
            if point.x < item.rect.midX {
                let x: CGFloat
                if i > 0 {
                    x = (selectedRow[i - 1].rect.maxX + item.rect.minX) * 0.5
                } else {
                    x = item.rect.minX - 10
                }
                return GridDropTarget(
                    slot: item.index,
                    indicatorX: x,
                    indicatorMinY: barTop,
                    indicatorMaxY: barBottom
                )
            }
        }

        return GridDropTarget(
            slot: min(pageCount, rowLast.index + 1),
            indicatorX: rowLast.rect.maxX + 10,
            indicatorMinY: barTop,
            indicatorMaxY: barBottom
        )
    }
}

// MARK: - Apple Preview-Style Live Reflow Math

public enum PageDragReflow {
    /// Returns the live preview ordering of `0..<pageCount` if `moving` pages are dropped at `destinationSlot`.
    public static func previewOrder(
        pageCount: Int,
        moving: [Int],
        to destinationSlot: Int
    ) -> [Int] {
        guard pageCount > 0 else { return [] }
        let valid = Array(Set(moving.filter { $0 >= 0 && $0 < pageCount })).sorted()
        guard !valid.isEmpty else { return Array(0..<pageCount) }
        let clamped = max(0, min(pageCount, destinationSlot))
        let removedBefore = valid.filter { $0 < clamped }.count
        let insertAt = max(0, min(pageCount - valid.count, clamped - removedBefore))
        var order = Array(0..<pageCount)
        for idx in valid.reversed() {
            order.remove(at: idx)
        }
        order.insert(contentsOf: valid, at: insertAt)
        return order
    }

    /// Computes live `(dx, dy)` reflow offset for each non-dragged item so neighboring pages smoothly slide
    /// out of the way in real time as the lifted page moves across the sidebar or Contact Sheet grid.
    public static func liveOffsets(
        pageCount: Int,
        moving: [Int],
        to destinationSlot: Int,
        baseFrames: [Int: CGRect],
        isGrid: Bool
    ) -> [Int: CGSize] {
        guard pageCount > 1, !moving.isEmpty else { return [:] }
        let movingSet = Set(moving)
        let order = previewOrder(pageCount: pageCount, moving: moving, to: destinationSlot)
        var newIndexByPage: [Int: Int] = [:]
        newIndexByPage.reserveCapacity(order.count)
        for (slotIdx, pageIdx) in order.enumerated() {
            newIndexByPage[pageIdx] = slotIdx
        }

        let avgHeight: CGFloat = {
            let hs = baseFrames.values.map(\.height).filter { $0 > 1 }
            guard !hs.isEmpty else { return 210 }
            return hs.reduce(0, +) / CGFloat(hs.count)
        }()

        var offsets: [Int: CGSize] = [:]
        for pageIdx in 0..<pageCount where !movingSet.contains(pageIdx) {
            guard let targetSlot = newIndexByPage[pageIdx], targetSlot != pageIdx else { continue }
            if let srcRect = baseFrames[pageIdx], let dstRect = baseFrames[targetSlot] {
                offsets[pageIdx] = CGSize(
                    width: dstRect.minX - srcRect.minX,
                    height: dstRect.minY - srcRect.minY
                )
            } else if !isGrid {
                offsets[pageIdx] = CGSize(width: 0, height: CGFloat(targetSlot - pageIdx) * avgHeight)
            }
        }
        return offsets
    }

    /// Returns the opened-gap frame where the first dragged page will land, for a subtle Preview drop-slot glow.
    public static func landingGapRect(
        pageCount: Int,
        moving: [Int],
        to destinationSlot: Int,
        baseFrames: [Int: CGRect]
    ) -> CGRect? {
        guard pageCount > 0, !moving.isEmpty else { return nil }
        let valid = Array(Set(moving.filter { $0 >= 0 && $0 < pageCount })).sorted()
        guard !valid.isEmpty else { return nil }
        let clamped = max(0, min(pageCount, destinationSlot))
        let removedBefore = valid.filter { $0 < clamped }.count
        let insertAt = max(0, min(pageCount - valid.count, clamped - removedBefore))
        return baseFrames[insertAt]
    }
}

// MARK: - Horizontal Tab-Bar Live Reflow Math (Mirrors Thumbnail Reflow)

public enum TabDragReflow {
    /// Computes the exact horizontal insertion slot (`0...count`) from pointer X against static baseline tab frames.
    public static func horizontalSlot(
        atX x: CGFloat,
        frames: [Int: CGRect],
        count: Int
    ) -> Int? {
        guard count > 0, !frames.isEmpty else { return nil }
        let sorted = frames
            .filter { $0.key >= 0 && $0.key < count && $0.value.width > 1 }
            .sorted { $0.key < $1.key }
        guard let first = sorted.first, let last = sorted.last else { return nil }

        if x < first.value.midX {
            return first.key
        }
        for i in 0..<(sorted.count - 1) {
            let cur = sorted[i]
            let next = sorted[i + 1]
            if x < next.value.midX {
                return cur.key + 1
            }
        }
        return min(count, last.key + 1)
    }

    /// Computes laid-out target `minX` for every tab in `previewOrder`, exact for both uniform and
    /// variable-width tabs (e.g. wider paired Split View tabs).
    private static func targetMinXByIndex(
        count: Int,
        movingIndex: Int,
        to destinationSlot: Int,
        baseFrames: [Int: CGRect],
        spacing: CGFloat
    ) -> [Int: CGFloat] {
        guard count > 0, movingIndex >= 0, movingIndex < count else { return [:] }
        let order = PageDragReflow.previewOrder(pageCount: count, moving: [movingIndex], to: destinationSlot)
        let startX = baseFrames[0]?.minX ?? (baseFrames.values.map(\.minX).min() ?? 0)
        var cursorX = startX
        var result: [Int: CGFloat] = [:]
        result.reserveCapacity(order.count)
        for idx in order {
            result[idx] = cursorX
            let w = baseFrames[idx]?.width ?? 160
            cursorX += w + spacing
        }
        return result
    }

    /// Computes live horizontal `dx` offsets for all non-dragged tabs so they smoothly glide out of
    /// the way as the lifted tab moves across the tab bar.
    public static func liveOffsets(
        count: Int,
        movingIndex: Int,
        to destinationSlot: Int,
        baseFrames: [Int: CGRect],
        spacing: CGFloat
    ) -> [Int: CGFloat] {
        guard count > 1, movingIndex >= 0, movingIndex < count else { return [:] }
        let targets = targetMinXByIndex(
            count: count,
            movingIndex: movingIndex,
            to: destinationSlot,
            baseFrames: baseFrames,
            spacing: spacing
        )
        var offsets: [Int: CGFloat] = [:]
        for idx in 0..<count where idx != movingIndex {
            guard let src = baseFrames[idx], let targetMinX = targets[idx] else { continue }
            let dx = targetMinX - src.minX
            if abs(dx) > 0.25 {
                offsets[idx] = dx
            }
        }
        return offsets
    }

    /// Returns the opened-gap frame where the lifted tab will land on drop.
    public static func landingGapRect(
        count: Int,
        movingIndex: Int,
        to destinationSlot: Int,
        baseFrames: [Int: CGRect],
        spacing: CGFloat
    ) -> CGRect? {
        guard let draggedRect = baseFrames[movingIndex] else { return nil }
        let targets = targetMinXByIndex(
            count: count,
            movingIndex: movingIndex,
            to: destinationSlot,
            baseFrames: baseFrames,
            spacing: spacing
        )
        guard let targetMinX = targets[movingIndex] else { return nil }
        return CGRect(x: targetMinX, y: draggedRect.minY, width: draggedRect.width, height: draggedRect.height)
    }
}

// MARK: - Smooth Edge Auto-Scroller for Drag Operations

/// Zero-width, non-drawing overlay scroller so `NSScrollView` keeps native mouse-wheel and
/// trackpad scrolling while never showing a legacy scrollbar pillar even with an external mouse.
private final class InvisibleOverlayScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { true }

    override class func scrollerWidth(for controlSize: NSControl.ControlSize, scrollerStyle: NSScroller.Style) -> CGFloat {
        0
    }

    override func draw(_ dirtyRect: NSRect) {}
    override func drawKnob() {}
    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Captures the enclosing `NSScrollView` of a SwiftUI `ScrollView` so active page drags can smoothly auto-scroll
/// near the top and bottom viewport edges just like PDF Expert, and optionally suppresses the AppKit scroller track.
struct EnclosingScrollViewFinder: NSViewRepresentable {
    var hideScrollers: Bool = false
    let onResolve: (NSScrollView?) -> Void

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.hideScrollers = hideScrollers
        view.onResolve = onResolve
        return view
    }

    func updateNSView(_ nsView: ProbeView, context: Context) {
        nsView.hideScrollers = hideScrollers
        nsView.onResolve = onResolve
        nsView.resolveIfNeeded()
    }

    final class ProbeView: NSView {
        var hideScrollers: Bool = false
        var onResolve: ((NSScrollView?) -> Void)?
        private weak var lastResolved: NSScrollView?
        nonisolated(unsafe) private var styleObserver: NSObjectProtocol?
        nonisolated(unsafe) private var kvoScrollerStyle: NSKeyValueObservation?

        deinit {
            if let styleObserver {
                NotificationCenter.default.removeObserver(styleObserver)
            }
            kvoScrollerStyle?.invalidate()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            resolveIfNeeded()
        }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            resolveIfNeeded()
        }

        func resolveIfNeeded() {
            let found = enclosingScrollView
            if found !== lastResolved {
                lastResolved = found
                installScrollerSuppression(on: found)
                DispatchQueue.main.async { [weak self, weak found] in
                    self?.applyScrollerSuppression(on: found)
                    self?.onResolve?(found)
                }
            } else {
                applyScrollerSuppression(on: found)
            }
        }

        private func installScrollerSuppression(on scrollView: NSScrollView?) {
            kvoScrollerStyle?.invalidate()
            kvoScrollerStyle = nil
            if let styleObserver {
                NotificationCenter.default.removeObserver(styleObserver)
                self.styleObserver = nil
            }
            guard hideScrollers, let scrollView else { return }
            applyScrollerSuppression(on: scrollView)
            kvoScrollerStyle = scrollView.observe(\.scrollerStyle, options: [.new]) { [weak self, weak scrollView] _, _ in
                Task { @MainActor in
                    self?.applyScrollerSuppression(on: scrollView)
                }
            }
            styleObserver = NotificationCenter.default.addObserver(
                forName: NSScroller.preferredScrollerStyleDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self, weak scrollView] _ in
                MainActor.assumeIsolated {
                    self?.applyScrollerSuppression(on: scrollView)
                }
            }
        }

        private func applyScrollerSuppression(on scrollView: NSScrollView?) {
            guard hideScrollers, let scrollView else { return }
            if scrollView.scrollerStyle != .overlay {
                scrollView.scrollerStyle = .overlay
            }
            scrollView.autohidesScrollers = true
            if !(scrollView.verticalScroller is InvisibleOverlayScroller) {
                let invisibleV = InvisibleOverlayScroller()
                invisibleV.isHidden = true
                invisibleV.alphaValue = 0
                scrollView.verticalScroller = invisibleV
            }
            if !(scrollView.horizontalScroller is InvisibleOverlayScroller) {
                let invisibleH = InvisibleOverlayScroller()
                invisibleH.isHidden = true
                invisibleH.alphaValue = 0
                scrollView.horizontalScroller = invisibleH
            }
            scrollView.verticalScroller?.isHidden = true
            scrollView.verticalScroller?.alphaValue = 0
            scrollView.horizontalScroller?.isHidden = true
            scrollView.horizontalScroller?.alphaValue = 0
            scrollView.tile()
        }
    }
}

@MainActor
final class DragEdgeAutoScroller {
    weak var scrollView: NSScrollView?
    private var timer: Timer?
    private var deltaPerTick: CGFloat = 0
    private var onScrolled: (() -> Void)?

    func update(pointerY: CGFloat, viewportHeight: CGFloat, onScrolled: @escaping () -> Void) {
        self.onScrolled = onScrolled
        let edgeZone: CGFloat = 52
        guard viewportHeight > edgeZone * 2 else {
            stop()
            return
        }

        let speed: CGFloat
        if pointerY < edgeZone {
            let intensity = min(1, max(0, (edgeZone - pointerY) / edgeZone))
            speed = -(3.5 + 15.0 * intensity * intensity)
        } else if pointerY > viewportHeight - edgeZone {
            let intensity = min(1, max(0, (pointerY - (viewportHeight - edgeZone)) / edgeZone))
            speed = 3.5 + 15.0 * intensity * intensity
        } else {
            speed = 0
        }

        deltaPerTick = speed
        if abs(speed) > 0.1 {
            startIfNeeded()
        } else {
            stop()
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        deltaPerTick = 0
        onScrolled = nil
    }

    private func startIfNeeded() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.step()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func step() {
        guard let sv = scrollView, let docView = sv.documentView else { return }
        let clip = sv.contentView
        let visible = clip.bounds
        let docHeight = docView.bounds.height
        let maxY = max(0, docHeight - visible.height)
        guard maxY > 0.5 else { return }

        let nextY = max(0, min(maxY, visible.origin.y + deltaPerTick))
        guard abs(nextY - visible.origin.y) > 0.1 else { return }
        clip.scroll(to: NSPoint(x: visible.origin.x, y: nextY))
        sv.reflectScrolledClipView(clip)
        onScrolled?()
    }
}

// MARK: - PDF Expert Visual Drag Deck & Insertion Guides

/// Lifted floating drag preview matching PDF Expert:
/// - Single page: crisp elevated thumbnail card with subtle lift
/// - Multi-page selection: stacked back-card deck + accent page count badge
struct FloatingPageDragDeck: View {
    let image: NSImage?
    let pageCount: Int
    let cardSize: CGSize
    let location: CGPoint

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if pageCount > 2 {
                cardBackdrop
                    .rotationEffect(.degrees(5.5))
                    .offset(x: 6, y: 5)
                    .opacity(0.72)
            }
            if pageCount > 1 {
                cardBackdrop
                    .rotationEffect(.degrees(-4.0))
                    .offset(x: -5, y: 4)
                    .opacity(0.86)
            }

            ZStack {
                Color.white
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                }
            }
            .frame(width: cardSize.width, height: cardSize.height)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(VellumPalette.accentColor, lineWidth: 2)
            )
            .shadow(color: .black.opacity(0.32), radius: 14, y: 8)

            if pageCount > 1 {
                Text("\(pageCount)")
                    .font(.system(size: 11.5, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(VellumPalette.onAccentColor)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(VellumPalette.accentColor, in: Capsule())
                    .shadow(color: .black.opacity(0.28), radius: 4, y: 2)
                    .offset(x: 8, y: -8)
            }
        }
        .scaleEffect(1.04)
        .position(location)
        .allowsHitTesting(false)
    }

    private var cardBackdrop: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Color.white)
            .frame(width: cardSize.width, height: cardSize.height)
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.8)
            )
            .shadow(color: .black.opacity(0.16), radius: 6, y: 3)
    }
}

/// PDF Expert-style horizontal insertion bar with circular end caps for the vertical sidebar thumbnail strip.
struct HorizontalInsertionBar: View {
    let y: CGFloat
    let width: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            Circle()
                .fill(VellumPalette.accentColor)
                .frame(width: 7, height: 7)
            Rectangle()
                .fill(VellumPalette.accentColor)
                .frame(height: 2.5)
            Circle()
                .fill(VellumPalette.accentColor)
                .frame(width: 7, height: 7)
        }
        .frame(width: max(24, width - 16))
        .position(x: width * 0.5, y: y)
        .shadow(color: VellumPalette.accentColor.opacity(0.35), radius: 3)
        .allowsHitTesting(false)
    }
}

/// PDF Expert-style vertical insertion bar with circular end caps for the 2D Contact Sheet grid.
struct VerticalInsertionBar: View {
    let x: CGFloat
    let minY: CGFloat
    let maxY: CGFloat

    var body: some View {
        let h = max(24, maxY - minY)
        VStack(spacing: 0) {
            Circle()
                .fill(VellumPalette.accentColor)
                .frame(width: 8, height: 8)
            Rectangle()
                .fill(VellumPalette.accentColor)
                .frame(width: 3, height: max(8, h - 16))
            Circle()
                .fill(VellumPalette.accentColor)
                .frame(width: 8, height: 8)
        }
        .position(x: x, y: (minY + maxY) * 0.5)
        .shadow(color: VellumPalette.accentColor.opacity(0.38), radius: 4)
        .allowsHitTesting(false)
    }
}
