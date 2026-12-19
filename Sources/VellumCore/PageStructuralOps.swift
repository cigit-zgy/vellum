import Foundation
import PDFKit

/// Pure, zero-serialization in-memory page cloning & structural undo primitives.
/// Replaces synchronous `PDFDocument.dataRepresentation()` round-trips with O(k) in-memory page operations.
public enum PageStructuralOps {
    /// Clones `PDFPage` instances directly in memory without serializing to PDF byte streams.
    public static func clonePagesInMemory(_ pages: [PDFPage]) -> [PDFPage] {
        pages.compactMap { $0.copy() as? PDFPage }
    }

    /// Applies an in-place page insertion and returns the exact inserted indices for structural undo.
    @discardableResult
    public static func insertPages(_ pages: [PDFPage], into document: PDFDocument, at index: Int) -> [Int] {
        let clamped = max(0, min(document.pageCount, index))
        var inserted: [Int] = []
        for (offset, page) in pages.enumerated() {
            document.insert(page, at: clamped + offset)
            inserted.append(clamped + offset)
        }
        return inserted
    }

    /// Reverses a previous insertion structurally without reconstructing the entire PDFDocument.
    public static func undoInsertedPages(_ indices: [Int], in document: PDFDocument) {
        for idx in indices.sorted(by: >) where idx >= 0 && idx < document.pageCount && document.pageCount > 1 {
            document.removePage(at: idx)
        }
    }

    /// Rotates pages at `indices` by `deltaDegrees` (mod 360) and returns the applied indices.
    @discardableResult
    public static func rotatePages(at indices: [Int], by deltaDegrees: Int, in document: PDFDocument) -> [Int] {
        let valid = Array(Set(indices.filter { $0 >= 0 && $0 < document.pageCount })).sorted()
        for idx in valid {
            if let page = document.page(at: idx) {
                page.rotation = ((page.rotation + deltaDegrees) % 360 + 360) % 360
            }
        }
        return valid
    }
}
