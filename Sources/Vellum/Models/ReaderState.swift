import VellumCore
import AppKit
import Combine
import Foundation
import PDFKit
import SwiftUI

public enum ReadingAppearance: String, CaseIterable, Identifiable {
    case original = "原色"
    case vellum = "暖羊皮纸"
    case dark = "深色护眼"

    public var id: String { rawValue }

    public func label(english: Bool) -> String {
        switch self {
        case .original: return english ? "Original" : "原色"
        case .vellum: return english ? "Warm Vellum" : "暖羊皮纸"
        case .dark: return english ? "Smart Dark" : "深色护眼"
        }
    }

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

    public func label(english: Bool) -> String {
        switch self {
        case .continuous: return english ? "Continuous" : "连续滚动"
        case .singlePage: return english ? "Single Page" : "单页"
        case .twoUp: return english ? "Two-Page" : "双页对照"
        }
    }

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
    case thumbnails
    case outline
    case annotations
    case bookmarks
    case research

    public var id: String { rawValue }

    public func label(english: Bool) -> String {
        switch self {
        case .thumbnails: return english ? "Thumbnails" : "缩略图"
        case .outline: return english ? "Table of Contents" : "目录"
        case .annotations: return english ? "Highlights and Notes" : "高亮标记和备注"
        case .bookmarks: return english ? "Bookmarks" : "书签"
        case .research: return english ? "Research Index" : "科研索引"
        }
    }
}

