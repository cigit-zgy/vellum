import Combine
import Foundation

public struct StoredBookmark: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var pageIndex: Int
    public var title: String?
    public var updatedAt: Date

    public init(id: UUID = UUID(), pageIndex: Int, title: String? = nil, updatedAt: Date = Date()) {
        self.id = id
        self.pageIndex = pageIndex
        self.title = title
        self.updatedAt = updatedAt
    }

    public func displayTitle(defaultLabel: String) -> String {
        let custom = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return custom.isEmpty ? defaultLabel : custom
    }
}

@MainActor
public final class BookmarkStore: ObservableObject {
    public static let shared = BookmarkStore()
    @Published public private(set) var revision = 0

    private let store = DebouncedDocumentMapStore<[StoredBookmark]>(
        filename: "bookmarks.json",
        sanitizeLoaded: { decoded in
            var seen = Set<UUID>()
            var clean: [String: [StoredBookmark]] = [:]
            for (key, list) in decoded {
                let valid = BookmarkStore.sorted(list.filter { $0.pageIndex >= 0 && seen.insert($0.id).inserted })
                if !valid.isEmpty { clean[key] = valid }
            }
            return clean
        },
        recencyDate: { $0.map(\.updatedAt).max() ?? .distantPast }
    )

    private init() {}

    public func bookmarks(for url: URL) -> [StoredBookmark] {
        store.value(for: url) ?? []
    }

    @discardableResult
    public func add(for url: URL, pageIndex: Int, title: String? = nil) -> StoredBookmark? {
        let key = store.canonicalKey(for: url)
        let current = store.entries[key] ?? []
        guard pageIndex >= 0, !current.contains(where: { $0.pageIndex == pageIndex }) else { return nil }
        let bookmark = StoredBookmark(pageIndex: pageIndex, title: title)
        commit(Self.sorted(current + [bookmark]), for: key)
        return bookmark
    }

    public func remove(id: UUID, for url: URL) {
        let key = store.canonicalKey(for: url)
        guard let list = store.entries[key], list.contains(where: { $0.id == id }) else { return }
        commit(list.filter { $0.id != id }, for: key)
    }

    public func rename(id: UUID, to title: String, for url: URL) {
        let key = store.canonicalKey(for: url)
        guard var list = store.entries[key], let index = list.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let newTitle = trimmed.isEmpty ? nil : trimmed
        guard list[index].title != newTitle else { return }
        list[index].title = newTitle
        commit(list, for: key)
    }

    public func replace(_ list: [StoredBookmark], for url: URL) {
        commit(Self.sorted(list), for: store.canonicalKey(for: url))
    }

    public func saveNow() {
        store.flushNow()
    }

    private static func sorted(_ list: [StoredBookmark]) -> [StoredBookmark] {
        list.sorted { $0.pageIndex != $1.pageIndex ? $0.pageIndex < $1.pageIndex : $0.updatedAt < $1.updatedAt }
    }

    private func commit(_ list: [StoredBookmark], for key: String) {
        let next = list.isEmpty ? nil : list
        guard store.entries[key] != next else { return }
        store.setValue(next, forKey: key)
        revision &+= 1
    }
}
