import CoreGraphics
import Foundation

/// Sidebar width clamping specification shared across window chrome, split drop overlay, and sidebar layout.
public enum ReaderSidebarMetrics {
    public static let thumbnailWidth: CGFloat = 132
    public static let horizontalPadding: CGFloat = 10
    public static let minimumWidth: CGFloat = thumbnailWidth + 2 * horizontalPadding
    public static let maximumWidth: CGFloat = 300

    public static func width(for requestedWidth: CGFloat, availableWidth: CGFloat) -> CGFloat {
        let effectiveMax = min(maximumWidth, max(minimumWidth, availableWidth))
        return min(effectiveMax, max(minimumWidth, requestedWidth))
    }
}

public struct VerticalDropTarget: Equatable, Sendable {
    public let slot: Int
    public let indicatorY: CGFloat

    public init(slot: Int, indicatorY: CGFloat) {
        self.slot = slot
        self.indicatorY = indicatorY
    }
}

public struct GridDropTarget: Equatable, Sendable {
    public let slot: Int
    public let indicatorX: CGFloat
    public let indicatorMinY: CGFloat
    public let indicatorMaxY: CGFloat

    public init(slot: Int, indicatorX: CGFloat, indicatorMinY: CGFloat, indicatorMaxY: CGFloat) {
        self.slot = slot
        self.indicatorX = indicatorX
        self.indicatorMinY = indicatorMinY
        self.indicatorMaxY = indicatorMaxY
    }
}

/// Pre-indexed 1D/2D frame snapshot built once at drag start so 120Hz drag hit-testing runs in
/// O(log N) / O(log R + log C) with zero per-frame dictionary copies (`shiftedBaseFrames` eliminated).
public struct PageDragLayoutIndex: Sendable {
    public struct IndexedFrame: Equatable, Sendable {
        public let index: Int
        public let rect: CGRect
    }

    public struct GridRow: Equatable, Sendable {
        public let meanMidY: CGFloat
        public let barTop: CGFloat
        public let barBottom: CGFloat
        public let items: [IndexedFrame]
    }

    public let pageCount: Int
    public private(set) var baseFrames: [Int: CGRect]
    public private(set) var verticalItems: [IndexedFrame]
    public private(set) var gridRows: [GridRow]
    public private(set) var averageHeight: CGFloat

    public init(pageCount: Int, frames: [Int: CGRect], isGrid: Bool) {
        self.pageCount = max(0, pageCount)
        self.baseFrames = frames
        self.verticalItems = []
        self.gridRows = []
        self.averageHeight = 210
        rebuild(isGrid: isGrid)
    }

    public mutating func recordFrameIfMissing(index: Int, unshiftedRect: CGRect, isGrid: Bool) {
        guard index >= 0, index < pageCount, baseFrames[index] == nil else { return }
        baseFrames[index] = unshiftedRect
        rebuild(isGrid: isGrid)
    }

    private mutating func rebuild(isGrid: Bool) {
        guard pageCount > 0, !baseFrames.isEmpty else {
            verticalItems = []
            gridRows = []
            averageHeight = 210
            return
        }
        var valid: [IndexedFrame] = []
        valid.reserveCapacity(baseFrames.count)
        var heightSum: CGFloat = 0
        for (idx, rect) in baseFrames where idx >= 0 && idx < pageCount && rect.height > 1 && (!isGrid || rect.width > 1) {
            valid.append(IndexedFrame(index: idx, rect: rect))
            heightSum += rect.height
        }
        valid.sort { $0.index < $1.index }
        verticalItems = valid
        averageHeight = valid.isEmpty ? 210 : (heightSum / CGFloat(valid.count))

        guard isGrid, !valid.isEmpty else {
            gridRows = []
            return
        }
        var rawRows: [[IndexedFrame]] = []
        for item in valid {
            if let lastRow = rawRows.last, let ref = lastRow.first,
               abs(item.rect.midY - ref.rect.midY) < max(28, ref.rect.height * 0.45) {
                rawRows[rawRows.count - 1].append(item)
            } else {
                rawRows.append([item])
            }
        }
        for r in rawRows.indices {
            rawRows[r].sort { $0.rect.minX < $1.rect.minX }
        }
        rawRows.sort { ($0.first?.rect.midY ?? 0) < ($1.first?.rect.midY ?? 0) }

        gridRows = rawRows.compactMap { row in
            guard let first = row.first else { return nil }
            var sumMidY: CGFloat = 0
            var minTop = first.rect.minY
            var maxBot = first.rect.maxY
            for item in row {
                sumMidY += item.rect.midY
                if item.rect.minY < minTop { minTop = item.rect.minY }
                if item.rect.maxY > maxBot { maxBot = item.rect.maxY }
            }
            let top = minTop + 6
            let bottom = max(top + 24, maxBot - 28)
            return GridRow(meanMidY: sumMidY / CGFloat(row.count), barTop: top, barBottom: bottom, items: row)
        }
    }

