import Foundation
import PDFKit
import VellumCore

/// Shared debounced, LRU-capped (`<= 500` documents), fail-closed JSON map store for per-document metadata.
/// Externalizes storage directory via `$VELLUM_DATA_DIR` / `$XDG_DATA_HOME/vellum` before `Application Support/Vellum`.
@MainActor
final class DebouncedDocumentMapStore<Value: Codable> {
    let fileURL: URL
    private(set) var entries: [String: Value] = [:]
    private let recencyDate: (Value) -> Date
    private var saveWorkItem: DispatchWorkItem?

    init(
        filename: String,
        sanitizeLoaded: (([String: Value]) -> [String: Value])? = nil,
        recencyDate: @escaping (Value) -> Date
    ) {
        self.recencyDate = recencyDate
        let env = ProcessInfo.processInfo.environment
        let dir: URL = {
            if let custom = env["VELLUM_DATA_DIR"], !custom.isEmpty {
                return URL(fileURLWithPath: custom, isDirectory: true)
            }
            if let xdg = env["XDG_DATA_HOME"], !xdg.isEmpty {
                return URL(fileURLWithPath: xdg, isDirectory: true).appendingPathComponent("vellum", isDirectory: true)
            }
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            return appSupport.appendingPathComponent("Vellum", isDirectory: true)
        }()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent(filename)
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([String: Value].self, from: data) {
            self.entries = sanitizeLoaded?(decoded) ?? decoded
        }
    }

    func canonicalKey(for url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    func value(for url: URL) -> Value? {
        entries[canonicalKey(for: url)]
    }

    func setValue(_ value: Value?, forKey key: String, immediate: Bool = false) {
        entries[key] = value
        saveWorkItem?.cancel()
        if immediate {
            saveWorkItem = nil
            flush()
        } else {
            let item = DispatchWorkItem { [weak self] in Task { @MainActor in self?.flush() } }
            saveWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: item)
        }
    }

    func flushNow() {
        saveWorkItem?.cancel()
        saveWorkItem = nil
        flush()
    }

    private func flush() {
        if entries.count > 500 {
            let newest = entries.sorted { recencyDate($0.value) > recencyDate($1.value) }.prefix(500)
            entries = Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) })
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(entries) {
            try? VellumFileSafety.atomicWriteValidatedBytes(data, allowedExtensions: ["json"], to: fileURL)
        }
    }
}

public struct SavedPosition: Codable, Sendable {
    public var pageIndex: Int
    public var pointX: Double
    public var pointY: Double
    public var scaleFactor: Double
    public var autoScales: Bool
    public var displayModeRaw: Int
    public var updatedAt: Date

    public init(pageIndex: Int, pointX: Double, pointY: Double, scaleFactor: Double, autoScales: Bool, displayModeRaw: Int, updatedAt: Date = Date()) {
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
    private let store = DebouncedDocumentMapStore<SavedPosition>(filename: "positions.json") { $0.updatedAt }

    private init() {}

    public func position(for url: URL) -> SavedPosition? {
        store.value(for: url)
    }

    public func save(_ pos: SavedPosition, for url: URL, immediate: Bool = false) {
        store.setValue(pos, forKey: store.canonicalKey(for: url), immediate: immediate)
    }
}