public struct OutlineNode: Identifiable {
    /// Stable index-path id so List expansion state survives hot reloads and page edits.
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
        // Auto-unwrap single top-level wrapper node (e.g., paper title wrapping all sections)
        while nodes.count == 1, let kids = nodes[0].children, !kids.isEmpty {
            nodes = kids
        }
        return nodes
    }

    private static func makeNode(_ item: PDFOutline, path: String) -> OutlineNode {
        let title = (item.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let dest = item.destination ?? (item.action as? PDFActionGoTo)?.destination
        let kids: [OutlineNode] = (0..<item.numberOfChildren).compactMap { idx in
            guard let c = item.child(at: idx) else { return nil }
            return makeNode(c, path: "\(path)/\(idx)")
        }
        return OutlineNode(
            id: path,
            rawLabel: title,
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

/// Broadcasts saved PDF revisions across sibling Split View / multi-tab panes viewing the exact same file
/// so edits made in one pane immediately sync to the other pane without clobbering.
@MainActor
final class SharedDocumentSync {
    static let shared = SharedDocumentSync()

    private struct WeakListener {
        weak var state: ReaderState?
    }

    private var listeners: [WeakListener] = []

    func register(_ state: ReaderState) {
        prune()
        if !listeners.contains(where: { $0.state === state }) {
            listeners.append(WeakListener(state: state))
        }
    }

    func unregister(_ state: ReaderState) {
        listeners.removeAll { $0.state == nil || $0.state === state }
    }

    func broadcastDocumentSaved(
        canonicalPath: String,
        pdfData: Data,
        signature: PDFFileWatcher.FileSignature?,
        from senderID: UUID
    ) {
        prune()
        for entry in listeners {
            guard let target = entry.state, target.windowID != senderID else { continue }
            if target.canonicalFilePath == canonicalPath {
                target.applySiblingDocumentUpdate(pdfData: pdfData, signature: signature)
            }
        }
    }

    private func prune() {
        listeners.removeAll { $0.state == nil }
    }
}

/// Per-pane / per-tab reader state with unified chronological undo, dirty-state protection,
/// conflict-checked atomic saves, and cross-pane same-PDF synchronization.
@MainActor
public final class ReaderState: ObservableObject {
    public let windowID = UUID()

    @Published public var fileURL: URL?
    @Published public var documentKind: VellumDocumentKind = .pdf
    @Published public var document: PDFDocument?
    @Published public var assetImage: NSImage?
    @Published public var svgSourceText: String?
    @Published public var assetMetadata: ScientificAssetMetadata?
    @Published public var currentPageIndex: Int = 0

    // Researcher features (#1 Hover Peek, #7 Forward Sync, #10 Navigation History)
    @Published public var hoverPeek: HoverPeekContext? = nil
    var hoverPeekGeneration: Int = 0
    var hoverPeekWorkItem: DispatchWorkItem? = nil
    var lastHoverPeekKey: String? = nil
    var hoverLayoutPrewarmTask: Task<Void, Never>? = nil
    @Published public var forwardSyncPulseToken: Int = 0
    @Published public var forwardSyncLabel: String? = nil
    @Published public var canGoBack: Bool = false
    @Published public var canGoForward: Bool = false
    var navHistory = NavigationHistoryStack()
    var isNavigatingHistory: Bool = false

    // Phase 3: Lazy single-pass Research Index (0 ms impact on PDF open)
    @Published public var researchIndex: ResearchDocumentIndex = .empty
    @Published public var isIndexingResearch: Bool = false
    var researchIndexGeneration: Int = 0
    var indexedResearchDocGeneration: Int = -1
    var indexedResearchMutationToken: Int = -1

    public var hasLoadedContent: Bool {
        document != nil || assetImage != nil || svgSourceText != nil
    }
    @Published public var pageCount: Int = 0
    @Published public var scalePercent: Int = 100
    @Published public var displayLayout: DisplayLayoutMode
    @Published public var appearance: ReadingAppearance
    @Published public var sidebarTab: SidebarTab = .thumbnails
    @Published public var outlineNodes: [OutlineNode] = []

    // Search
    @Published public var searchQuery: String = ""
    @Published public var searchExactMatch: Bool = false
    @Published public var searchHits: [SearchHit] = []
    @Published public var activeSearchIndex: Int = 0
    @Published public var showSearchBar: Bool = false
    @Published public private(set) var hasSearchedCurrentQuery: Bool = false

    // Annotations
    @Published public var annotations: [AnnotationItem] = []
    @Published public var annotationColorFilter: AnnotationColor? = nil
    @Published public var activeMarkupKind: AnnotationKind = .highlight
    @Published public var isAreaSelectionMode: Bool = false
    @Published public var selectionPopover: SelectionPopoverContext? = nil
    @Published public var editingAnnotation: ExistingAnnotationContext? = nil
    @Published public var hasUnsavedAnnotations: Bool = false

    // Contact Sheet / Page Thumbnails Manager
    @Published public var showPageThumbnails: Bool = false
    @Published public var selectedPageIndices: Set<Int> = []
    @Published public var lastSelectedPageIndex: Int? = nil
    @Published public var pageMutationToken: Int = 0

    // Page bookmarks (kept by Vellum in `BookmarkStore`, never written into the PDF)
    @Published public var selectedBookmarkID: UUID?
    @Published public var editingBookmarkID: UUID?
    @Published public var bookmarkTitleDraft: String = ""
    /// Page object behind each bookmark of the loaded document, so a bookmark follows its page through edits.
    private var bookmarkPages: [UUID: PDFPage] = [:]
    /// Where each bookmark was before the page edit being undone (undo replaces the document object).
    private var pendingBookmarkIndexMap: [UUID: Int]?

    // Unified chronological Undo (covers both annotations and page edits)
    @Published public var canUndo: Bool = false
    private var editHistory: [DocumentUndoEntry] = []
    var documentGeneration: Int = 0

    // Status toast & reload counters
    @Published public var statusMessage: String?
    @Published public var statusIsError: Bool = false
    /// Bumped by ⌘F so an already-open find bar regains focus.
    @Published public var searchFocusToken: Int = 0
    private var lastSearchedQuery: String = ""
    private var lastSearchedExactMatch: Bool = false
    @Published public var reloadTriggerCount: Int = 0
    @Published public var pdfViewAttachToken: Int = 0

    // Weak reference to active PDFView for viewport capture & restoration
    public weak var pdfView: PDFView?
    public var pendingRestorePosition: SavedPosition?
    public var pendingSearchAfterDocumentAttach: String?

    private var watcher: PDFFileWatcher?
    private var watcherGeneration: Int = 0
    private var lastKnownDiskSignature: PDFFileWatcher.FileSignature?
    private var statusDismissTask: DispatchWorkItem?
    private var settingsCancellables: Set<AnyCancellable> = []

    public var canonicalFilePath: String? {
        fileURL?.standardizedFileURL.resolvingSymlinksInPath().path
    }

    public init(initialURL: URL? = nil) {
        let s = AppSettings.shared
        self.appearance = s.defaultAppearance
        self.displayLayout = s.defaultLayout
        SharedDocumentSync.shared.register(self)
        bindLivePreferences()
        if let initialURL {
            openFile(initialURL)
        }
    }

    /// Streams live Preferences adjustments straight onto open PDFs so every slider/picker gives instant visual feedback.
    private func bindLivePreferences() {
        let s = AppSettings.shared
        s.$defaultAppearance
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] mode in
                guard let self, self.appearance != mode else { return }
                self.appearance = mode
            }
            .store(in: &settingsCancellables)

        s.$warmthIntensity
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in
                guard let self, !AppSettings.shared.isResettingDefaults, self.document != nil else { return }
                if self.appearance != .vellum {
                    self.appearance = .vellum
                }
            }
            .store(in: &settingsCancellables)

        s.$darkContrast
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in
                guard let self, !AppSettings.shared.isResettingDefaults, self.document != nil else { return }
                if self.appearance != .dark {
                    self.appearance = .dark
                }
            }
            .store(in: &settingsCancellables)

        s.$defaultLayout
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] layout in
                guard let self, self.displayLayout != layout else { return }
                self.displayLayout = layout
            }
            .store(in: &settingsCancellables)

        s.$defaultZoomPreset
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] preset in
                guard let self, let pdfView = self.pdfView, self.document != nil else { return }
                if let fixed = preset.scaleFactor {
                    pdfView.autoScales = false
                    pdfView.scaleFactor = fixed
                    self.scalePercent = Int((fixed * 100).rounded())
                } else {
                    pdfView.autoScales = true
                    self.scalePercent = Int((pdfView.scaleFactor * 100).rounded())
                }
                self.saveCurrentPosition()
            }
            .store(in: &settingsCancellables)
    }

    public func cleanup() {
        hoverLayoutPrewarmTask?.cancel()
        hoverLayoutPrewarmTask = nil
        saveCurrentPosition(immediate: true)
        settingsCancellables.removeAll()
        watcherGeneration += 1
        watcher?.stop()
        watcher = nil
        SharedDocumentSync.shared.unregister(self)
    }

    public func setAppearance(_ mode: ReadingAppearance) {
        appearance = mode
        AppSettings.shared.defaultAppearance = mode
    }

    /// Prompts user before discarding dirty unsaved edits when auto-save is off or a previous save failed.
    /// Returns `true` if safe to proceed (either clean, saved, or user chose Discard), `false` if cancelled.
    public func confirmDiscardOrSaveIfDirty(clearDirtyOnDiscard: Bool = true) -> Bool {
        guard hasUnsavedAnnotations, document != nil else { return true }
        if AppSettings.shared.autoSaveAnnotations {
            if saveAnnotationsToPDF(silent: true) {
                return true
            }
        }
        let s = AppSettings.shared
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = s.t("文档有未保存的修改", "Unsaved Changes")
        let name = fileURL?.lastPathComponent ?? "PDF"
        alert.informativeText = s.t(
            "「\(name)」包含尚未保存的标注或页面修改。是否在继续前保存？",
            "\"\(name)\" has unsaved annotations or page edits. Do you want to save before continuing?"
        )
        alert.addButton(withTitle: s.t("保存", "Save"))
        alert.addButton(withTitle: s.t("不保存", "Don't Save"))
        alert.addButton(withTitle: s.t("取消", "Cancel"))
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return saveAnnotationsToPDF(silent: false)
        case .alertSecondButtonReturn:
            if clearDirtyOnDiscard {
                hasUnsavedAnnotations = false
            }
            return true
        default:
            return false
        }
    }

    public func openFile(_ url: URL) {
        let canonicalNew = url.standardizedFileURL.resolvingSymlinksInPath().path
        if let current = canonicalFilePath, current == canonicalNew, hasLoadedContent {
            return
        }
        guard let validated = try? VellumFileSafety.validateDocumentURL(url) else {
            let s = AppSettings.shared
            showToast(s.t("不支持的文件格式或路径不安全", "Unsupported format or unsafe file path"), isError: true)
            return
        }

        if validated.kind != .pdf {
            guard confirmDiscardOrSaveIfDirty() else { return }
            saveCurrentPosition(immediate: true)
            dismissAnnotationPopovers()
            dismissHoverPeek()
            watcher?.stop()
            watcher = nil
            self.documentGeneration += 1
            self.fileURL = validated.url
            self.documentKind = validated.kind
            self.document = nil
            self.pageCount = 1
            self.currentPageIndex = 0
            self.outlineNodes = []
            self.annotations = []
            self.searchHits = []
            self.editHistory = []
            self.canUndo = false
            self.hasUnsavedAnnotations = false
            self.navHistory.reset()
            self.canGoBack = false
            self.canGoForward = false
            self.hoverLayoutPrewarmTask?.cancel()
            self.hoverLayoutPrewarmTask = nil
            self.invalidateResearchIndex()
            self.assetMetadata = try? ScientificAssetInspector.inspect(url: validated.url)
            if validated.kind == .svg {
                self.svgSourceText = try? String(contentsOf: validated.url, encoding: .utf8)
                self.assetImage = nil
            } else if let cg = try? ScientificAssetInspector.loadRasterCGImage(from: validated.url) {
                self.assetImage = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                self.svgSourceText = nil
            } else {
                self.assetImage = nil
                self.svgSourceText = nil
            }
            NSDocumentController.shared.noteNewRecentDocumentURL(validated.url)
            return
        }

        guard let doc = PDFDocument(url: validated.url), doc.pageCount > 0 else {
            let s = AppSettings.shared
            showToast(s.t("无法打开文档", "Unable to open PDF file"), isError: true)
            return
        }
        self.documentKind = .pdf
        self.assetImage = nil
        self.svgSourceText = nil
        self.assetMetadata = nil
        self.navHistory.reset()
        self.canGoBack = false
        self.canGoForward = false
        // Only ask to discard edits once the replacement is known to open.
        guard confirmDiscardOrSaveIfDirty() else { return }

        saveCurrentPosition(immediate: true)
        dismissAnnotationPopovers()

        let s = AppSettings.shared
        let saved: SavedPosition? = s.rememberPosition ? PositionStore.shared.position(for: url) : nil
        if let saved {
            self.pendingRestorePosition = saved
            self.displayLayout = DisplayLayoutMode.from(raw: saved.displayModeRaw)
        } else {
            self.displayLayout = s.defaultLayout
            if let fixedScale = s.defaultZoomPreset.scaleFactor {
                self.pendingRestorePosition = SavedPosition(
                    pageIndex: 0,
                    pointX: 0,
                    pointY: 99999,
                    scaleFactor: Double(fixedScale),
                    autoScales: false,
                    displayModeRaw: s.defaultLayout.pdfDisplayMode.rawValue
                )
            } else {
                self.pendingRestorePosition = nil
            }
        }

        self.documentGeneration += 1
        self.fileURL = url
        self.document = doc
        self.lastKnownDiskSignature = PDFFileWatcher.readSignature(for: url)
        self.pageCount = doc.pageCount
        self.currentPageIndex = min(saved?.pageIndex ?? 0, max(0, doc.pageCount - 1))
        self.outlineNodes = OutlineNode.buildTree(from: doc.outlineRoot)
        self.searchHits = []
        self.searchQuery = ""
        self.hasSearchedCurrentQuery = false
        self.lastSearchedQuery = ""
        self.lastSearchedExactMatch = false
        self.pendingSearchAfterDocumentAttach = nil
        self.editHistory = []
        self.canUndo = false
        self.selectedPageIndices = []
        self.lastSelectedPageIndex = nil
        self.showPageThumbnails = false
        self.pageMutationToken += 1
        self.hasUnsavedAnnotations = false
        self.isAreaSelectionMode = false
        self.selectedBookmarkID = nil
        self.editingBookmarkID = nil
        invalidateResearchIndex()
        attachBookmarks()
        refreshAnnotationsIndex()
        NSDocumentController.shared.noteNewRecentDocumentURL(url)

        startWatching(url)
        scheduleHoverPeekLayoutPrewarm()
    }

    private func startWatching(_ url: URL) {
        watcher?.stop()
        watcherGeneration += 1
        let gen = watcherGeneration
        let w = PDFFileWatcher(
            url: url,
            generation: gen,
            debounceProvider: {
                let d = UserDefaults.standard.double(forKey: "vellum.hotReloadDebounce")
                return d > 0.05 ? d : 0.15
            },
            enabledProvider: {
                if UserDefaults.standard.object(forKey: "vellum.autoHotReload") == nil { return true }
                return UserDefaults.standard.bool(forKey: "vellum.autoHotReload")
            },
            onReload: { [weak self] callbackURL, callbackGen in
                Task { @MainActor in
                    guard let self,
                          self.watcherGeneration == callbackGen,
                          self.canonicalFilePath == callbackURL.standardizedFileURL.resolvingSymlinksInPath().path else {
                        return
                    }
                    self.reloadCurrentDocumentPreservingPosition(fromExternalWatcher: true)
                }
            }
        )
        w.start()
        self.watcher = w
    }

    /// Synchronizes an in-app edit saved by a sibling Split View pane showing the same PDF,
    /// preserving this pane's own independent scroll position and zoom.
    func applySiblingDocumentUpdate(pdfData: Data, signature: PDFFileWatcher.FileSignature?) {
        guard !hasUnsavedAnnotations else { return }
        guard let syncedDoc = PDFDocument(data: pdfData), syncedDoc.pageCount > 0 else { return }
        dismissAnnotationPopovers()
        let snapshot = captureViewportSnapshot() ?? pendingRestorePosition
        self.documentGeneration += 1
        self.editHistory = []
        self.canUndo = false
        self.pendingRestorePosition = snapshot
        self.document = syncedDoc
        self.pageCount = syncedDoc.pageCount
        self.currentPageIndex = max(0, min(syncedDoc.pageCount - 1, currentPageIndex))
        self.outlineNodes = OutlineNode.buildTree(from: syncedDoc.outlineRoot)
        self.selectedPageIndices = []
        self.lastSelectedPageIndex = nil
        self.pageMutationToken += 1
        self.reloadTriggerCount += 1
        if let sig = signature {
            self.lastKnownDiskSignature = sig
            self.watcher?.syncKnownSignature(sig)
        }
        invalidateResearchIndex()
        attachBookmarks()
        refreshAnnotationsIndex()
        scheduleHoverPeekLayoutPrewarm(invalidateExisting: true)
        if !searchQuery.isEmpty {
            self.pendingSearchAfterDocumentAttach = searchQuery
        }
    }

    /// Reloads the on-disk PDF after re-compilation while preserving exact viewport anchor & zoom.
    /// Protects dirty unsaved edits and invalidates stale undo snapshots on external version change.
    public func reloadCurrentDocumentPreservingPosition(fromExternalWatcher: Bool = false) {
        guard let url = fileURL else { return }
        if hasUnsavedAnnotations {
            let s = AppSettings.shared
            if fromExternalWatcher {
                showToast(s.t("磁盘文档已更新，当前有未保存修改未自动覆盖", "File updated on disk · Skipped reload to protect unsaved edits"))
                return
            } else if !confirmDiscardOrSaveIfDirty() {
                return
            }
        }

        guard let newDoc = PDFDocument(url: url), newDoc.pageCount > 0 else {
            return
        }

        dismissAnnotationPopovers()
        let snapshot = captureViewportSnapshot() ?? pendingRestorePosition
        self.documentGeneration += 1
        self.editHistory = []
        self.canUndo = false
        self.selectedPageIndices = []
        self.lastSelectedPageIndex = nil
        self.pendingRestorePosition = snapshot
        self.document = newDoc
        self.lastKnownDiskSignature = PDFFileWatcher.readSignature(for: url)
        self.pageCount = newDoc.pageCount
        self.currentPageIndex = max(0, min(newDoc.pageCount - 1, currentPageIndex))
        self.outlineNodes = OutlineNode.buildTree(from: newDoc.outlineRoot)
        self.pageMutationToken += 1
        self.reloadTriggerCount += 1
        self.hasUnsavedAnnotations = false
        invalidateResearchIndex()
        attachBookmarks()
        refreshAnnotationsIndex()
        scheduleHoverPeekLayoutPrewarm(invalidateExisting: true)

        if !searchQuery.isEmpty {
            // Defer search re-highlighting until VellumPDFView attaches `newDoc`
            self.pendingSearchAfterDocumentAttach = searchQuery
        }
        let s = AppSettings.shared
        showToast(s.t("文档已更新 · 已保持原位置", "Document reloaded · Position preserved"))
    }

    // MARK: - Viewport & Navigation

    /// Captures exact viewport anchor by directly transforming the visible top-left point into page space,
    /// accounting for any top scroll content inset so hot-reload and window detach land cleanly.
    public func captureViewportSnapshot() -> SavedPosition? {
        guard let pdfView, let doc = pdfView.document, pdfView.bounds.width > 1, pdfView.bounds.height > 1 else {
            return nil
        }
        let scrollView = pdfView.enclosingScrollView ?? pdfView.subviews.compactMap({ $0 as? NSScrollView }).first
        let topInset = max(0, scrollView?.contentInsets.top ?? 0)
        let topLeftInView = NSPoint(x: 16, y: max(0, pdfView.bounds.height - topInset - 2))
        let topCenter = NSPoint(x: pdfView.bounds.midX, y: max(0, pdfView.bounds.height - topInset - 24))
        guard let page = pdfView.page(for: topCenter, nearest: true) ?? pdfView.currentPage else {
            return nil
        }
        let pageIdx = doc.index(for: page)
        let pagePt = pdfView.convert(topLeftInView, to: page)
        let pageBounds = page.bounds(for: pdfView.displayBox)
        let clampedX = min(max(pagePt.x, pageBounds.minX), pageBounds.maxX)
        let clampedY = min(max(pagePt.y, pageBounds.minY), pageBounds.maxY)
        return SavedPosition(
            pageIndex: pageIdx,
            pointX: Double(clampedX),
            pointY: Double(clampedY),
            scaleFactor: Double(pdfView.scaleFactor),
            autoScales: pdfView.autoScales,
            displayModeRaw: displayLayout.pdfDisplayMode.rawValue
        )
    }

    var canPrint: Bool {
        guard let document else { return false }
        return !document.isLocked && document.allowsPrinting && document.pageCount > 0
    }

    func printDocument(in window: NSWindow) {
        guard canPrint, let document, window.attachedSheet == nil,
              let printInfo = NSPrintInfo.shared.copy() as? NSPrintInfo,
              let operation = document.printOperation(for: printInfo, scalingMode: .pageScaleToFit, autoRotate: true)
        else { return }
        operation.jobTitle = fileURL?.lastPathComponent ?? "Vellum"
        operation.showsPrintPanel = true
        operation.showsProgressPanel = true
        operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    public func saveCurrentPosition(immediate: Bool = false) {
        guard AppSettings.shared.rememberPosition else { return }
        guard let url = fileURL, let snap = captureViewportSnapshot() else { return }
        PositionStore.shared.save(snap, for: url, immediate: immediate)
    }

    public func jumpToPage(_ oneBasedPage: Int) {
        guard let pdfView, let doc = pdfView.document else { return }
        let idx = max(0, min(doc.pageCount - 1, oneBasedPage - 1))
        if idx != currentPageIndex {
            recordJumpAnchorBeforeNavigation()
        }
        if let page = doc.page(at: idx) {
            (pdfView as? InteractivePDFView)?.onExplicitNavigation?()
            if currentPageIndex != idx { currentPageIndex = idx }
            pdfView.go(to: page)
        }
    }

    public func jumpToAnnotation(_ item: AnnotationItem) {
        guard let pdfView else { return }
        recordJumpAnchorBeforeNavigation()
        let topPoint = NSPoint(x: item.bounds.minX, y: item.bounds.maxY + 40)
        let dest = PDFDestination(page: item.page, at: topPoint)
        pdfView.go(to: dest)
    }

    public func goToPreviousPage() { pdfView?.goToPreviousPage(nil) }
    public func goToNextPage() { pdfView?.goToNextPage(nil) }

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

    // MARK: - Unified Undo Helpers

    private func pushUndo(_ payload: DocumentUndoEntry.Payload) {
        editHistory.append(DocumentUndoEntry(generation: documentGeneration, payload: payload))
        if editHistory.count > 40 {
            editHistory.removeFirst()
        }
        canUndo = !editHistory.isEmpty
    }

    public func undoLastEdit() {
        // Discard any entries from superseded document generations
        while let top = editHistory.last, top.generation != documentGeneration {
            editHistory.removeLast()
        }
        guard let entry = editHistory.popLast() else {
            canUndo = false
            return
        }
        canUndo = !editHistory.isEmpty
        let s = AppSettings.shared

        switch entry.payload {
        case let .addedAnnotation(page, annotation):
            page.removeAnnotation(annotation)
            dismissAnnotationPopovers()
            pdfView?.needsDisplay = true
            refreshAnnotationsIndex()
            let saved = persistMutationAndCheck()
            if saved || !s.autoSaveAnnotations {
                showToast(s.t("已撤销标注操作", "Annotation undone"))
            }

        case let .removedAnnotation(page, annotation):
            page.addAnnotation(annotation)
            dismissAnnotationPopovers()
            pdfView?.needsDisplay = true
            refreshAnnotationsIndex()
            let saved = persistMutationAndCheck()
            if saved || !s.autoSaveAnnotations {
                showToast(s.t("已撤销标注操作", "Annotation undone"))
            }

        case let .modifiedAnnotation(annotation, oldColor, oldInterior, oldType, oldContents):
            annotation.color = oldColor
            annotation.interiorColor = oldInterior
            annotation.type = oldType
            annotation.contents = oldContents
            dismissAnnotationPopovers()
            pdfView?.needsDisplay = true
            refreshAnnotationsIndex()
            let saved = persistMutationAndCheck()
            if saved || !s.autoSaveAnnotations {
                showToast(s.t("已撤销标注操作", "Annotation undone"))
            }

        case let .replacedAnnotations(page, added, removed):
            page.removeAnnotation(added)
            for old in removed {
                page.addAnnotation(old)
            }
            dismissAnnotationPopovers()
            pdfView?.needsDisplay = true
            refreshAnnotationsIndex()
            let saved = persistMutationAndCheck()
            if saved || !s.autoSaveAnnotations {
                showToast(s.t("已撤销标注操作", "Annotation undone"))
            }

        case let .insertedPages(indices):
            guard let doc = document else { return }
            PageStructuralOps.undoInsertedPages(indices, in: doc)
            let nextSel = max(0, min(doc.pageCount - 1, (indices.min() ?? 0)))
            finishPageMutation(
                newSelection: showPageThumbnails ? [nextSel] : [],
                toastZh: "已撤销页面插入",
                toastEn: "Page insertion undone"
            )

        case let .rotatedPages(indices, deltaDegrees):
            guard let doc = document else { return }
            PageStructuralOps.rotatePages(at: indices, by: -deltaDegrees, in: doc)
            finishPageMutation(
                newSelection: Set(indices.filter { $0 >= 0 && $0 < doc.pageCount }),
                toastZh: "已撤销页面旋转",
                toastEn: "Page rotation undone"
            )

        case let .documentSnapshot(snapshotData, bookmarkIndexMap):
            guard let restoredDoc = PDFDocument(data: snapshotData), restoredDoc.pageCount > 0 else { return }
            let snap = captureViewportSnapshot()
            dismissAnnotationPopovers()
            // Older annotation entries reference pages of the replaced document; drop them.
            editHistory.removeAll { entry in
                if case .documentSnapshot = entry.payload { return false }
                return true
            }
            canUndo = !editHistory.isEmpty
            self.pendingRestorePosition = snap
            self.pendingBookmarkIndexMap = bookmarkIndexMap
            self.document = restoredDoc
            finishPageMutation(
                newSelection: showPageThumbnails ? [max(0, min(restoredDoc.pageCount - 1, currentPageIndex))] : [],
                toastZh: "已撤销页面操作",
                toastEn: "Page edit undone"
            )
        }
    }

    // MARK: - PDF Expert Annotations

    public func dismissAnnotationPopovers() {
        selectionPopover = nil
        editingAnnotation = nil
    }

    public func refreshAnnotationsIndex() {
        guard let doc = document else {
            annotations = []
            return
        }
        annotations = AnnotationEngine.extractAnnotations(from: doc)
    }

    public var filteredAnnotations: [AnnotationItem] {
        guard let filter = annotationColorFilter else { return annotations }
        return annotations.filter { $0.color == filter }
    }

    public func applyTextAnnotation(
        kind: AnnotationKind,
        color: AnnotationColor,
        openNoteEditorAfter: Bool = false
    ) {
        guard let ctx = selectionPopover else { return }
        let s = AppSettings.shared
        let created = AnnotationEngine.createTextMarkup(
            from: ctx.selection,
            kind: kind,
            color: color,
            highlightOpacity: s.highlightOpacity
        )
        guard let first = created.first else {
            dismissAnnotationPopovers()
            return
        }

        for pair in created {
            if pair.removed.isEmpty {
                pushUndo(.addedAnnotation(page: pair.page, annotation: pair.annotation))
            } else {
                pushUndo(.replacedAnnotations(page: pair.page, added: pair.annotation, removed: pair.removed))
            }
        }
        pdfView?.clearSelection()
        activeMarkupKind = kind
        s.defaultAnnotationColor = color
        refreshAnnotationsIndex()
        let ok = persistMutationAndCheck()

        if openNoteEditorAfter {
            selectionPopover = nil
            editingAnnotation = ExistingAnnotationContext(
                annotation: first.annotation,
                page: first.page,
                kind: kind,
                color: color,
                anchorPoint: ctx.anchorPoint,
                openNoteEditor: true
            )
        } else {
            dismissAnnotationPopovers()
            if ok || !s.autoSaveAnnotations {
                showToast(s.t("已添加\(kind.label(english: false))", "\(kind.label(english: true)) added"))
            }
        }
    }

    public func addRectangleAnnotation(page: PDFPage, rect: CGRect, anchorPoint: CGPoint) {
        let s = AppSettings.shared
        let color = s.defaultAnnotationColor
        let annot = AnnotationEngine.createRectangle(
            on: page,
            rect: rect,
            color: color,
            highlightOpacity: s.highlightOpacity
        )
        pushUndo(.addedAnnotation(page: page, annotation: annot))
        refreshAnnotationsIndex()
        let ok = persistMutationAndCheck()
        editingAnnotation = ExistingAnnotationContext(
            annotation: annot,
            page: page,
            kind: .rectangle,
            color: color,
            anchorPoint: anchorPoint
        )
        if ok || !s.autoSaveAnnotations {
            showToast(s.t("已添加区域框选", "Area box added"))
        }
    }

    public func updateEditingAnnotationColor(_ newColor: AnnotationColor) {
        guard let ctx = editingAnnotation else { return }
        let s = AppSettings.shared
        pushUndo(.modifiedAnnotation(
            annotation: ctx.annotation,
            oldColor: ctx.annotation.color,
            oldInterior: ctx.annotation.interiorColor,
            oldType: ctx.annotation.type,
            oldContents: ctx.annotation.contents
        ))
        AnnotationEngine.applyStyle(
            to: ctx.annotation,
            kind: ctx.kind,
            color: newColor,
            highlightOpacity: s.highlightOpacity
        )
        editingAnnotation = ExistingAnnotationContext(
            annotation: ctx.annotation,
            page: ctx.page,
            kind: ctx.kind,
            color: newColor,
            anchorPoint: ctx.anchorPoint
        )
        s.defaultAnnotationColor = newColor
        pdfView?.needsDisplay = true
        refreshAnnotationsIndex()
        _ = persistMutationAndCheck()
    }

    public func updateEditingAnnotationKind(_ newKind: AnnotationKind) {
        guard let ctx = editingAnnotation, ctx.kind.isTextMarkup, newKind.isTextMarkup else { return }
        let s = AppSettings.shared
        pushUndo(.modifiedAnnotation(
            annotation: ctx.annotation,
            oldColor: ctx.annotation.color,
            oldInterior: ctx.annotation.interiorColor,
            oldType: ctx.annotation.type,
            oldContents: ctx.annotation.contents
        ))
        AnnotationEngine.applyStyle(
            to: ctx.annotation,
            kind: newKind,
            color: ctx.color,
            highlightOpacity: s.highlightOpacity
        )
        editingAnnotation = ExistingAnnotationContext(
            annotation: ctx.annotation,
            page: ctx.page,
            kind: newKind,
            color: ctx.color,
            anchorPoint: ctx.anchorPoint
        )
        pdfView?.needsDisplay = true
        refreshAnnotationsIndex()
        _ = persistMutationAndCheck()
    }

    public func updateEditingAnnotationNote(_ text: String) {
        guard let ctx = editingAnnotation else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        pushUndo(.modifiedAnnotation(
            annotation: ctx.annotation,
            oldColor: ctx.annotation.color,
            oldInterior: ctx.annotation.interiorColor,
            oldType: ctx.annotation.type,
            oldContents: ctx.annotation.contents
        ))
        ctx.annotation.contents = trimmed.isEmpty ? nil : trimmed
        pdfView?.needsDisplay = true
        refreshAnnotationsIndex()
        let ok = persistMutationAndCheck()
        let s = AppSettings.shared
        if ok || !s.autoSaveAnnotations {
            showToast(s.t("笔记已保存", "Note saved"))
        }
    }

    public func copyEditingAnnotationText() {
        guard let ctx = editingAnnotation else { return }
        let quads = AnnotationEngine.quadRectsInPageSpace(for: ctx.annotation)
        let pieces = quads.isEmpty
            ? [ctx.page.selection(for: ctx.annotation.bounds)?.string].compactMap { $0 }
            : quads.compactMap { ctx.page.selection(for: $0.insetBy(dx: 0, dy: $0.height * 0.2))?.string }
        let text = pieces.joined(separator: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        let s = AppSettings.shared
        showToast(s.t("已复制标注文字", "Copied annotated text"))
    }

    public func deleteEditingAnnotation() {
        guard let ctx = editingAnnotation else { return }
        deleteAnnotation(ctx.annotation, on: ctx.page)
        dismissAnnotationPopovers()
    }

    public func deleteAnnotation(_ annotation: PDFAnnotation, on page: PDFPage) {
        page.removeAnnotation(annotation)
        pushUndo(.removedAnnotation(page: page, annotation: annotation))
        pdfView?.needsDisplay = true
        refreshAnnotationsIndex()
        let ok = persistMutationAndCheck()
        let s = AppSettings.shared
        if ok || !s.autoSaveAnnotations {
            showToast(s.t("已删除标注", "Annotation deleted"))
        }
    }

    /// Marks document dirty FIRST, then auto-saves if enabled; clears dirty flag ONLY on verified disk write.
    @discardableResult
    private func persistMutationAndCheck() -> Bool {
        hasUnsavedAnnotations = true
        if AppSettings.shared.autoSaveAnnotations {
            return saveAnnotationsToPDF(silent: true)
        }
        return false
    }

    /// Atomically writes annotations & page changes back to disk with:
    /// 1. Pre-write external modification conflict detection
    /// 2. Exact self-written FileSignature suppression (never swallows subsequent external edits)
    /// 3. Cross-pane sibling broadcast so Split View panes viewing the same PDF stay 100% in sync!
    @discardableResult
    public func saveAnnotationsToPDF(silent: Bool = false) -> Bool {
        guard let doc = document, let url = fileURL else { return false }
        let s = AppSettings.shared

        // Check whether an external process modified the file on disk since our last known signature
        if let expected = lastKnownDiskSignature,
           let currentDiskSig = PDFFileWatcher.readSignature(for: url),
           currentDiskSig != expected {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = s.t("检测到外部修改冲突", "External File Change Detected")
            alert.informativeText = s.t(
                "磁盘上的「\(url.lastPathComponent)」已被其他程序修改。是否覆盖磁盘文件？",
                "\"\(url.lastPathComponent)\" was modified on disk by another process. Overwrite it with your changes?"
            )
            alert.addButton(withTitle: s.t("覆盖保存", "Overwrite"))
            alert.addButton(withTitle: s.t("取消", "Cancel"))
            if alert.runModal() != .alertFirstButtonReturn {
                hasUnsavedAnnotations = true
                return false
            }
        }

        guard let pdfData = doc.dataRepresentation() else {
            hasUnsavedAnnotations = true
            showToast(s.t("保存失败：无法序列化文档", "Save failed: unable to serialize PDF"), isError: true)
            return false
        }

        watcher?.beginSelfWrite()
        do {
            try VellumFileSafety.atomicWriteValidatedPDF(data: pdfData, to: url)
            let newSig = PDFFileWatcher.readSignature(for: url)
            lastKnownDiskSignature = newSig
            watcher?.endSelfWrite(writtenSignature: newSig)
            hasUnsavedAnnotations = false

            if let canonical = canonicalFilePath {
                SharedDocumentSync.shared.broadcastDocumentSaved(
                    canonicalPath: canonical,
                    pdfData: pdfData,
                    signature: newSig,
                    from: windowID
                )
            }
            if !silent {
                showToast(s.t("标注已保存", "Annotations saved"))
            }
            return true
        } catch {
            watcher?.endSelfWrite(writtenSignature: nil)
            hasUnsavedAnnotations = true
            showToast(s.t("保存失败：\(error.localizedDescription)", "Save failed: \(error.localizedDescription)"), isError: true)
            return false
        }
    }

    public func copyAnnotationsAsMarkdown() {
        let s = AppSettings.shared
        let items = filteredAnnotations
        guard !items.isEmpty else {
            showToast(s.t("暂无可导出的标注", "No annotations to export"))
            return
        }
        let title = fileURL?.deletingPathExtension().lastPathComponent ?? "Vellum"
        let md = AnnotationEngine.exportMarkdown(title: title, items: items, english: s.isEnglish)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(md, forType: .string)
        showToast(s.t("已复制 \(items.count) 条标注摘录", "Copied \(items.count) annotations as Markdown"))
    }

    public func exportAnnotationsToMarkdownFile() {
        let s = AppSettings.shared
        let items = filteredAnnotations
        guard !items.isEmpty else {
            showToast(s.t("暂无可导出的标注", "No annotations to export"))
            return
        }
        let title = fileURL?.deletingPathExtension().lastPathComponent ?? "Vellum"
        let md = AnnotationEngine.exportMarkdown(title: title, items: items, english: s.isEnglish)

        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(title)-notes.md"
        panel.allowedContentTypes = [.plainText]
        if panel.runModal() == .OK, let dest = panel.url {
            do {
                try md.write(to: dest, atomically: true, encoding: .utf8)
                showToast(s.t("已导出至 \(dest.lastPathComponent)", "Exported to \(dest.lastPathComponent)"))
            } catch {
                showToast(s.t("导出失败：\(error.localizedDescription)", "Export failed: \(error.localizedDescription)"), isError: true)
            }
        }
    }

    // MARK: - PDF Expert Page Thumbnails / Preview Contact Sheet

    public func setPageThumbnailsVisible(_ visible: Bool) {
        guard document != nil else { return }
        guard visible != showPageThumbnails else { return }
        dismissAnnotationPopovers()
        isAreaSelectionMode = false
        showPageThumbnails = visible
        if visible {
            if selectedPageIndices.isEmpty && pageCount > 0 {
                let cur = max(0, min(pageCount - 1, currentPageIndex))
                selectedPageIndices = [cur]
                lastSelectedPageIndex = cur
            }
        } else {
            // Clear hidden Contact Sheet selection so subsequent menu actions target current page, not stale hidden selection
            selectedPageIndices = []
            lastSelectedPageIndex = nil
        }
    }

    public func togglePageThumbnails() {
        setPageThumbnailsVisible(!showPageThumbnails)
    }

    public func selectThumbnail(index: Int, commandPressed: Bool, shiftPressed: Bool) {
        guard index >= 0 && index < pageCount else { return }
        if shiftPressed, let anchor = lastSelectedPageIndex {
            let low = min(anchor, index)
            let high = max(anchor, index)
            if commandPressed {
                selectedPageIndices.formUnion(low...high)
            } else {
                selectedPageIndices = Set(low...high)
            }
        } else if commandPressed {
            if selectedPageIndices.contains(index) {
                selectedPageIndices.remove(index)
            } else {
                selectedPageIndices.insert(index)
                lastSelectedPageIndex = index
            }
        } else {
            selectedPageIndices = [index]
            lastSelectedPageIndex = index
        }
    }

    /// Sidebar pages that a context-menu or key action should target.
    public func sidebarTargets(for index: Int) -> [Int]? {
        selectedPageIndices.count > 1 && selectedPageIndices.contains(index) ? nil : [index]
    }

    /// Keeps a single sidebar selection in step with scrolling, like Preview.
    public func syncSidebarSelectionToCurrentPage() {
        guard !showPageThumbnails, selectedPageIndices.count <= 1, pageCount > 0 else { return }
        let cur = max(0, min(pageCount - 1, currentPageIndex))
        if selectedPageIndices != [cur] {
            selectedPageIndices = [cur]
            lastSelectedPageIndex = cur
        }
    }

    /// Collapses a sidebar multi-selection back to the current page (Esc).
    public func syncSidebarSelectionToCurrentPageForcing() {
        guard pageCount > 0 else { return }
        let cur = max(0, min(pageCount - 1, currentPageIndex))
        selectedPageIndices = [cur]
        lastSelectedPageIndex = cur
    }

    public func selectAllThumbnails() {
        guard pageCount > 0 else { return }
        selectedPageIndices = Set(0..<pageCount)
    }

    public func clearThumbnailSelection() {
        selectedPageIndices = []
        lastSelectedPageIndex = nil
    }

    /// Resolves effective page targets: visible Contact Sheet selection when in grid,
    /// or current page when in normal reader mode (unless explicit indices were supplied).
    private func effectivePageTargets(explicit: [Int]? = nil) -> [Int] {
        guard let doc = document, doc.pageCount > 0 else { return [] }
        if let explicit {
            return Array(Set(explicit.filter { $0 >= 0 && $0 < doc.pageCount })).sorted()
        }
        // Contact Sheet: any selection. Sidebar: a deliberate multi-selection (⌘/⇧-click).
        if (showPageThumbnails && !selectedPageIndices.isEmpty) || selectedPageIndices.count > 1 {
            return selectedPageIndices.filter { $0 >= 0 && $0 < doc.pageCount }.sorted()
        }
        return [max(0, min(doc.pageCount - 1, currentPageIndex))]
    }

    private func pushPageUndoSnapshot() {
        guard let data = document?.dataRepresentation() else { return }
        // Undo restores the document as a new object, so bookmarks get re-attached by index.
        let bookmarkIndexMap = Dictionary(uniqueKeysWithValues: bookmarks.map { ($0.id, $0.pageIndex) })
        pushUndo(.documentSnapshot(data, bookmarkIndexMap: bookmarkIndexMap))
    }

    // MARK: - Page Bookmarks

    /// Stored bookmarks of the loaded document that point at an existing page, ordered by page.
    public var bookmarks: [StoredBookmark] {
        guard let url = fileURL, let document else { return [] }
        return BookmarkStore.shared.bookmarks(for: url).filter { $0.pageIndex < document.pageCount }
    }

    /// Bookmarks the current page under the default "Page N" title.
    public func addBookmark() {
        guard let url = fileURL, let doc = document, doc.pageCount > 0 else { return }
        let index = max(0, min(doc.pageCount - 1, currentPageIndex))
        guard let bookmark = BookmarkStore.shared.add(for: url, pageIndex: index) else {
            showToast(AppSettings.shared.t("本页已有书签", "This page is already bookmarked"))
            return
        }
        bookmarkPages[bookmark.id] = doc.page(at: index)
    }

    public func removeBookmark(id: UUID) {
        guard let url = fileURL else { return }
        BookmarkStore.shared.remove(id: id, for: url)
        bookmarkPages[id] = nil
        if selectedBookmarkID == id { selectedBookmarkID = nil }
        if editingBookmarkID == id { editingBookmarkID = nil }
    }

    public func jumpToBookmark(_ bookmark: StoredBookmark) {
        jumpToPage(bookmark.pageIndex + 1)
    }

    public func beginBookmarkRename(_ bookmark: StoredBookmark) {
        bookmarkTitleDraft = bookmark.title ?? ""
        editingBookmarkID = bookmark.id
    }

    /// Applies the title typed in the sidebar; an empty title restores the default "Page N" label.
    public func commitBookmarkRename() {
        guard let id = editingBookmarkID, let url = fileURL else { return }
        editingBookmarkID = nil
        BookmarkStore.shared.rename(id: id, to: bookmarkTitleDraft, for: url)
    }

    public func cancelBookmarkRename() {
        editingBookmarkID = nil
    }

    /// Points every stored bookmark at the page object with its stored index (after a load or reload).
    private func attachBookmarks() {
        guard let url = fileURL, let doc = document, doc.pageCount > 0 else {
            bookmarkPages = [:]
            return
        }
        var pages: [UUID: PDFPage] = [:]
        for bookmark in BookmarkStore.shared.bookmarks(for: url) where bookmark.pageIndex < doc.pageCount {
            pages[bookmark.id] = doc.page(at: bookmark.pageIndex)
        }
        bookmarkPages = pages
    }

    /// Keeps bookmarks on their pages after the document gained, lost or moved pages.
    /// - Same document object: follow the page object itself, wherever it moved; bookmarks on
    ///   deleted pages are removed.
    /// - Replaced document (undo of a page edit): follow the indexes recorded before that edit;
    ///   bookmarks added afterwards keep their position.
    private func reconcileBookmarks() {
        guard let url = fileURL, let doc = document, doc.pageCount > 0 else { return }
        let indexMapBeforeEdit = pendingBookmarkIndexMap
        pendingBookmarkIndexMap = nil
        let list = BookmarkStore.shared.bookmarks(for: url)
        guard !list.isEmpty || !bookmarkPages.isEmpty else { return }

        var pages = bookmarkPages
        var kept: [StoredBookmark] = []
        for var bookmark in list {
            let page: PDFPage?
            if let indexMapBeforeEdit {
                page = doc.page(at: indexMapBeforeEdit[bookmark.id] ?? bookmark.pageIndex)
            } else if let tracked = pages[bookmark.id], doc.index(for: tracked) != NSNotFound {
                page = tracked
            } else if pages[bookmark.id] != nil {
                // Its page was deleted.
                page = nil
            } else {
                // Added from a sibling pane since the last check.
                page = doc.page(at: bookmark.pageIndex)
            }
            guard let page else {
                pages[bookmark.id] = nil
                continue
            }
            pages[bookmark.id] = page
            bookmark.pageIndex = doc.index(for: page)
            kept.append(bookmark)
        }
        let keptIDs = Set(kept.map(\.id))
        bookmarkPages = pages.filter { keptIDs.contains($0.key) }
        BookmarkStore.shared.replace(kept, for: url)
    }

    private func finishPageMutation(newSelection: Set<Int>, toastZh: String, toastEn: String) {
        guard let doc = document else { return }
        reconcileBookmarks()
        pageCount = doc.pageCount
        currentPageIndex = max(0, min(doc.pageCount - 1, currentPageIndex))
        let keepSidebarSelection = selectedPageIndices.count > 1
        selectedPageIndices = (showPageThumbnails || keepSidebarSelection)
            ? newSelection.filter { $0 >= 0 && $0 < doc.pageCount }
            : []
        lastSelectedPageIndex = selectedPageIndices.sorted().last
        outlineNodes = OutlineNode.buildTree(from: doc.outlineRoot)
        refreshAnnotationsIndex()
        pageMutationToken += 1
        invalidateResearchIndex()
        scheduleHoverPeekLayoutPrewarm(invalidateExisting: true)
        reloadTriggerCount += 1
        pdfView?.layoutDocumentView()
        pdfView?.needsDisplay = true
        if showSearchBar && !searchQuery.isEmpty {
            performSearch(searchQuery, moveToFirstHit: false)
        } else {
            searchHits = []
            pdfView?.highlightedSelections = nil
        }
        let ok = persistMutationAndCheck()
        let s = AppSettings.shared
        if ok || !s.autoSaveAnnotations {
            showToast(s.t(toastZh, toastEn))
        }
    }

    public func insertBlankPage(at explicitIndex: Int? = nil) {
        guard let doc = document else { return }
        let insertIdx: Int = {
            if let explicitIndex { return max(0, min(doc.pageCount, explicitIndex)) }
            if let last = effectivePageTargets().last { return min(doc.pageCount, last + 1) }
            return doc.pageCount
        }()
        let refPage = doc.page(at: max(0, min(doc.pageCount - 1, insertIdx - 1))) ?? doc.page(at: 0)
        guard let blank = PDFPageOperations.makeBlankPage(matching: refPage) else { return }

        pushUndo(.insertedPages(indices: [insertIdx]))
        doc.insert(blank, at: insertIdx)
        finishPageMutation(
            newSelection: [insertIdx],
            toastZh: "已在第 \(insertIdx + 1) 页插入空白页",
            toastEn: "Inserted blank page at page \(insertIdx + 1)"
        )
    }

    public func appendPDFFiles(_ urls: [URL], at explicitIndex: Int? = nil) {
        guard let doc = document else { return }
        let pdfURLs = urls.filter { $0.pathExtension.lowercased() == "pdf" }
        guard !pdfURLs.isEmpty else { return }

        var incomingPages: [PDFPage] = []
        for url in pdfURLs {
            guard let extDoc = PDFDocument(url: url), extDoc.pageCount > 0 else { continue }
            for i in 0..<extDoc.pageCount {
                if let p = extDoc.page(at: i)?.copy() as? PDFPage {
                    incomingPages.append(p)
                }
            }
        }
        guard !incomingPages.isEmpty else { return }

        let insertIdx: Int = {
            if let explicitIndex { return max(0, min(doc.pageCount, explicitIndex)) }
            if let last = effectivePageTargets().last { return min(doc.pageCount, last + 1) }
            return doc.pageCount
        }()

        pushPageUndoSnapshot()
        for (offset, page) in incomingPages.enumerated() {
            doc.insert(page, at: insertIdx + offset)
        }
        let addedRange = Set(insertIdx..<(insertIdx + incomingPages.count))
        finishPageMutation(
            newSelection: addedRange,
            toastZh: "已插入 \(incomingPages.count) 页文档",
            toastEn: "Inserted \(incomingPages.count) page(s)"
        )
    }

    public func promptAppendPDFFile(at explicitIndex: Int? = nil) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        if panel.runModal() == .OK {
            appendPDFFiles(panel.urls, at: explicitIndex)
        }
    }

    public func rotateSelectedPages(by deltaDegrees: Int = 90, explicitIndices: [Int]? = nil) {
        guard let doc = document else { return }
        let targets = effectivePageTargets(explicit: explicitIndices)
        guard !targets.isEmpty else { return }

        pushUndo(.rotatedPages(indices: targets, deltaDegrees: deltaDegrees))
        for idx in targets {
            if let page = doc.page(at: idx) {
                page.rotation = (page.rotation + deltaDegrees + 360) % 360
            }
        }
        finishPageMutation(
            newSelection: Set(targets),
            toastZh: "已旋转 \(targets.count) 页",
            toastEn: "Rotated \(targets.count) page(s)"
        )
    }

    public func copySelectedPages(explicitIndices: [Int]? = nil) {
        guard let doc = document else { return }
        let targets = effectivePageTargets(explicit: explicitIndices)
        guard !targets.isEmpty else { return }
        let pages = targets.compactMap { doc.page(at: $0) }
        guard !pages.isEmpty else { return }
        let s = AppSettings.shared
        if PDFPageClipboard.shared.copy(pages: pages) {
            showToast(s.t("已复制 \(pages.count) 页", "Copied \(pages.count) page(s)"))
        } else {
            showToast(s.t("复制页面失败", "Failed to copy page(s)"), isError: true)
        }
    }

    public func pasteCopiedPages(at explicitIndex: Int? = nil) {
        guard let doc = document else { return }
        let pages = PDFPageClipboard.shared.makePagesForPaste()
        guard !pages.isEmpty else {
            showToast(AppSettings.shared.t("剪贴板中没有可粘贴的页面", "No copied pages in clipboard"), isError: true)
            return
        }

        let insertIdx: Int = {
            if let explicitIndex { return max(0, min(doc.pageCount, explicitIndex)) }
            if let last = effectivePageTargets().last { return min(doc.pageCount, last + 1) }
            return doc.pageCount
        }()

        let pastedIndices = Array(insertIdx..<(insertIdx + pages.count))
        pushUndo(.insertedPages(indices: pastedIndices))
        for (offset, page) in pages.enumerated() {
            doc.insert(page, at: insertIdx + offset)
        }
        let pastedRange = Set(pastedIndices)
        finishPageMutation(
            newSelection: pastedRange,
            toastZh: "已粘贴 \(pages.count) 页",
            toastEn: "Pasted \(pages.count) page(s)"
        )
    }

    public func extractSelectedPages(explicitIndices: [Int]? = nil) {
        guard let doc = document else { return }
        let targets = effectivePageTargets(explicit: explicitIndices)
        guard !targets.isEmpty, let extracted = PDFPageOperations.extractDocument(from: doc, indices: targets) else {
            return
        }
        let s = AppSettings.shared
        let baseName = fileURL?.deletingPathExtension().lastPathComponent ?? "Vellum"
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(baseName)-extracted.pdf"
        panel.allowedContentTypes = [.pdf]
        if panel.runModal() == .OK, let dest = panel.url {
            if extracted.write(to: dest) {
                showToast(s.t("已提取 \(targets.count) 页至 \(dest.lastPathComponent)", "Extracted \(targets.count) page(s) to \(dest.lastPathComponent)"))
            } else {
                showToast(s.t("提取失败", "Extract failed"), isError: true)
            }
        }
    }

    public func deleteSelectedPages(explicitIndices: [Int]? = nil) {
        guard let doc = document else { return }
        let targets = effectivePageTargets(explicit: explicitIndices)
        guard !targets.isEmpty else { return }
        let s = AppSettings.shared
        if targets.count >= doc.pageCount {
            showToast(s.t("至少需要保留 1 页，无法删除全部页面", "Cannot delete all pages — at least 1 page must remain"), isError: true)
            return
        }

        pushPageUndoSnapshot()
        for idx in targets.reversed() {
            doc.removePage(at: idx)
        }
        let nextSel = max(0, min(doc.pageCount - 1, targets.first ?? 0))
        finishPageMutation(
            newSelection: [nextSel],
            toastZh: "已删除 \(targets.count) 页",
            toastEn: "Deleted \(targets.count) page(s)"
        )
    }

    /// Reorders dragged page(s) to insertion slot `destinationSlot` (`0...pageCount`, supporting moving to very end).
    /// Returns `true` when the order actually changed, `false` for a no-op drop.
    @discardableResult
    public func movePages(draggedSourceIndex: Int, to destinationSlot: Int) -> Bool {
        guard let doc = document, draggedSourceIndex >= 0, draggedSourceIndex < doc.pageCount else { return false }
        let moving: [Int]
        if selectedPageIndices.contains(draggedSourceIndex) && (showPageThumbnails || selectedPageIndices.count > 1) {
            moving = selectedPageIndices.filter { $0 >= 0 && $0 < doc.pageCount }.sorted()
        } else {
            moving = [draggedSourceIndex]
        }
        return movePages(indices: moving, to: destinationSlot)
    }

    /// Reorders an explicit set of page indices to `destinationSlot` (`0...pageCount`).
    /// Skips creating a redundant undo entry if the move would leave page order unchanged.
    @discardableResult
    public func movePages(indices: [Int], to destinationSlot: Int) -> Bool {
        guard let doc = document else { return false }
        let valid = Array(Set(indices.filter { $0 >= 0 && $0 < doc.pageCount })).sorted()
        guard !valid.isEmpty else { return false }
        guard PDFPageOperations.moveChangesOrder(pageCount: doc.pageCount, selectedIndices: valid, to: destinationSlot) else {
            return false
        }

        pushPageUndoSnapshot()
        let landed = PDFPageOperations.reorderPages(in: doc, selectedIndices: valid, to: destinationSlot)
        finishPageMutation(
            newSelection: Set(landed),
            toastZh: "已调整 \(valid.count) 页顺序",
            toastEn: "Reordered \(valid.count) page(s)"
        )
        return true
    }

    // MARK: - Search

    public static func isASCIIWordUnit(_ unit: UInt16) -> Bool {
        (unit >= 48 && unit <= 57)     // 0-9
            || (unit >= 65 && unit <= 90) // A-Z
            || (unit >= 97 && unit <= 122) // a-z
            || unit == 95              // _
    }

    /// Checks whole-word boundaries for ASCII word edges while keeping CJK / symbol literal phrases working.
    public static func matchesExactBoundaries(
        leadingText: String,
        leadingRange: NSRange,
        trailingText: String,
        trailingRange: NSRange,
        query: String
    ) -> Bool {
        guard let firstUnit = query.utf16.first, let lastUnit = query.utf16.last else { return false }
        let nsLead = leadingText as NSString
        if isASCIIWordUnit(firstUnit), leadingRange.location != NSNotFound, leadingRange.location > 0, leadingRange.location <= nsLead.length {
            let prev = nsLead.character(at: leadingRange.location - 1)
            if isASCIIWordUnit(prev) { return false }
        }
        let nsTrail = trailingText as NSString
        if isASCIIWordUnit(lastUnit), trailingRange.location != NSNotFound {
            let endPos = trailingRange.location + trailingRange.length
            if endPos >= 0, endPos < nsTrail.length {
                let next = nsTrail.character(at: endPos)
                if isASCIIWordUnit(next) { return false }
            }
        }
        return true
    }

    private static func selectionMatchesExact(_ sel: PDFSelection, query: String) -> Bool {
        if let raw = sel.string {
            let normalized = raw
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
            if raw != query && normalized != query {
                return false
            }
        }
        guard let firstPage = sel.pages.first, let lastPage = sel.pages.last else { return true }
        let firstCount = sel.numberOfTextRanges(on: firstPage)
        let lastCount = sel.numberOfTextRanges(on: lastPage)
        guard firstCount > 0, lastCount > 0 else { return true }
        let firstRange = sel.range(at: 0, on: firstPage)
        let lastRange = sel.range(at: lastCount - 1, on: lastPage)
        return matchesExactBoundaries(
            leadingText: firstPage.string ?? "",
            leadingRange: firstRange,
            trailingText: lastPage.string ?? "",
            trailingRange: lastRange,
            query: query
        )
    }

    public func toggleSearchExactMatch() {
        searchExactMatch.toggle()
        if !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            performSearch(searchQuery)
        }
    }

    public func performSearch(_ query: String, moveToFirstHit: Bool = true) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        lastSearchedQuery = trimmed
        lastSearchedExactMatch = searchExactMatch
        guard !trimmed.isEmpty, let doc = document else {
            searchHits = []
            activeSearchIndex = 0
            hasSearchedCurrentQuery = false
            pdfView?.highlightedSelections = nil
            return
        }

        hasSearchedCurrentQuery = true
        let options: NSString.CompareOptions = searchExactMatch ? [] : [.caseInsensitive]
        var selections = doc.findString(trimmed, withOptions: options)
        if searchExactMatch {
            selections = selections.filter { Self.selectionMatchesExact($0, query: trimmed) }
        }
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
                pageLabel: "\(idx + 1)",
                snippet: String(snippet.prefix(110))
            ))
        }
        let previousIndex = activeSearchIndex
        searchHits = hits
        pdfView?.highlightedSelections = hits.isEmpty ? nil : hits.map(\.selection)
        if moveToFirstHit {
            activeSearchIndex = 0
            if let first = hits.first {
                selectSearchHit(at: 0, focus: first)
            } else {
                pdfView?.clearSelection()
            }
        } else {
            activeSearchIndex = hits.isEmpty ? 0 : min(previousIndex, hits.count - 1)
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

    public func nextSearchHit() { selectSearchHit(at: activeSearchIndex + 1) }
    public func previousSearchHit() { selectSearchHit(at: activeSearchIndex - 1) }

    /// Return in the find field: advance when the query and exact-match mode are unchanged, otherwise search anew.
    public func submitSearch() {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty,
           trimmed == lastSearchedQuery,
           searchExactMatch == lastSearchedExactMatch,
           !searchHits.isEmpty {
            nextSearchHit()
        } else {
            performSearch(searchQuery)
        }
    }

    public func showToast(_ text: String, isError: Bool = false) {
        guard AppSettings.shared.showStatusToast else { return }
        statusIsError = isError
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