    /// O(log N) binary-search vertical insertion slot with O(1) scroll-delta translation.
    public func verticalSlot(at point: CGPoint, scrollDeltaY: CGFloat = 0) -> VerticalDropTarget? {
        guard pageCount > 0, let first = verticalItems.first, let last = verticalItems.last else { return nil }
        let queryY = point.y + scrollDeltaY

        if queryY < first.rect.midY {
            return VerticalDropTarget(slot: first.index, indicatorY: first.rect.minY - scrollDeltaY)
        }
        if queryY >= last.rect.midY {
            return VerticalDropTarget(slot: min(pageCount, last.index + 1), indicatorY: last.rect.maxY - scrollDeltaY)
        }

        // Find smallest k in 1..<count such that queryY < verticalItems[k].rect.midY.
        // When verticalItems have non-decreasing midY (all standard vertical lists), binary search is exact O(log N).
        var low = 1
        var high = verticalItems.count - 1
        var upperIdx = high
        while low <= high {
            let mid = low + (high - low) / 2
            if queryY < verticalItems[mid].rect.midY {
                upperIdx = mid
                high = mid - 1
            } else {
                low = mid + 1
            }
        }
        let prev = verticalItems[upperIdx - 1]
        let next = verticalItems[upperIdx]
        let y = (prev.rect.maxY + next.rect.minY) * 0.5 - scrollDeltaY
        return VerticalDropTarget(slot: prev.index + 1, indicatorY: y)
    }

    /// O(log R + log C) binary-search 2D Contact Sheet grid slot with O(1) scroll-delta translation.
    public func gridSlot(at point: CGPoint, scrollDeltaY: CGFloat = 0) -> GridDropTarget? {
        guard pageCount > 0, !gridRows.isEmpty else { return nil }
        let queryY = point.y + scrollDeltaY

        // Binary search for closest row meanMidY (gridRows are sorted by non-decreasing meanMidY).
        var low = 0
        var high = gridRows.count - 1
        while low < high {
            let mid = low + (high - low) / 2
            if gridRows[mid].meanMidY < queryY {
                low = mid + 1
            } else {
                high = mid
            }
        }
        var bestRowIdx = low
        if low > 0 && abs(queryY - gridRows[low - 1].meanMidY) <= abs(queryY - gridRows[low].meanMidY) {
            bestRowIdx = low - 1
        }
        let row = gridRows[bestRowIdx]
        guard let rowFirst = row.items.first, let rowLast = row.items.last else { return nil }
        let barTop = row.barTop - scrollDeltaY
        let barBottom = row.barBottom - scrollDeltaY

        if point.x < rowFirst.rect.midX {
            return GridDropTarget(slot: rowFirst.index, indicatorX: rowFirst.rect.minX - 10, indicatorMinY: barTop, indicatorMaxY: barBottom)
        }
        if point.x >= rowLast.rect.midX {
            return GridDropTarget(slot: min(pageCount, rowLast.index + 1), indicatorX: rowLast.rect.maxX + 10, indicatorMinY: barTop, indicatorMaxY: barBottom)
        }

        var cLow = 1
        var cHigh = row.items.count - 1
        var cIdx = cHigh
        while cLow <= cHigh {
            let mid = cLow + (cHigh - cLow) / 2
            if point.x < row.items[mid].rect.midX {
                cIdx = mid
                cHigh = mid - 1
            } else {
                cLow = mid + 1
            }
        }
        let item = row.items[cIdx]
        let x = (row.items[cIdx - 1].rect.maxX + item.rect.minX) * 0.5
        return GridDropTarget(slot: item.index, indicatorX: x, indicatorMinY: barTop, indicatorMaxY: barBottom)
    }
}

public enum PageDragHitTest {
    public static func verticalSlot(at point: CGPoint, frames: [Int: CGRect], pageCount: Int) -> VerticalDropTarget? {
        PageDragLayoutIndex(pageCount: pageCount, frames: frames, isGrid: false).verticalSlot(at: point)
    }

    public static func gridSlot(at point: CGPoint, frames: [Int: CGRect], pageCount: Int) -> GridDropTarget? {
        PageDragLayoutIndex(pageCount: pageCount, frames: frames, isGrid: true).gridSlot(at: point)
    }
}

public enum PageDragReflow {
    /// Delegates directly to `PageStructuralOps.previewOrder` so drag-preview order and committed PDF page order share one SSOT.
    public static func previewOrder(pageCount: Int, moving: [Int], to destinationSlot: Int) -> [Int] {
        PageStructuralOps.previewOrder(pageCount: pageCount, moving: moving, to: destinationSlot)
    }

