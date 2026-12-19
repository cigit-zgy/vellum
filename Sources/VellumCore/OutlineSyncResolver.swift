import Foundation

/// Flattened, value-typed TOC entry for deterministic O(log N) scroll-to-outline synchronization.
public struct OutlineSyncEntry: Equatable, Sendable {
    public let id: String
    public let pageIndex: Int
    public let depth: Int

    public init(id: String, pageIndex: Int, depth: Int) {
        self.id = id
        self.pageIndex = pageIndex
        self.depth = depth
    }
}

/// Pre-indexed Table of Contents resolver.
/// Given a pre-order flattened list of outline entries (with non-decreasing page indices in standard documents),
/// resolves the active outline node for any `currentPageIndex` in O(log N) when monotonic, or falls back to
/// exact linear best-match if the PDF outline contains out-of-order jumps.
public struct OutlineSyncIndex: Equatable, Sendable {
    public let entries: [OutlineSyncEntry]
    public let isMonotonic: Bool

    public init(entries: [OutlineSyncEntry]) {
        let valid = entries.filter { $0.pageIndex >= 0 }
        self.entries = valid
        var mono = true
        if valid.count > 1 {
            for i in 1..<valid.count {
                if valid[i].pageIndex < valid[i - 1].pageIndex {
                    mono = false
                    break
                }
            }
        }
        self.isMonotonic = mono
    }

    /// Resolves the deepest/latest outline node whose target page is `<= pageIndex`.
    /// Returns `nil` if the outline is empty or `pageIndex` precedes the first outline entry.
    public func activeNodeID(for pageIndex: Int) -> String? {
        guard pageIndex >= 0, !entries.isEmpty else { return nil }

        if isMonotonic {
            var low = 0
            var high = entries.count - 1
            var best = -1
            while low <= high {
                let mid = low + (high - low) / 2
                if entries[mid].pageIndex <= pageIndex {
                    best = mid
                    low = mid + 1
                } else {
                    high = mid - 1
                }
            }
            return best >= 0 ? entries[best].id : nil
        }

        var bestEntry: OutlineSyncEntry?
        for entry in entries where entry.pageIndex <= pageIndex {
            if let current = bestEntry {
                if entry.pageIndex >= current.pageIndex {
                    bestEntry = entry
                }
            } else {
                bestEntry = entry
            }
        }
        return bestEntry?.id
    }

    /// Returns all strict ancestor path IDs for a slash-delimited outline node ID (e.g. "0/2/1" -> ["0", "0/2"]).
    /// Ensures collapsed parent sections auto-expand when scrolling into a nested subsection.
    public static func ancestorIDs(for nodeID: String) -> [String] {
        let parts = nodeID.split(separator: "/").map(String.init)
        guard parts.count > 1 else { return [] }
        var result: [String] = []
        var prefix = parts[0]
        result.append(prefix)
        for idx in 1..<(parts.count - 1) {
            prefix += "/\(parts[idx])"
            result.append(prefix)
        }
        return result
    }
}
