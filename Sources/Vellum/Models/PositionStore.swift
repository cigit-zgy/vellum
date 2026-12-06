import Foundation
import PDFKit

/// Persists per-document reading position (page index, exact page anchor point,
/// zoom scale, and display mode) in ~/Library/Application Support/Vellum/positions.json.
public struct SavedPosition: Codable, Sendable {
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

    private let fileURL: URL
    private var entries: [String: SavedPosition] = [:]
    private var saveWorkItem: DispatchWorkItem?

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("Vellum", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent("positions.json")
        load()
    }

    private func canonicalKey(for url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    public func position(for url: URL) -> SavedPosition? {
        entries[canonicalKey(for: url)]
    }

    public func save(_ pos: SavedPosition, for url: URL, immediate: Bool = false) {
        entries[canonicalKey(for: url)] = pos
        if immediate {
            saveWorkItem?.cancel()
            flush()
        } else {
            saveWorkItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                Task { @MainActor in self?.flush() }
            }
            saveWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: item)
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([String: SavedPosition].self, from: data) else {
            return
        }
        entries = decoded
    }

    private func flush() {
        // Keep the most recent 500 documents to stay lean forever
        if entries.count > 500 {
            let sorted = entries.sorted { $0.value.updatedAt > $1.value.updatedAt }.prefix(500)
            entries = Dictionary(uniqueKeysWithValues: sorted.map { ($0.key, $0.value) })
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(entries) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