    /// Computes live `(dx, dy)` reflow offsets for non-dragged pages.
    /// Scroll delta cancels algebraically (`(dst - delta) - (src - delta) == dst - src`), eliminating per-frame frame-map copies.
    public static func liveOffsets(
        pageCount: Int,
        moving: [Int],
        to destinationSlot: Int,
        baseFrames: [Int: CGRect],
        averageHeight: CGFloat? = nil,
        isGrid: Bool
    ) -> [Int: CGSize] {
        guard pageCount > 1, !moving.isEmpty else { return [:] }
        let movingSet = Set(moving)
        let order = previewOrder(pageCount: pageCount, moving: moving, to: destinationSlot)
        let fallbackHeight: CGFloat = averageHeight ?? {
            let heights = baseFrames.values.map(\.height).filter { $0 > 1 }
            return heights.isEmpty ? 210 : (heights.reduce(0, +) / CGFloat(heights.count))
        }()

        var offsets: [Int: CGSize] = [:]
        for (targetSlot, pageIdx) in order.enumerated() where !movingSet.contains(pageIdx) && targetSlot != pageIdx {
            if let srcRect = baseFrames[pageIdx], let dstRect = baseFrames[targetSlot] {
                offsets[pageIdx] = CGSize(width: dstRect.minX - srcRect.minX, height: dstRect.minY - srcRect.minY)
            } else if !isGrid {
                offsets[pageIdx] = CGSize(width: 0, height: CGFloat(targetSlot - pageIdx) * fallbackHeight)
            }
        }
        return offsets
    }

    public static func landingGapRect(
        pageCount: Int,
        moving: [Int],
        to destinationSlot: Int,
        baseFrames: [Int: CGRect],
        scrollDeltaY: CGFloat = 0
    ) -> CGRect? {
        guard let plan = PageStructuralOps.normalizedMovePlan(
            pageCount: pageCount,
            selectedIndices: moving,
            destinationSlot: destinationSlot
        ), let rect = baseFrames[plan.insertAt] else {
            return nil
        }
        return abs(scrollDeltaY) > 0.1 ? rect.offsetBy(dx: 0, dy: -scrollDeltaY) : rect
    }
}

public enum TabDragReflow {
    public static func horizontalSlot(atX x: CGFloat, frames: [Int: CGRect], count: Int) -> Int? {
        guard count > 0, !frames.isEmpty else { return nil }
        let sorted = frames
            .filter { $0.key >= 0 && $0.key < count && $0.value.width > 1 }
            .sorted { $0.key < $1.key }
        guard let first = sorted.first, let last = sorted.last else { return nil }
        if x < first.value.midX { return first.key }
        for i in 0..<(sorted.count - 1) {
            if x < sorted[i + 1].value.midX { return sorted[i].key + 1 }
        }
        return min(count, last.key + 1)
    }

    private static func targetMinXByIndex(
        count: Int,
        movingIndex: Int,
        to destinationSlot: Int,
        baseFrames: [Int: CGRect],
        spacing: CGFloat
    ) -> [Int: CGFloat] {
        guard count > 0, movingIndex >= 0, movingIndex < count else { return [:] }
        let order = PageDragReflow.previewOrder(pageCount: count, moving: [movingIndex], to: destinationSlot)
        var cursorX = baseFrames[0]?.minX ?? (baseFrames.values.map(\.minX).min() ?? 0)
        var result: [Int: CGFloat] = [:]
        result.reserveCapacity(order.count)
        for idx in order {
            result[idx] = cursorX
            cursorX += (baseFrames[idx]?.width ?? 160) + spacing
        }
        return result
    }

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
            if let src = baseFrames[idx], let targetMinX = targets[idx], abs(targetMinX - src.minX) > 0.25 {
                offsets[idx] = targetMinX - src.minX
            }
        }
        return offsets
    }

    public static func landingGapRect(
        count: Int,
        movingIndex: Int,
        to destinationSlot: Int,
        baseFrames: [Int: CGRect],
        spacing: CGFloat
    ) -> CGRect? {
        guard let draggedRect = baseFrames[movingIndex],
              let targetMinX = targetMinXByIndex(
                  count: count,
                  movingIndex: movingIndex,
                  to: destinationSlot,
                  baseFrames: baseFrames,
                  spacing: spacing
              )[movingIndex] else {
            return nil
        }
        return CGRect(x: targetMinX, y: draggedRect.minY, width: draggedRect.width, height: draggedRect.height)
    }

    /// Hysteresis evaluation for dragging one half of a stitched Split-View tab pair across the paperclip seam.
    public static func evaluatePairSwap(
        isLeftPane: Bool,
        translationX: CGFloat,
        pairWidth: CGFloat,
        currentlySwapped: Bool,
        tabCount: Int
    ) -> (handoffToWholeTabDrag: Bool, willSwap: Bool) {
        let safeW = max(180, pairWidth)
        let pulledOutward = (isLeftPane && (translationX < -24 || translationX > safeW * 0.94))
            || (!isLeftPane && (translationX > 24 || translationX < -safeW * 0.94))
        if tabCount > 1 && pulledOutward {
            return (true, false)
        }
        let threshold = currentlySwapped ? (safeW * 0.17) : (safeW * 0.23)
        let willSwap = isLeftPane ? (translationX > threshold) : (translationX < -threshold)
        return (false, willSwap)
    }
}
