import AppKit
import CoreGraphics
import Foundation
import PDFKit

// MARK: - Single Source of Truth: Permutation & Reflow Math

public enum PageOrderMath {
    /// Normalizes a raw index sequence into deduplicated, sorted valid indices within `0..<count`.
    public static func validSorted<S: Sequence>(_ indices: S, count: Int) -> [Int] where S.Element == Int {
        guard count > 0 else { return [] }
        return Array(Set(indices.filter { $0 >= 0 && $0 < count })).sorted()
    }

    /// Computes the exact insertion index after removing `valid` indices from `0..<count`.
    public static func insertionIndex(count: Int, validSorted valid: [Int], destinationSlot: Int) -> Int {
        let clamped = max(0, min(count, destinationSlot))
        let removedBefore = valid.filter { $0 < clamped }.count
        return max(0, min(count - valid.count, clamped - removedBefore))
    }

    /// Returns the exact permutation of `0..<pageCount` when moving `moving` to `destinationSlot` (`0...pageCount`).
    /// Invariants: output is always a bijection of `0..<pageCount`; relative order of `moving` is preserved.
    public static func previewOrder(pageCount: Int, moving: [Int], to destinationSlot: Int) -> [Int] {
        guard pageCount > 0 else { return [] }
        let valid = validSorted(moving, count: pageCount)
        guard !valid.isEmpty else { return Array(0..<pageCount) }
        let insertAt = insertionIndex(count: pageCount, validSorted: valid, destinationSlot: destinationSlot)
        var order = Array(0..<pageCount)
        for idx in valid.reversed() { order.remove(at: idx) }
        order.insert(contentsOf: valid, at: insertAt)
        return order
    }

    /// True iff moving `selectedIndices` to `destinationSlot` produces a non-identity permutation.
    public static func moveChangesOrder(pageCount: Int, selectedIndices: [Int], to destinationSlot: Int) -> Bool {
        guard pageCount > 1 else { return false }
        let valid = validSorted(selectedIndices, count: pageCount)
        guard !valid.isEmpty else { return false }
        return previewOrder(pageCount: pageCount, moving: valid, to: destinationSlot) != Array(0..<pageCount)
    }

    /// Landing index for a single item moved from `source` to `slot` (`0...count`), or nil when unchanged.
    public static func singleMoveLandingIndex(source: Int, count: Int, toSlot slot: Int) -> Int? {
        guard source >= 0, source < count else { return nil }
        let clamped = max(0, min(count, slot))
        let landing = source < clamped ? clamped - 1 : clamped
        return landing == source ? nil : landing
    }
}

// MARK: - Hit-Test & Live Reflow Geometry (Shared by Sidebar, Contact Sheet & Tab Bar)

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

public enum PageDragHitTest {
    public static func verticalSlot(at point: CGPoint, frames: [Int: CGRect], pageCount: Int) -> VerticalDropTarget? {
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
                return VerticalDropTarget(slot: cur.key + 1, indicatorY: (cur.value.maxY + next.value.minY) * 0.5)
            }
        }
        return VerticalDropTarget(slot: min(pageCount, last.key + 1), indicatorY: last.value.maxY)
    }

    public static func gridSlot(at point: CGPoint, frames: [Int: CGRect], pageCount: Int) -> GridDropTarget? {
        guard pageCount > 0, !frames.isEmpty else { return nil }
        let items: [(index: Int, rect: CGRect)] = frames
            .filter { $0.key >= 0 && $0.key < pageCount && $0.value.width > 1 && $0.value.height > 1 }
            .map { ($0.key, $0.value) }
            .sorted { $0.index < $1.index }
        guard !items.isEmpty else { return nil }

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
        for r in rows.indices { rows[r].sort { $0.rect.minX < $1.rect.minX } }
        rows.sort { ($0.first?.rect.midY ?? 0) < ($1.first?.rect.midY ?? 0) }

        let selectedRow = rows.min { a, b in
            let ay = a.reduce(CGFloat(0)) { $0 + $1.rect.midY } / CGFloat(a.count)
            let by = b.reduce(CGFloat(0)) { $0 + $1.rect.midY } / CGFloat(b.count)
            return abs(point.y - ay) < abs(point.y - by)
        } ?? rows[0]

        guard let rowFirst = selectedRow.first, let rowLast = selectedRow.last else { return nil }
        let barTop = (selectedRow.map(\.rect.minY).min() ?? rowFirst.rect.minY) + 6
        let barBottom = max(barTop + 24, (selectedRow.map(\.rect.maxY).max() ?? rowFirst.rect.maxY) - 28)

        for (i, item) in selectedRow.enumerated() where point.x < item.rect.midX {
            let x = i > 0 ? (selectedRow[i - 1].rect.maxX + item.rect.minX) * 0.5 : item.rect.minX - 10
            return GridDropTarget(slot: item.index, indicatorX: x, indicatorMinY: barTop, indicatorMaxY: barBottom)
        }
        return GridDropTarget(
            slot: min(pageCount, rowLast.index + 1),
            indicatorX: rowLast.rect.maxX + 10,
            indicatorMinY: barTop,
            indicatorMaxY: barBottom
        )
    }
}

