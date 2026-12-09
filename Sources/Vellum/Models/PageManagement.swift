import AppKit
import Foundation
import PDFKit

/// Observable cross-tab/cross-window PDF page clipboard so Paste buttons & menus update immediately.
@MainActor
public final class PDFPageClipboard: ObservableObject {
    public static let shared = PDFPageClipboard()
    @Published public private(set) var copiedPageCount: Int = 0
    public private(set) var copiedPagesData: Data?

    public var hasPages: Bool {
        copiedPagesData != nil && copiedPageCount > 0
    }

    @discardableResult
    public func copy(pages: [PDFPage]) -> Bool {
        guard !pages.isEmpty else { return false }
        let tempDoc = PDFDocument()
        for (idx, page) in pages.enumerated() {
            if let copyPage = page.copy() as? PDFPage {
                tempDoc.insert(copyPage, at: idx)
            }
        }
        guard tempDoc.pageCount > 0, let data = tempDoc.dataRepresentation() else { return false }
        self.copiedPagesData = data
        self.copiedPageCount = tempDoc.pageCount
        return true
    }

    public func makePagesForPaste() -> [PDFPage] {
        guard let data = copiedPagesData, let doc = PDFDocument(data: data) else { return [] }
        return (0..<doc.pageCount).compactMap { doc.page(at: $0) }
    }
}

/// Core PDF Expert-style page manipulation operations (Insert Blank, Append PDF, Rotate,
/// Copy/Paste, Extract, Delete, and Drag Reorder including drop-at-end).
public enum PDFPageOperations {
    public static func makeBlankPage(matching referencePage: PDFPage?) -> PDFPage? {
        let size = referencePage?.bounds(for: .mediaBox).size ?? CGSize(width: 595.28, height: 841.89)
        let data = NSMutableData()
        var mediaBox = CGRect(origin: .zero, size: size)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            return nil
        }
        ctx.beginPDFPage(nil)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(mediaBox)
        ctx.endPDFPage()
        ctx.closePDF()
        guard let tempDoc = PDFDocument(data: data as Data) else { return nil }
        return tempDoc.page(at: 0)
    }

    /// Returns `true` iff moving `selectedIndices` to `destinationSlot` (`0...pageCount`) actually alters page order.
    public static func moveChangesOrder(
        pageCount: Int,
        selectedIndices: [Int],
        to destinationSlot: Int
    ) -> Bool {
        let valid = Array(Set(selectedIndices.filter { $0 >= 0 && $0 < pageCount })).sorted()
        guard !valid.isEmpty, pageCount > 1 else { return false }
        let targetClamped = max(0, min(pageCount, destinationSlot))
        let removedBeforeTarget = valid.filter { $0 < targetClamped }.count
        let insertAt = max(0, min(pageCount - valid.count, targetClamped - removedBeforeTarget))
        var order = Array(0..<pageCount)
        for idx in valid.reversed() {
            order.remove(at: idx)
        }
        order.insert(contentsOf: valid, at: insertAt)
        return order != Array(0..<pageCount)
    }

    /// Reorders `selectedIndices` (sorted ascending) to land at `destinationSlot` (`0...doc.pageCount`).
    /// Pass `destinationSlot == doc.pageCount` to move pages to the very end of the document.
    @discardableResult
    public static func reorderPages(
        in doc: PDFDocument,
        selectedIndices: [Int],
        to destinationSlot: Int
    ) -> [Int] {
        let valid = Array(Set(selectedIndices.filter { $0 >= 0 && $0 < doc.pageCount })).sorted()
        guard !valid.isEmpty else { return [] }

        let targetClamped = max(0, min(doc.pageCount, destinationSlot))
        let removedBeforeTarget = valid.filter { $0 < targetClamped }.count
        let insertAt = max(0, min(doc.pageCount - valid.count, targetClamped - removedBeforeTarget))

        let movingPages: [PDFPage] = valid.compactMap { doc.page(at: $0) }
        guard movingPages.count == valid.count else { return valid }

        for idx in valid.reversed() {
            doc.removePage(at: idx)
        }
        for (offset, page) in movingPages.enumerated() {
            doc.insert(page, at: insertAt + offset)
        }
        return (0..<movingPages.count).map { insertAt + $0 }
    }

    public static func extractDocument(from doc: PDFDocument, indices: [Int]) -> PDFDocument? {
        let valid = Array(Set(indices.filter { $0 >= 0 && $0 < doc.pageCount })).sorted()
        guard !valid.isEmpty else { return nil }
        let out = PDFDocument()
        for (outIdx, srcIdx) in valid.enumerated() {
            if let page = doc.page(at: srcIdx)?.copy() as? PDFPage {
                out.insert(page, at: outIdx)
            }
        }
        return out.pageCount > 0 ? out : nil
    }
}
