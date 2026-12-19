import Foundation

/// Immutable viewport anchor stored in the Back/Forward navigation history stack.
public struct ViewportJumpPoint: Equatable, Sendable {
    public let pageIndex: Int
    public let pointX: Double
    public let pointY: Double
    public let scaleFactor: Double
    public let autoScales: Bool

    public init(
        pageIndex: Int,
        pointX: Double,
        pointY: Double,
        scaleFactor: Double,
        autoScales: Bool
    ) {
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
///
/// Formal Invariants:
/// - `backStack.count <= maxDepth` and `forwardStack.count <= maxDepth` at all times.
/// - Recording a new jump clears `forwardStack` (standard browser/IDE history semantics).
/// - Going Back then Forward with the same current anchor is an exact inverse (round-trip preservation).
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
        case navigation
        case outline
        case view
        case research
        case file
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

/// Pure deterministic matcher and ranker for `⌘K` Quick Command Palette.
public enum CommandPaletteMatcher {
    /// Parses direct page-jump queries such as `"42"`, `"p42"`, `"p 42"`, or `"page 42"`.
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
        guard !stripped.isEmpty, stripped.allSatisfy(\.isNumber), let page = Int(stripped) else {
            return nil
        }
        guard page >= 1 && page <= pageCount else { return nil }
        return page
    }

    /// Filters and deterministically ranks items by match quality (exact prefix > word boundary > substring > keyword > fuzzy).
    public static func filterAndRank(
        query rawQuery: String,
        items: [CommandPaletteItem],
        limit: Int = 20
    ) -> [CommandPaletteItem] {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else {
            return Array(items.prefix(max(0, limit)))
        }

        var scored: [(item: CommandPaletteItem, score: Int, originalIndex: Int)] = []
        scored.reserveCapacity(items.count)

        for (index, item) in items.enumerated() {
            if let score = score(query: query, item: item) {
                scored.append((item, score, index))
            }
        }

        scored.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.originalIndex < rhs.originalIndex
        }
        return scored.prefix(max(0, limit)).map(\.item)
    }

    private static func score(query: String, item: CommandPaletteItem) -> Int? {
        let title = item.title.lowercased()
        let subtitle = item.subtitle.lowercased()

        if title == query { return 1200 }
        if title.hasPrefix(query) { return 1000 - min(200, title.count - query.count) }
        if title.contains(" \(query)") || title.contains("-\(query)") || title.contains("/\(query)") {
            return 750
        }
        if title.contains(query) { return 550 }

        for kw in item.keywords {
            let lkw = kw.lowercased()
            if lkw == query { return 500 }
            if lkw.hasPrefix(query) { return 420 }
            if lkw.contains(query) { return 320 }
        }

        if !subtitle.isEmpty, subtitle.contains(query) {
            return 260
        }

        if let fuzzy = fuzzySubsequenceScore(query: query, target: title) {
            return fuzzy
        }
        return nil
    }

    private static func fuzzySubsequenceScore(query: String, target: String) -> Int? {
        var qIdx = query.startIndex
        var tIdx = target.startIndex
        var gaps = 0
        var matchedAny = false

        while qIdx < query.endIndex && tIdx < target.endIndex {
            if query[qIdx] == target[tIdx] {
                matchedAny = true
                qIdx = query.index(after: qIdx)
            } else if matchedAny {
                gaps += 1
            }
            tIdx = target.index(after: tIdx)
        }
        guard qIdx == query.endIndex else { return nil }
        return max(10, 180 - gaps * 3)
    }
}
