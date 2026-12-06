import Foundation
import PDFKit
import SwiftUI

public enum ReadingAppearance: String, CaseIterable, Identifiable {
    case original = "原色"
    case vellum = "暖羊皮纸"
    case dark = "深色护眼"

    public var id: String { rawValue }

    public var iconName: String {
        switch self {
        case .original: return "sun.max"
        case .vellum: return "doc.richtext"
        case .dark: return "moon.stars"
        }
    }
}

public enum DisplayLayoutMode: String, CaseIterable, Identifiable {
    case continuous = "连续滚动"
    case singlePage = "单页"
    case twoUp = "双页对照"

    public var id: String { rawValue }

    public var pdfDisplayMode: PDFDisplayMode {
        switch self {
        case .continuous: return .singlePageContinuous
        case .singlePage: return .singlePage
        case .twoUp: return .twoUpContinuous
        }
    }

    public var iconName: String {
        switch self {
        case .continuous: return "scroll"
        case .singlePage: return "doc"
        case .twoUp: return "book.pages"
        }
    }

    public static func from(raw: Int) -> DisplayLayoutMode {
        switch PDFDisplayMode(rawValue: raw) {
        case .singlePage: return .singlePage
        case .twoUp, .twoUpContinuous: return .twoUp
        default: return .continuous
        }
    }
}

public enum SidebarTab: String, CaseIterable, Identifiable {
    case thumbnails = "缩略图"
    case outline = "目录"
    case search = "搜索"

    public var id: String { rawValue }
}

public struct OutlineNode: Identifiable {
    public let id = UUID()
    public let label: String
    public let pageLabel: String
    public let destination: PDFDestination?
    public let children: [OutlineNode]?

    public static func buildTree(from root: PDFOutline?) -> [OutlineNode] {
        guard let root else { return [] }
        return (0..<root.numberOfChildren).compactMap { idx in
            guard let child = root.child(at: idx) else { return nil }
            return makeNode(child)
        }
    }

    private static func makeNode(_ item: PDFOutline) -> OutlineNode {
        let title = (item.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let dest = item.destination ?? (item.action as? PDFActionGoTo)?.destination
        let pageLabel = dest?.page?.label ?? ""
        let kids: [OutlineNode] = (0..<item.numberOfChildren).compactMap { idx in
            guard let c = item.child(at: idx) else { return nil }
            return makeNode(c)
        }
        return OutlineNode(
            label: title.isEmpty ? "（无标题）" : title,
            pageLabel: pageLabel,
            destination: dest,
            children: kids.isEmpty ? nil : kids
        )
    }
}

public struct SearchHit: Identifiable {
    public let id = UUID()
    public let selection: PDFSelection
    public let pageIndex: Int
    public let pageLabel: String
    public let snippet: String
}

@MainActor
public final class ReaderState: ObservableObject {
    @Published public var fileURL: URL?
    @Published public var document: PDFDocument?
    @Published public var currentPageIndex: Int = 0
    @Published public var pageCount: Int = 0
    @Published public var scalePercent: Int = 100
    @Published public var displayLayout: DisplayLayoutMode = .continuous
    @Published public var appearance: ReadingAppearance = .original
    @Published public var sidebarTab: SidebarTab = .thumbnails
    @Published public var showSidebar: Bool = true
    @Published public var outlineNodes: [OutlineNode] = []

    // Search
    @Published public var searchQuery: String = ""
    @Published public var searchHits: [SearchHit] = []
    @Published public var activeSearchIndex: Int = 0
    @Published public var showSearchBar: Bool = false

    // Hot-reload & status toast
    @Published public var statusMessage: String?
    @Published public var reloadTriggerCount: Int = 0
    @Published public var pdfViewAttachToken: Int = 0

    // Weak reference to active PDFView for toolbar actions & exact position capture
    public weak var pdfView: PDFView?
    public var pendingRestorePosition: SavedPosition?

    private var watcher: PDFFileWatcher?
    private var statusDismissTask: DispatchWorkItem?
    private var searchTask: Task<Void, Never>?

    public init() {
        if let savedApp = UserDefaults.standard.string(forKey: "vellum.appearance"),
           let mode = ReadingAppearance(rawValue: savedApp) {
            self.appearance = mode
        }
    }

    public func setAppearance(_ mode: ReadingAppearance) {
        appearance = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "vellum.appearance")
    }

    public func openFile(_ url: URL) {
        let canonicalNew = url.standardizedFileURL.resolvingSymlinksInPath().path
        if let current = fileURL,
           current.standardizedFileURL.resolvingSymlinksInPath().path == canonicalNew,
           document != nil {
            // Ignore duplicate open events (e.g. AppDelegate.open + SwiftUI onOpenURL firing together)
            return
        }

        // Save previous file's position before switching
        saveCurrentPosition(immediate: true)

        guard let doc = PDFDocument(url: url), doc.pageCount > 0 else {
            showToast("无法打开 PDF 文件")
            return
        }

        let saved = PositionStore.shared.position(for: url)
        self.pendingRestorePosition = saved
        if let saved {
            self.displayLayout = DisplayLayoutMode.from(raw: saved.displayModeRaw)
        }

        self.fileURL = url
        self.document = doc
        self.pageCount = doc.pageCount
        self.currentPageIndex = min(saved?.pageIndex ?? 0, max(0, doc.pageCount - 1))
        self.outlineNodes = OutlineNode.buildTree(from: doc.outlineRoot)
        self.searchHits = []
        self.searchQuery = ""
        NSDocumentController.shared.noteNewRecentDocumentURL(url)

        startWatching(url)
    }

