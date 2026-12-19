import Foundation

/// Immutable viewport anchor stored in the Back/Forward navigation history stack.
public struct ViewportJumpPoint: Equatable, Sendable {
    public let pageIndex: Int
    public let pointX: Double
    public let pointY: Double
    public let scaleFactor: Double
    public let autoScales: Bool

    public init(pageIndex: Int, pointX: Double, pointY: Double, scaleFactor: Double, autoScales: Bool) {
        self.pageIndex = max(0, pageIndex)
        self.pointX = pointX
        self.pointY = pointY
        self.scaleFactor = scaleFactor
        self.autoScales = autoScales
    }

    public func isApproximatelyEqual(to other: ViewportJumpPoint, pointTolerance: Double = 4.0) -> Bool {
        pageIndex == other.pageIndex
            && abs(pointX - other.pointX) <= pointTolerance
            && abs(pointY - other.pointY) <= pointTolerance
    }
}

/// Pure, bounded O(1) Back/Forward viewport navigation stack (`⌘[` / `⌘]`).
public struct NavigationHistoryStack: Sendable {
    public let maxDepth: Int
    public private(set) var backStack: [ViewportJumpPoint] = []
    public private(set) var forwardStack: [ViewportJumpPoint] = []

    public init(maxDepth: Int = 100) {
        self.maxDepth = max(1, maxDepth)
    }

    public var canGoBack: Bool { !backStack.isEmpty }
    public var canGoForward: Bool { !forwardStack.isEmpty }

    public mutating func recordJump(from origin: ViewportJumpPoint) {
        if let last = backStack.last, last.isApproximatelyEqual(to: origin) {
            forwardStack.removeAll(keepingCapacity: true)
            return
        }
        backStack.append(origin)
        if backStack.count > maxDepth {
            backStack.removeFirst(backStack.count - maxDepth)
        }
        forwardStack.removeAll(keepingCapacity: true)
    }

    public mutating func goBack(current: ViewportJumpPoint) -> ViewportJumpPoint? {
        guard let target = backStack.popLast() else { return nil }
        forwardStack.append(current)
        if forwardStack.count > maxDepth {
            forwardStack.removeFirst(forwardStack.count - maxDepth)
        }
        return target
    }

    public mutating func goForward(current: ViewportJumpPoint) -> ViewportJumpPoint? {
        guard let target = forwardStack.popLast() else { return nil }
        backStack.append(current)
        if backStack.count > maxDepth {
            backStack.removeFirst(backStack.count - maxDepth)
        }
        return target
    }

    public mutating func reset() {
        backStack.removeAll(keepingCapacity: false)
        forwardStack.removeAll(keepingCapacity: false)
    }
}

/// Command entry displayed in the `⌘K` Quick Command Palette.
public struct CommandPaletteItem: Identifiable, Equatable, Sendable {
    public enum Category: String, Sendable, Equatable {
        case navigation, outline, view, research, file
    }

    public let id: String
    public let title: String
    public let subtitle: String
    public let keywords: [String]
    public let shortcut: String?
    public let iconName: String
    public let category: Category

    public init(
        id: String,
        title: String,
        subtitle: String = "",
        keywords: [String] = [],
        shortcut: String? = nil,
        iconName: String = "command",
        category: Category = .view
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.keywords = keywords
        self.shortcut = shortcut
        self.iconName = iconName
        self.category = category
    }
}