public enum PageDragReflow {
    public static func previewOrder(pageCount: Int, moving: [Int], to destinationSlot: Int) -> [Int] {
        PageOrderMath.previewOrder(pageCount: pageCount, moving: moving, to: destinationSlot)
    }

    public static func liveOffsets(
        pageCount: Int,
        moving: [Int],
        to destinationSlot: Int,
        baseFrames: [Int: CGRect],
        isGrid: Bool
    ) -> [Int: CGSize] {
        guard pageCount > 1, !moving.isEmpty else { return [:] }
        let movingSet = Set(moving)
        let order = PageOrderMath.previewOrder(pageCount: pageCount, moving: moving, to: destinationSlot)
        var newIndexByPage: [Int: Int] = Dictionary(minimumCapacity: order.count)
        for (slotIdx, pageIdx) in order.enumerated() { newIndexByPage[pageIdx] = slotIdx }

        let hs = baseFrames.values.map(\.height).filter { $0 > 1 }
        let avgHeight: CGFloat = hs.isEmpty ? 210 : hs.reduce(0, +) / CGFloat(hs.count)

        var offsets: [Int: CGSize] = [:]
        for pageIdx in 0..<pageCount where !movingSet.contains(pageIdx) {
            guard let targetSlot = newIndexByPage[pageIdx], targetSlot != pageIdx else { continue }
            if let src = baseFrames[pageIdx], let dst = baseFrames[targetSlot] {
                offsets[pageIdx] = CGSize(width: dst.minX - src.minX, height: dst.minY - src.minY)
            } else if !isGrid {
                offsets[pageIdx] = CGSize(width: 0, height: CGFloat(targetSlot - pageIdx) * avgHeight)
            }
        }
        return offsets
    }

    public static func landingGapRect(
        pageCount: Int,
        moving: [Int],
        to destinationSlot: Int,
        baseFrames: [Int: CGRect]
    ) -> CGRect? {
        let valid = PageOrderMath.validSorted(moving, count: pageCount)
        guard !valid.isEmpty else { return nil }
        let insertAt = PageOrderMath.insertionIndex(count: pageCount, validSorted: valid, destinationSlot: destinationSlot)
        return baseFrames[insertAt]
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
        for i in 0..<(sorted.count - 1) where x < sorted[i + 1].value.midX {
            return sorted[i].key + 1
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
        let order = PageOrderMath.previewOrder(pageCount: count, moving: [movingIndex], to: destinationSlot)
        var cursorX = baseFrames[0]?.minX ?? (baseFrames.values.map(\.minX).min() ?? 0)
        var result: [Int: CGFloat] = Dictionary(minimumCapacity: order.count)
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
            count: count, movingIndex: movingIndex, to: destinationSlot, baseFrames: baseFrames, spacing: spacing
        )
        var offsets: [Int: CGFloat] = [:]
        for idx in 0..<count where idx != movingIndex {
            guard let src = baseFrames[idx], let targetMinX = targets[idx] else { continue }
            let dx = targetMinX - src.minX
            if abs(dx) > 0.25 { offsets[idx] = dx }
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
        guard let dragged = baseFrames[movingIndex] else { return nil }
        let targets = targetMinXByIndex(
            count: count, movingIndex: movingIndex, to: destinationSlot, baseFrames: baseFrames, spacing: spacing
        )
        guard let x = targets[movingIndex] else { return nil }
        return CGRect(x: x, y: dragged.minY, width: dragged.width, height: dragged.height)
    }
}

// MARK: - PDF Page Clipboard & Page Operations

@MainActor
public final class PDFPageClipboard: ObservableObject {
    public static let shared = PDFPageClipboard()
    @Published public private(set) var copiedPageCount: Int = 0
    public private(set) var copiedPagesData: Data?

