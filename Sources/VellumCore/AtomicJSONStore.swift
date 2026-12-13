import Combine
import Foundation

// MARK: - Shared Fail-Closed Atomic JSON Document Store (SSOT for PositionStore & BookmarkStore)

/// Generic canonical-path-keyed JSON persistence store with debounced atomic writes and bounded LRU eviction.
@MainActor
public final class AtomicJSONDocumentStore<Value: Codable & Equatable> {
    public let fileURL: URL
    public let maxEntries: Int
    public let debounceInterval: TimeInterval
    private let recencyDate: (Value) -> Date
    private var entries: [String: Value] = [:]
    private var saveWorkItem: DispatchWorkItem?

    public init(
        fileURL: URL,
        maxEntries: Int = 500,
        debounceInterval: TimeInterval = 0.4,
        recencyDate: @escaping (Value) -> Date,
        sanitize: (([String: Value]) -> [String: Value])? = nil
    ) {
        self.fileURL = fileURL
        self.maxEntries = max(1, maxEntries)
        self.debounceInterval = max(0, debounceInterval)
        self.recencyDate = recencyDate
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([String: Value].self, from: data) {
            self.entries = sanitize?(decoded) ?? decoded
        }
    }

    public static func defaultStorageURL(filename: String) -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return appSupport
            .appendingPathComponent("Vellum", isDirectory: true)
            .appendingPathComponent(filename)
    }

    public static func canonicalKey(for url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    public var count: Int { entries.count }

    public func value(for url: URL) -> Value? {
        entries[Self.canonicalKey(for: url)]
    }

    @discardableResult
    public func set(_ value: Value?, for url: URL, immediate: Bool = false) -> Bool {
        let key = Self.canonicalKey(for: url)
        guard entries[key] != value else { return false }
        entries[key] = value
        if immediate || debounceInterval <= 0 {
            flush()
        } else {
            scheduleSave()
        }
        return true
    }

    public func flush() {
        saveWorkItem?.cancel()
        saveWorkItem = nil
        if entries.count > maxEntries {
            let kept = entries
                .sorted { recencyDate($0.value) > recencyDate($1.value) }
                .prefix(maxEntries)
            entries = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(entries) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    private func scheduleSave() {
        saveWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor in self?.flush() }
        }
        saveWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + debounceInterval, execute: item)
    }
}

// MARK: - Reading Positions

public struct SavedPosition: Codable, Equatable, Sendable {
    public var pageIndex: Int
    public var pointX: Double
    public var pointY: Double
    public var scaleFactor: Double
    public var autoScales: Bool
    public var displayModeRaw: Int
    public var updatedAt: Date

    public init(
        pageIndex: Int,
        pointX: Double,
        pointY: Double,
        scaleFactor: Double,
        autoScales: Bool,
        displayModeRaw: Int,
        updatedAt: Date = Date()
    ) {
        self.pageIndex = pageIndex
        self.pointX = pointX
        self.pointY = pointY
        self.scaleFactor = scaleFactor
        self.autoScales = autoScales
        self.displayModeRaw = displayModeRaw
        self.updatedAt = updatedAt
    }
}

@MainActor
public final class PositionStore {
    public static let shared = PositionStore()
    private let store: AtomicJSONDocumentStore<SavedPosition>

    public init(fileURL: URL = AtomicJSONDocumentStore<SavedPosition>.defaultStorageURL(filename: "positions.json")) {
        self.store = AtomicJSONDocumentStore(fileURL: fileURL, recencyDate: \.updatedAt)
    }

    public func position(for url: URL) -> SavedPosition? { store.value(for: url) }

    public func save(_ pos: SavedPosition, for url: URL, immediate: Bool = false) {
        store.set(pos, for: url, immediate: immediate)
    }

    public func flushNow() { store.flush() }
}

// MARK: - Page Bookmarks

/// Page bookmark kept outside the PDF so bookmarking never dirties the document.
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

    private let store: AtomicJSONDocumentStore<[StoredBookmark]>

    public init(fileURL: URL = AtomicJSONDocumentStore<[StoredBookmark]>.defaultStorageURL(filename: "bookmarks.json")) {
        self.store = AtomicJSONDocumentStore(
            fileURL: fileURL,
            recencyDate: { $0.map(\.updatedAt).max() ?? .distantPast },
            sanitize: { decoded in
                var seen = Set<UUID>()
                var out: [String: [StoredBookmark]] = [:]
                for (key, list) in decoded {
                    let valid = Self.sorted(list.filter { $0.pageIndex >= 0 && seen.insert($0.id).inserted })
                    if !valid.isEmpty { out[key] = valid }
                }
                return out
            }
        )
    }

    public func bookmarks(for url: URL) -> [StoredBookmark] {
        store.value(for: url) ?? []
    }

    @discardableResult
    public func add(for url: URL, pageIndex: Int, title: String? = nil) -> StoredBookmark? {
        let current = bookmarks(for: url)
        guard pageIndex >= 0, !current.contains(where: { $0.pageIndex == pageIndex }) else { return nil }
        let bookmark = StoredBookmark(pageIndex: pageIndex, title: title)
        commit(Self.sorted(current + [bookmark]), for: url)
        return bookmark
    }

    public func remove(id: UUID, for url: URL) {
        let current = bookmarks(for: url)
        guard current.contains(where: { $0.id == id }) else { return }
        commit(current.filter { $0.id != id }, for: url)
    }

    public func rename(id: UUID, to title: String, for url: URL) {
        var list = bookmarks(for: url)
        guard let idx = list.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let next = trimmed.isEmpty ? nil : trimmed
        guard list[idx].title != next else { return }
        list[idx].title = next
        commit(list, for: url)
    }

    public func replace(_ list: [StoredBookmark], for url: URL) {
        commit(Self.sorted(list.filter { $0.pageIndex >= 0 }), for: url)
    }

    public func saveNow() { store.flush() }

    private static func sorted(_ list: [StoredBookmark]) -> [StoredBookmark] {
        list.sorted { $0.pageIndex != $1.pageIndex ? $0.pageIndex < $1.pageIndex : $0.updatedAt < $1.updatedAt }
    }

    private func commit(_ list: [StoredBookmark], for url: URL) {
        if store.set(list.isEmpty ? nil : list, for: url) {
            revision &+= 1
        }
    }
}
