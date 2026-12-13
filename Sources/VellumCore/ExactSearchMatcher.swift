import Foundation
import PDFKit

// MARK: - Outline & Search Value Types

public struct OutlineNode: Identifiable {
    /// Stable index-path id so outline expansion survives hot reloads and page edits.
    public let id: String
    public let rawLabel: String
    public let destination: PDFDestination?
    public let children: [OutlineNode]?

    public func displayLabel(english: Bool) -> String {
        rawLabel.isEmpty ? (english ? "(Untitled)" : "（无标题）") : rawLabel
    }

    public static func buildTree(from root: PDFOutline?) -> [OutlineNode] {
        guard let root else { return [] }
        var nodes: [OutlineNode] = (0..<root.numberOfChildren).compactMap { idx in
            guard let child = root.child(at: idx) else { return nil }
            return makeNode(child, path: "\(idx)")
        }
        // Unwrap single top-level wrapper node (e.g., paper title wrapping all sections).
        while nodes.count == 1, let kids = nodes[0].children, !kids.isEmpty {
            nodes = kids
        }
        return nodes
    }

    private static func makeNode(_ item: PDFOutline, path: String) -> OutlineNode {
        let title = (item.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let dest = item.destination ?? (item.action as? PDFActionGoTo)?.destination
        let kids: [OutlineNode] = (0..<item.numberOfChildren).compactMap { idx in
            guard let child = item.child(at: idx) else { return nil }
            return makeNode(child, path: "\(path)/\(idx)")
        }
        return OutlineNode(id: path, rawLabel: title, destination: dest, children: kids.isEmpty ? nil : kids)
    }
}

public struct SearchHit: Identifiable {
    public let id = UUID()
    public let selection: PDFSelection
    public let pageIndex: Int
    public let pageLabel: String
    public let snippet: String

    public init(selection: PDFSelection, pageIndex: Int, pageLabel: String, snippet: String) {
        self.selection = selection
        self.pageIndex = pageIndex
        self.pageLabel = pageLabel
        self.snippet = snippet
    }
}

// MARK: - Pure Exact-Match Search Matcher

public enum ExactSearchMatcher {
    public static func isASCIIWordUnit(_ unit: UInt16) -> Bool {
        (unit >= 48 && unit <= 57)       // 0-9
            || (unit >= 65 && unit <= 90) // A-Z
            || (unit >= 97 && unit <= 122) // a-z
            || unit == 95                 // _
    }

    /// Enforces ASCII whole-word boundaries on ASCII word edges while keeping CJK / symbol phrases literal.
    public static func matchesExactBoundaries(
        leadingText: String,
        leadingRange: NSRange,
        trailingText: String,
        trailingRange: NSRange,
        query: String
    ) -> Bool {
        guard let firstUnit = query.utf16.first, let lastUnit = query.utf16.last else { return false }
        let nsLead = leadingText as NSString
        if isASCIIWordUnit(firstUnit),
           leadingRange.location != NSNotFound,
           leadingRange.location > 0,
           leadingRange.location <= nsLead.length,
           isASCIIWordUnit(nsLead.character(at: leadingRange.location - 1)) {
            return false
        }
        let nsTrail = trailingText as NSString
        if isASCIIWordUnit(lastUnit), trailingRange.location != NSNotFound {
            let endPos = trailingRange.location + trailingRange.length
            if endPos >= 0, endPos < nsTrail.length, isASCIIWordUnit(nsTrail.character(at: endPos)) {
                return false
            }
        }
        return true
    }

    public static func selectionMatchesExact(_ sel: PDFSelection, query: String) -> Bool {
        if let raw = sel.string {
            let normalized = raw
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
            if raw != query && normalized != query { return false }
        }
        guard let firstPage = sel.pages.first, let lastPage = sel.pages.last else { return true }
        let firstCount = sel.numberOfTextRanges(on: firstPage)
        let lastCount = sel.numberOfTextRanges(on: lastPage)
        guard firstCount > 0, lastCount > 0 else { return true }
        return matchesExactBoundaries(
            leadingText: firstPage.string ?? "",
            leadingRange: sel.range(at: 0, on: firstPage),
            trailingText: lastPage.string ?? "",
            trailingRange: sel.range(at: lastCount - 1, on: lastPage),
            query: query
        )
    }
}
