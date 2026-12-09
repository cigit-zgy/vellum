import Combine
import Foundation

/// A page bookmark kept by Vellum itself — never written into the PDF, so bookmarking
/// never makes a document "edited".
public struct StoredBookmark: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    /// Zero-based page index at the time of the last read.
    public var pageIndex: Int
    /// Custom title, or nil to show the default "Page N" label.
    public var title: String?
    public var updatedAt: Date

    public init(id: UUID = UUID(), pageIndex: Int, title: String? = nil, updatedAt: Date = Date()) {
        self.id = id
        self.pageIndex = pageIndex
        self.title = title
        self.updatedAt = updatedAt
    }

    /// Title shown in the sidebar: the custom one, otherwise the page-based default.
    public func displayTitle(defaultLabel: String) -> String {
        let custom = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return custom.isEmpty ? defaultLabel : custom
    }
}

/// Persists per-document page bookmarks in ~/Library/Application Support/Vellum/bookmarks.json
/// (canonical path → bookmarks), mirroring `PositionStore`.
@MainActor
public final class BookmarkStore: ObservableObject {
    public static let shared = BookmarkStore()

    /// Changes whenever the in-memory bookmarks of any document change.
    @Published public private(set) var revision = 0

    private let fileURL: URL
    private var entries: [String: [StoredBookmark]] = [:]
    private var saveWorkItem: DispatchWorkItem?

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("Vellum", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent("bookmarks.json")
        load()
    }

    private func canonicalKey(for url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    // MARK: Read

    /// Bookmarks for `url`, ordered by page.
    public func bookmarks(for url: URL) -> [StoredBookmark] {
        entries[canonicalKey(for: url)] ?? []
    }

    // MARK: Write

    /// Adds a bookmark for `pageIndex`; nil when that page already has one.
    @discardableResult
    public func add(for url: URL, pageIndex: Int, title: String? = nil) -> StoredBookmark? {
        let key = canonicalKey(for: url)
        guard pageIndex >= 0, !(entries[key] ?? []).contains(where: { $0.pageIndex == pageIndex }) else {
            return nil
        }
        let bookmark = StoredBookmark(pageIndex: pageIndex, title: title)
        commit(Self.sorted((entries[key] ?? []) + [bookmark]), for: key)
        return bookmark
    }

    public func remove(id: UUID, for url: URL) {
        let key = canonicalKey(for: url)
        guard let list = entries[key], list.contains(where: { $0.id == id }) else { return }
        commit(list.filter { $0.id != id }, for: key)
    }

    /// Sets a custom title; an empty title falls back to the page-based default.
    public func rename(id: UUID, to title: String, for url: URL) {
        let key = canonicalKey(for: url)
        guard var list = entries[key], let index = list.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let newTitle = trimmed.isEmpty ? nil : trimmed
        guard list[index].title != newTitle else { return }
        list[index].title = newTitle
        commit(list, for: key)
    }

    /// Replaces the whole list, e.g. with new page indexes after a page edit.
    public func replace(_ list: [StoredBookmark], for url: URL) {
        commit(Self.sorted(list), for: canonicalKey(for: url))
    }

    /// Writes pending changes now (app termination).
    public func saveNow() {
        saveWorkItem?.cancel()
        saveWorkItem = nil
        flush()
    }

    // MARK: Persistence

    private static func sorted(_ list: [StoredBookmark]) -> [StoredBookmark] {
        list.sorted { lhs, rhs in
            lhs.pageIndex != rhs.pageIndex ? lhs.pageIndex < rhs.pageIndex : lhs.updatedAt < rhs.updatedAt
        }
    }

    private func commit(_ list: [StoredBookmark], for key: String) {
        let next = list.isEmpty ? nil : list
        guard entries[key] != next else { return }
        if let next {
            entries[key] = next
        } else {
            entries[key] = nil
        }
        revision &+= 1
        scheduleSave()
    }

    private func scheduleSave() {
        saveWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor in self?.flush() }
        }
        saveWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: item)
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([String: [StoredBookmark]].self, from: data) else {
            return
        }
        var seen = Set<UUID>()
        var loaded: [String: [StoredBookmark]] = [:]
        for (key, list) in decoded {
            // Drop malformed rows and duplicate ids.
            let valid = Self.sorted(list.filter { $0.pageIndex >= 0 && seen.insert($0.id).inserted })
            if !valid.isEmpty { loaded[key] = valid }
        }
        entries = loaded
    }

    private func flush() {
        // Keep the most recent 500 documents to stay lean forever; a document is as recent as its newest bookmark.
        if entries.count > 500 {
            let newest = entries.sorted { lhs, rhs in
                (lhs.value.map(\.updatedAt).max() ?? .distantPast) > (rhs.value.map(\.updatedAt).max() ?? .distantPast)
            }
            .prefix(500)
            entries = Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) })
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(entries) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