    private func startWatching(_ url: URL) {
        watcher?.stop()
        let w = PDFFileWatcher(url: url) { [weak self] in
            Task { @MainActor in
                self?.reloadCurrentDocumentPreservingPosition()
            }
        }
        w.start()
        self.watcher = w
    }

    /// Reloads the on-disk PDF after re-compilation while preserving exact page,
    /// viewport top-left coordinate, and zoom factor without flickering back to page 1.
    public func reloadCurrentDocumentPreservingPosition() {
        guard let url = fileURL else { return }
        guard let newDoc = PDFDocument(url: url), newDoc.pageCount > 0 else {
            return
        }

        let snapshot = captureViewportSnapshot()
        self.pendingRestorePosition = snapshot
        self.document = newDoc
        self.pageCount = newDoc.pageCount
        self.outlineNodes = OutlineNode.buildTree(from: newDoc.outlineRoot)
        self.reloadTriggerCount += 1

        if !searchQuery.isEmpty {
            performSearch(searchQuery)
        }
        showToast("PDF 已更新 · 已保持原位置")
    }

    public func captureViewportSnapshot() -> SavedPosition? {
        guard let pdfView, let doc = pdfView.document else {
            return nil
        }
        let topCenter = NSPoint(x: pdfView.bounds.midX, y: max(0, pdfView.bounds.height - 24))
        guard let page = pdfView.page(for: topCenter, nearest: true) ?? pdfView.currentPage else {
            return nil
        }
        let pageIdx = doc.index(for: page)
        let visibleInPage = pdfView.convert(pdfView.bounds, to: page)
        let pageBounds = page.bounds(for: pdfView.displayBox)
        let clampedX = min(max(visibleInPage.minX, pageBounds.minX), pageBounds.maxX)
        let clampedY = min(max(visibleInPage.maxY, pageBounds.minY), pageBounds.maxY)
        return SavedPosition(
            pageIndex: pageIdx,
            pointX: Double(clampedX),
            pointY: Double(clampedY),
            scaleFactor: Double(pdfView.scaleFactor),
            autoScales: pdfView.autoScales,
            displayModeRaw: displayLayout.pdfDisplayMode.rawValue
        )
    }

    public func saveCurrentPosition(immediate: Bool = false) {
        guard let url = fileURL, let snap = captureViewportSnapshot() else { return }
        PositionStore.shared.save(snap, for: url, immediate: immediate)
    }

    public func jumpToPage(_ oneBasedPage: Int) {
        guard let pdfView, let doc = pdfView.document else { return }
        let idx = max(0, min(doc.pageCount - 1, oneBasedPage - 1))
        if let page = doc.page(at: idx) {
            pdfView.go(to: page)
        }
    }

    public func goToPreviousPage() {
        pdfView?.goToPreviousPage(nil)
    }

    public func goToNextPage() {
        pdfView?.goToNextPage(nil)
    }

    public func zoomIn() {
        guard let pdfView else { return }
        pdfView.autoScales = false
        pdfView.scaleFactor = min(pdfView.maxScaleFactor, pdfView.scaleFactor * 1.15)
        scalePercent = Int((pdfView.scaleFactor * 100).rounded())
        saveCurrentPosition()
    }

    public func zoomOut() {
        guard let pdfView else { return }
        pdfView.autoScales = false
        pdfView.scaleFactor = max(pdfView.minScaleFactor, pdfView.scaleFactor / 1.15)
        scalePercent = Int((pdfView.scaleFactor * 100).rounded())
        saveCurrentPosition()
    }

    public func zoomToFit() {
        guard let pdfView else { return }
        pdfView.autoScales = true
        scalePercent = Int((pdfView.scaleFactor * 100).rounded())
        saveCurrentPosition()
    }

    public func zoomActualSize() {
        guard let pdfView else { return }
        pdfView.autoScales = false
        pdfView.scaleFactor = 1.0
        scalePercent = 100
        saveCurrentPosition()
    }

    public func performSearch(_ query: String) {
        searchTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let doc = document else {
            searchHits = []
            activeSearchIndex = 0
            pdfView?.highlightedSelections = nil
            return
        }

        let selections = doc.findString(trimmed, withOptions: [.caseInsensitive])
        var hits: [SearchHit] = []
        for sel in selections.prefix(250) {
            guard let page = sel.pages.first else { continue }
            let idx = doc.index(for: page)
            let extended = (sel.copy() as? PDFSelection) ?? sel
            extended.extendForLineBoundaries()
            let snippet = (extended.string ?? sel.string ?? trimmed)
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            hits.append(SearchHit(
                selection: sel,
                pageIndex: idx,
                pageLabel: page.label ?? "\(idx + 1)",
                snippet: String(snippet.prefix(110))
            ))
        }
        searchHits = hits
        activeSearchIndex = 0
        pdfView?.highlightedSelections = hits.map(\.selection)
        if let first = hits.first {
            selectSearchHit(at: 0, focus: first)
        }
    }

    public func selectSearchHit(at index: Int, focus: SearchHit? = nil) {
        guard !searchHits.isEmpty else { return }
        let safe = (index % searchHits.count + searchHits.count) % searchHits.count
        activeSearchIndex = safe
        let hit = focus ?? searchHits[safe]
        pdfView?.setCurrentSelection(hit.selection, animate: true)
        pdfView?.go(to: hit.selection)
    }

    public func nextSearchHit() {
        selectSearchHit(at: activeSearchIndex + 1)
    }

    public func previousSearchHit() {
        selectSearchHit(at: activeSearchIndex - 1)
    }

    public func showToast(_ text: String) {
        statusMessage = text
        statusDismissTask?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                withAnimation(.easeOut(duration: 0.25)) {
                    self?.statusMessage = nil
                }
            }
        }
        statusDismissTask = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: item)
    }
}
