import AppKit
import Foundation
import PDFKit

/// Shared in-app clipboard for copying & pasting PDF pages across Vellum windows/tabs.
@MainActor
public final class PDFPageClipboard {
    public static let shared = PDFPageClipboard()
    public private(set) var copiedPagesData: Data?
    public private(set) var copiedPageCount: Int = 0

    public var hasPages: Bool {
        copiedPagesData != nil && copiedPageCount > 0
    }

    public func copy(pages: [PDFPage]) {
        guard !pages.isEmpty else { return }
        let tempDoc = PDFDocument()
        for (idx, page) in pages.enumerated() {
            if let copyPage = page.copy() as? PDFPage {
                tempDoc.insert(copyPage, at: idx)
            }
        }
        guard tempDoc.pageCount > 0, let data = tempDoc.dataRepresentation() else { return }
        self.copiedPagesData = data
        self.copiedPageCount = tempDoc.pageCount
    }

    public func makePagesForPaste() -> [PDFPage] {
        guard let data = copiedPagesData, let doc = PDFDocument(data: data) else { return [] }
        return (0..<doc.pageCount).compactMap { doc.page(at: $0) }
    }
}

/// Core PDF Expert-style page manipulation operations (Insert Blank, Append PDF, Rotate,
/// Copy/Paste, Extract, Delete, and Drag Reorder).
public enum PDFPageOperations {
    /// Creates a crisp white blank PDFPage matching the reference page's mediaBox (default A4).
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

    /// Reorders `selectedIndices` (sorted ascending) to land at `destinationIndex` (0...pageCount).
    /// Returns the new sorted indices of the moved pages.
    @discardableResult
    public static func reorderPages(
        in doc: PDFDocument,
        selectedIndices: [Int],
        to destinationIndex: Int
    ) -> [Int] {
        let valid = Array(Set(selectedIndices.filter { $0 >= 0 && $0 < doc.pageCount })).sorted()
        guard !valid.isEmpty else { return [] }

        let targetClamped = max(0, min(doc.pageCount, destinationIndex))
        let removedBeforeTarget = valid.filter { $0 < targetClamped }.count
        let insertAt = max(0, min(doc.pageCount - valid.count, targetClamped - removedBeforeTarget))

        // Extract page references in original order
        let movingPages: [PDFPage] = valid.compactMap { doc.page(at: $0) }
        guard movingPages.count == valid.count else { return valid }

        // Remove from highest index downward so lower indices stay stable
        for idx in valid.reversed() {
            doc.removePage(at: idx)
        }
        for (offset, page) in movingPages.enumerated() {
            doc.insert(page, at: insertAt + offset)
        }
        return (0..<movingPages.count).map { insertAt + $0 }
    }

    /// Builds a standalone PDFDocument containing copies of the specified sorted page indices.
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