    public var hasPages: Bool { copiedPagesData != nil && copiedPageCount > 0 }

    @discardableResult
    public func copy(pages: [PDFPage]) -> Bool {
        guard !pages.isEmpty else { return false }
        let tempDoc = PDFDocument()
        for (idx, page) in pages.enumerated() {
            if let copyPage = page.copy() as? PDFPage { tempDoc.insert(copyPage, at: idx) }
        }
        guard tempDoc.pageCount > 0, let data = tempDoc.dataRepresentation() else { return false }
        copiedPagesData = data
        copiedPageCount = tempDoc.pageCount
        return true
    }

    public func makePagesForPaste() -> [PDFPage] {
        guard let data = copiedPagesData, let doc = PDFDocument(data: data) else { return [] }
        return (0..<doc.pageCount).compactMap { doc.page(at: $0) }
    }
}

public enum PDFPageOperations {
    public static func makeBlankPage(matching referencePage: PDFPage?) -> PDFPage? {
        let size = referencePage?.bounds(for: .mediaBox).size ?? CGSize(width: 595.28, height: 841.89)
        let data = NSMutableData()
        var mediaBox = CGRect(origin: .zero, size: size)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else { return nil }
        ctx.beginPDFPage(nil)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(mediaBox)
        ctx.endPDFPage()
        ctx.closePDF()
        return PDFDocument(data: data as Data)?.page(at: 0)
    }

    public static func moveChangesOrder(pageCount: Int, selectedIndices: [Int], to destinationSlot: Int) -> Bool {
        PageOrderMath.moveChangesOrder(pageCount: pageCount, selectedIndices: selectedIndices, to: destinationSlot)
    }

    @discardableResult
    public static func reorderPages(in doc: PDFDocument, selectedIndices: [Int], to destinationSlot: Int) -> [Int] {
        let valid = PageOrderMath.validSorted(selectedIndices, count: doc.pageCount)
        guard !valid.isEmpty else { return [] }
        let insertAt = PageOrderMath.insertionIndex(count: doc.pageCount, validSorted: valid, destinationSlot: destinationSlot)
        let movingPages = valid.compactMap { doc.page(at: $0) }
        guard movingPages.count == valid.count else { return valid }
        for idx in valid.reversed() { doc.removePage(at: idx) }
        for (offset, page) in movingPages.enumerated() { doc.insert(page, at: insertAt + offset) }
        return (0..<movingPages.count).map { insertAt + $0 }
    }

    public static func extractDocument(from doc: PDFDocument, indices: [Int]) -> PDFDocument? {
        let valid = PageOrderMath.validSorted(indices, count: doc.pageCount)
        guard !valid.isEmpty else { return nil }
        let out = PDFDocument()
        for (outIdx, srcIdx) in valid.enumerated() {
            if let page = doc.page(at: srcIdx)?.copy() as? PDFPage { out.insert(page, at: outIdx) }
        }
        return out.pageCount > 0 ? out : nil
    }
}