/// Pure deterministic matcher and ranker for `⌘K` Quick Command Palette using zero-allocation UTF-8 scanning.
public enum CommandPaletteMatcher {
    public static func parseDirectPageNumber(_ rawQuery: String, pageCount: Int) -> Int? {
        guard pageCount > 0 else { return nil }
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }
        let stripped: String
        if trimmed.hasPrefix("page ") {
            stripped = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
        } else if trimmed.hasPrefix("p ") {
            stripped = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        } else if trimmed.hasPrefix("p"), trimmed.count > 1 {
            stripped = String(trimmed.dropFirst(1))
        } else {
            stripped = trimmed
        }
        guard !stripped.isEmpty, stripped.allSatisfy(\.isNumber), let page = Int(stripped),
              page >= 1, page <= pageCount else {
            return nil
        }
        return page
    }

    public static func filterAndRank(
        query rawQuery: String,
        items: [CommandPaletteItem],
        limit: Int = 20
    ) -> [CommandPaletteItem] {
        PreparedCommandPaletteCatalog(items: items).filterAndRank(query: rawQuery, limit: limit)
    }

    fileprivate static func canonicalLowerUTF8(_ text: String) -> (bytes: [UInt8], charCount: Int) {
        let norm = text.precomposedStringWithCanonicalMapping.lowercased()
        return (Array(norm.utf8), norm.count)
    }

    /// Zero-allocation UTF-8 byte substring & word-boundary scan (`' '`, `'-'`, `'/'` immediately before match).
    fileprivate static func findUTF8(
        needle: [UInt8],
        in haystack: [UInt8],
        checkWordBoundaries: Bool
    ) -> (found: Bool, atPrefix: Bool, atWordBoundary: Bool) {
        let nLen = needle.count
        let hLen = haystack.count
        guard nLen > 0, nLen <= hLen else { return (false, false, false) }
        let firstByte = needle[0]
        let maxStart = hLen - nLen
        var foundAny = false

        var pos = 0
        while pos <= maxStart {
            if haystack[pos] == firstByte {
                var match = true
                var k = 1
                while k < nLen {
                    if haystack[pos + k] != needle[k] {
                        match = false
                        break
                    }
                    k += 1
                }
                if match {
                    if pos == 0 {
                        return (true, true, false)
                    }
                    foundAny = true
                    if !checkWordBoundaries {
                        return (true, false, false)
                    }
                    let prev = haystack[pos - 1]
                    if prev == 0x20 || prev == 0x2D || prev == 0x2F {
                        return (true, false, true)
                    }
                }
            }
            pos += 1
        }
        return (foundAny, false, false)
    }

    fileprivate static func scoreUTF8(
        queryBytes: [UInt8],
        queryChars: [Character],
        titleBytes: [UInt8],
        titleCharCount: Int,
        titleChars: [Character],
        subtitleBytes: [UInt8],
        keywordBytes: [[UInt8]]
    ) -> Int? {
        if titleBytes == queryBytes { return 1200 }
        let titleHit = findUTF8(needle: queryBytes, in: titleBytes, checkWordBoundaries: true)
        if titleHit.atPrefix {
            return 1000 - min(200, max(0, titleCharCount - queryChars.count))
        }
        if titleHit.atWordBoundary { return 750 }
        if titleHit.found { return 550 }

        for kw in keywordBytes {
            if kw == queryBytes { return 500 }
            let kwHit = findUTF8(needle: queryBytes, in: kw, checkWordBoundaries: false)
            if kwHit.atPrefix { return 420 }
            if kwHit.found { return 320 }
        }

        if !subtitleBytes.isEmpty, findUTF8(needle: queryBytes, in: subtitleBytes, checkWordBoundaries: false).found {
            return 260
        }

        // Fast ASCII byte fuzzy subsequence or full Unicode Character subsequence fallback
        if queryBytes.allSatisfy({ $0 < 0x80 }) {
            guard queryBytes.count <= titleBytes.count else { return nil }
            var qIdx = 0
            var gaps = 0
            var matchedAny = false
            for b in titleBytes {
                if qIdx < queryBytes.count && b == queryBytes[qIdx] {
                    matchedAny = true
                    qIdx += 1
                } else if matchedAny && qIdx < queryBytes.count {
                    gaps += 1
                }
                if qIdx == queryBytes.count { break }
            }
            return qIdx == queryBytes.count ? max(10, 180 - gaps * 3) : nil
        }

        guard queryChars.count <= titleChars.count else { return nil }
        var qIdx = 0
        var gaps = 0
        var matchedAny = false
        for ch in titleChars {
            if qIdx < queryChars.count && ch == queryChars[qIdx] {
                matchedAny = true
                qIdx += 1
            } else if matchedAny && qIdx < queryChars.count {
                gaps += 1
            }
            if qIdx == queryChars.count { break }
        }
        return qIdx == queryChars.count ? max(10, 180 - gaps * 3) : nil
    }
}

/// Pre-normalized UTF-8 `⌘K` Command Palette catalog eliminating per-keystroke Foundation CFString bridging and TOC walks.
public struct PreparedCommandPaletteCatalog: Sendable {
    private struct Entry: Sendable {
        let item: CommandPaletteItem
        let titleBytes: [UInt8]
        let titleCharCount: Int
        let titleChars: [Character]
        let subtitleBytes: [UInt8]
        let keywordBytes: [[UInt8]]
    }

    private let entries: [Entry]

    public init(items: [CommandPaletteItem]) {
        self.entries = items.map { item in
            let normTitle = item.title.precomposedStringWithCanonicalMapping.lowercased()
            let sub = CommandPaletteMatcher.canonicalLowerUTF8(item.subtitle)
            let kws = item.keywords.map { CommandPaletteMatcher.canonicalLowerUTF8($0).bytes }
            return Entry(
                item: item,
                titleBytes: Array(normTitle.utf8),
                titleCharCount: normTitle.count,
                titleChars: normTitle.utf8.allSatisfy({ $0 < 0x80 }) ? [] : Array(normTitle),
                subtitleBytes: sub.bytes,
                keywordBytes: kws
            )
        }
    }

    public func filterAndRank(
        query rawQuery: String,
        leadingItem: CommandPaletteItem? = nil,
        limit: Int = 16
    ) -> [CommandPaletteItem] {
        let maxCount = max(0, limit)
        guard maxCount > 0 else { return [] }
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            if let leadingItem {
                return [leadingItem] + entries.prefix(max(0, maxCount - 1)).map(\.item)
            }
            return entries.prefix(maxCount).map(\.item)
        }

        let normQuery = trimmed.precomposedStringWithCanonicalMapping.lowercased()
        let qBytes = Array(normQuery.utf8)
        let qChars = Array(normQuery)

        var scored: [(item: CommandPaletteItem, score: Int, order: Int)] = []
        scored.reserveCapacity(entries.count + 1)
        if let leadingItem {
            scored.append((leadingItem, 2000, -1))
        }
        for (idx, entry) in entries.enumerated() {
            if let s = CommandPaletteMatcher.scoreUTF8(
                queryBytes: qBytes,
                queryChars: qChars,
                titleBytes: entry.titleBytes,
                titleCharCount: entry.titleCharCount,
                titleChars: entry.titleChars,
                subtitleBytes: entry.subtitleBytes,
                keywordBytes: entry.keywordBytes
            ) {
                scored.append((entry.item, s, idx))
            }
        }
        scored.sort { lhs, rhs in
            lhs.score != rhs.score ? (lhs.score > rhs.score) : (lhs.order < rhs.order)
        }
        return scored.prefix(maxCount).map(\.item)
    }
}
