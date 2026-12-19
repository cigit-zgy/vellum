import AppKit
import Foundation
import PDFKit
import VellumCore

/// Module-wide alias preserving source compatibility for Views that do not import `VellumCore` directly.
public typealias PDFPageOperations = VellumCore.PageStructuralOps

/// Observable cross-tab/cross-window PDF page clipboard backed by zero-serialization in-memory page cloning.
@MainActor
public final class PDFPageClipboard: ObservableObject {
    public static let shared = PDFPageClipboard()
    @Published public private(set) var copiedPageCount: Int = 0
    private var copiedPages: [PDFPage] = []

    public var hasPages: Bool {
        !copiedPages.isEmpty && copiedPageCount > 0
    }

    @discardableResult
    public func copy(pages: [PDFPage]) -> Bool {
        let clones = PageStructuralOps.clonePagesInMemory(pages)
        guard !clones.isEmpty else { return false }
        copiedPages = clones
        copiedPageCount = clones.count
        return true
    }

    public func makePagesForPaste() -> [PDFPage] {
        PageStructuralOps.clonePagesInMemory(copiedPages)
    }
}
