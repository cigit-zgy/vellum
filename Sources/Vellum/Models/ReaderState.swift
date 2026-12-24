import AppKit
import Combine
import Foundation
import PDFKit
import SwiftUI
import VellumCore

public enum ReadingAppearance: String, CaseIterable, Identifiable, Sendable {
    case original = "原色", vellum = "暖羊皮纸", dark = "深色护眼"
    public var id: String { rawValue }
    private static let specs: [Self: (en: String, icon: String)] = [
        .original: ("Original", "sun.max"), .vellum: ("Warm Vellum", "doc.richtext"), .dark: ("Smart Dark", "moon.stars")
    ]
    public func label(english: Bool) -> String { english ? Self.specs[self]!.en : rawValue }
    public var iconName: String { Self.specs[self]!.icon }
}

public enum DisplayLayoutMode: String, CaseIterable, Identifiable, Sendable {
    case continuous = "连续滚动", singlePage = "单页", twoUp = "双页对照"
    public var id: String { rawValue }
    private static let specs: [Self: (en: String, modeRaw: Int, icon: String)] = [
        .continuous: ("Continuous", PDFDisplayMode.singlePageContinuous.rawValue, "scroll"),
        .singlePage: ("Single Page", PDFDisplayMode.singlePage.rawValue, "doc"),
        .twoUp: ("Two-Page", PDFDisplayMode.twoUpContinuous.rawValue, "book.pages"),
    ]
    public func label(english: Bool) -> String { english ? Self.specs[self]!.en : rawValue }
    public var pdfDisplayMode: PDFDisplayMode { PDFDisplayMode(rawValue: Self.specs[self]!.modeRaw) ?? .singlePageContinuous }
    public var iconName: String { Self.specs[self]!.icon }
    public static func from(raw: Int) -> DisplayLayoutMode {
        switch PDFDisplayMode(rawValue: raw) {
        case .singlePage: return .singlePage
        case .twoUp, .twoUpContinuous: return .twoUp
        default: return .continuous
        }
    }
}

public enum SidebarTab: String, CaseIterable, Identifiable, Sendable {
    case thumbnails, outline, annotations, bookmarks, research
    public var id: String { rawValue }
    private static let labels: [Self: (zh: String, en: String)] = [
        .thumbnails: ("缩略图", "Thumbnails"), .outline: ("目录", "Table of Contents"),
        .annotations: ("高亮标记和备注", "Highlights and Notes"), .bookmarks: ("书签", "Bookmarks"),
        .research: ("科研索引", "Research Index"),
    ]
    public func label(english: Bool) -> String { english ? Self.labels[self]!.en : Self.labels[self]!.zh }
}

public struct OutlineNode: Identifiable {
    public let id: String
    public let rawLabel: String
    public let destination: PDFDestination?
    public let pageIndex: Int?
    public let children: [OutlineNode]?

    public func displayLabel(english: Bool) -> String {
        rawLabel.isEmpty ? (english ? "(Untitled)" : "（无标题）") : rawLabel
    }

    public static func buildTree(from root: PDFOutline?, in doc: PDFDocument? = nil) -> [OutlineNode] {
        guard let root else { return [] }
        var pageMap: [ObjectIdentifier: Int] = [:]
        if let doc {
            pageMap.reserveCapacity(doc.pageCount)
            for idx in 0..<doc.pageCount {
                if let p = doc.page(at: idx) { pageMap[ObjectIdentifier(p)] = idx }
            }
        }
        var nodes = (0..<root.numberOfChildren).compactMap { idx in
            root.child(at: idx).map { makeNode($0, path: "\(idx)", pageMap: pageMap) }
        }
        while nodes.count == 1, let kids = nodes[0].children, !kids.isEmpty { nodes = kids }
        return nodes
    }

    private static func makeNode(_ item: PDFOutline, path: String, pageMap: [ObjectIdentifier: Int]) -> OutlineNode {
        let title = (item.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let dest = item.destination ?? (item.action as? PDFActionGoTo)?.destination
        let resolvedPage = dest?.page.flatMap { pageMap[ObjectIdentifier($0)] }
        let kids = (0..<item.numberOfChildren).compactMap { idx in
            item.child(at: idx).map { makeNode($0, path: "\(path)/\(idx)", pageMap: pageMap) }
        }
        return OutlineNode(id: path, rawLabel: title, destination: dest, pageIndex: resolvedPage, children: kids.isEmpty ? nil : kids)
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
final class SharedDocumentSync {
    static let shared = SharedDocumentSync()
    private struct WeakListener { weak var state: ReaderState? }
    private var listeners: [WeakListener] = []

    func register(_ state: ReaderState) {
        listeners.removeAll { $0.state == nil }
        if !listeners.contains(where: { $0.state === state }) { listeners.append(WeakListener(state: state)) }
    }

    func unregister(_ state: ReaderState) {
        listeners.removeAll { $0.state == nil || $0.state === state }
    }

    func broadcastDocumentSaved(canonicalPath: String, pdfData: Data, signature: PDFFileWatcher.FileSignature?, from senderID: UUID) {
        listeners.removeAll { $0.state == nil }
        for entry in listeners {
            if let target = entry.state, target.windowID != senderID, target.canonicalFilePath == canonicalPath {
                target.applySiblingDocumentUpdate(pdfData: pdfData, signature: signature)
            }
        }
    }
}

/// Explicit per-pane reader state machine with atomic document transitions, chronological undo,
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
    @Published public var assetLoadError: String? = nil
    @Published public var assetZoomScale: CGFloat = 1.0
    @Published public var assetAutoFit: Bool = true
    @Published public var currentPageIndex: Int = 0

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

    @Published public var researchIndex: ResearchDocumentIndex = .empty
    @Published public var isIndexingResearch: Bool = false
    var researchIndexGeneration: Int = 0
    var indexedResearchDocGeneration: Int = -1
    var indexedResearchMutationToken: Int = -1

    public var hasLoadedContent: Bool { document != nil || assetImage != nil || svgSourceText != nil || assetLoadError != nil }
    @Published public var pageCount: Int = 0
    @Published public var scalePercent: Int = 100
    @Published public var displayLayout: DisplayLayoutMode
    @Published public var appearance: ReadingAppearance
    @Published public var sidebarTab: SidebarTab = .thumbnails
    @Published public var outlineNodes: [OutlineNode] = []
    public private(set) var outlineSyncIndex = OutlineSyncIndex(entries: [])
    public private(set) var flattenedOutline: [(node: OutlineNode, depth: Int)] = []
    private var outlineNodesByID: [String: OutlineNode] = [:]

    @Published public var searchQuery: String = ""
    @Published public var searchExactMatch: Bool = false
    @Published public var searchHits: [SearchHit] = []
    @Published public var activeSearchIndex: Int = 0
    @Published public var showSearchBar: Bool = false
    @Published public private(set) var hasSearchedCurrentQuery: Bool = false

    @Published public var annotations: [AnnotationItem] = []
    @Published public var annotationColorFilter: AnnotationColor? = nil
    @Published public var activeMarkupKind: AnnotationKind = .highlight
    @Published public var isAreaSelectionMode: Bool = false
    @Published public var selectionPopover: SelectionPopoverContext? = nil
    @Published public var editingAnnotation: ExistingAnnotationContext? = nil
    @Published public var hasUnsavedAnnotations: Bool = false

    @Published public var showPageThumbnails: Bool = false
    @Published public var selectedPageIndices: Set<Int> = []
    @Published public var lastSelectedPageIndex: Int? = nil
    @Published public var pageMutationToken: Int = 0

    @Published public var selectedBookmarkID: UUID?
    @Published public var editingBookmarkID: UUID?
    @Published public var bookmarkTitleDraft: String = ""
    private var bookmarkPages: [UUID: PDFPage] = [:]
    private var pendingBookmarkIndexMap: [UUID: Int]?

    @Published public var canUndo: Bool = false
    private var editHistory: [DocumentUndoEntry] = []
    var documentGeneration: Int = 0

    @Published public var statusMessage: String?
    @Published public var statusIsError: Bool = false
    @Published public var searchFocusToken: Int = 0
    private var lastSearchedQuery: String = ""
    private var lastSearchedExactMatch: Bool = false
    @Published public var reloadTriggerCount: Int = 0
    @Published public var pdfViewAttachToken: Int = 0

    public weak var pdfView: PDFView?
    public var pendingRestorePosition: SavedPosition?
    public var pendingSearchAfterDocumentAttach: String?

    private var watcher: PDFFileWatcher?
    private var watcherGeneration: Int = 0
    private var lastKnownDiskSignature: PDFFileWatcher.FileSignature?
    private var statusDismissTask: DispatchWorkItem?
    private var settingsCancellables: Set<AnyCancellable> = []

    public var canonicalFilePath: String? { fileURL?.standardizedFileURL.resolvingSymlinksInPath().path }
    private func tr(_ zh: String, _ en: String) -> String { AppSettings.shared.t(zh, en) }

    public init(initialURL: URL? = nil) {
        let s = AppSettings.shared
        self.appearance = s.defaultAppearance
        self.displayLayout = s.defaultLayout
        SharedDocumentSync.shared.register(self)
        bindLivePreferences()
        if let initialURL { openFile(initialURL) }
    }

    private func bindLivePreferences() {
        let s = AppSettings.shared
        s.$defaultAppearance.dropFirst().removeDuplicates().sink { [weak self] mode in
            if let self, self.appearance != mode { self.appearance = mode }
        }.store(in: &settingsCancellables)
        s.$warmthIntensity.dropFirst().removeDuplicates().sink { [weak self] _ in
            if let self, !AppSettings.shared.isResettingDefaults, self.document != nil, self.appearance != .vellum { self.appearance = .vellum }
        }.store(in: &settingsCancellables)
        s.$darkContrast.dropFirst().removeDuplicates().sink { [weak self] _ in
            if let self, !AppSettings.shared.isResettingDefaults, self.document != nil, self.appearance != .dark { self.appearance = .dark }
        }.store(in: &settingsCancellables)
        s.$defaultLayout.dropFirst().removeDuplicates().sink { [weak self] layout in
            if let self, self.displayLayout != layout { self.displayLayout = layout }
        }.store(in: &settingsCancellables)
        s.$defaultZoomPreset.dropFirst().removeDuplicates().sink { [weak self] preset in
            if let self, self.document != nil { self.applyScaleFactor(preset.scaleFactor) }
        }.store(in: &settingsCancellables)
    }

    // MARK: - Explicit Document Lifecycle State Machine

    private func teardownTransientOverlays(stopWatcher: Bool) {
        hoverLayoutPrewarmTask?.cancel()
        hoverLayoutPrewarmTask = nil
        dismissHoverPeek()
        dismissAnnotationPopovers()
        if stopWatcher {
            watcherGeneration += 1
            watcher?.stop()
            watcher = nil
        }
    }

    private func resetNavigationHistory() {
        navHistory.reset()
        canGoBack = false
        canGoForward = false
    }

    private func installPDFDocument(
        _ doc: PDFDocument,
        url: URL,
        restorePosition: SavedPosition?,
        signature: PDFFileWatcher.FileSignature?,
        preserveSearch: Bool,
        bumpReloadTrigger: Bool,
        invalidatePrewarmCache: Bool
    ) {
        documentGeneration += 1
        fileURL = url
        documentKind = .pdf
        document = doc
        assetImage = nil
        svgSourceText = nil
        assetMetadata = nil
        assetLoadError = nil
        assetZoomScale = 1.0
        assetAutoFit = true
        pendingRestorePosition = restorePosition
        if let sig = signature {
            lastKnownDiskSignature = sig
            watcher?.syncKnownSignature(sig)
        }
        pageCount = doc.pageCount
        currentPageIndex = max(0, min(doc.pageCount - 1, restorePosition?.pageIndex ?? currentPageIndex))
        rebuildOutlineIndex(for: doc)
        editHistory = []
        canUndo = false
        clearThumbnailSelection()
        pageMutationToken += 1
        hasUnsavedAnnotations = false
        if bumpReloadTrigger {
            reloadTriggerCount += 1
        } else {
            showPageThumbnails = false
            isAreaSelectionMode = false
            selectedBookmarkID = nil
            editingBookmarkID = nil
        }
        if preserveSearch {
            if !searchQuery.isEmpty { pendingSearchAfterDocumentAttach = searchQuery }
        } else {
            searchHits = []
            searchQuery = ""
            hasSearchedCurrentQuery = false
            lastSearchedQuery = ""
            lastSearchedExactMatch = false
            pendingSearchAfterDocumentAttach = nil
        }
        invalidateResearchIndex()
        attachBookmarks()
        refreshAnnotationsIndex()
        scheduleHoverPeekLayoutPrewarm(invalidateExisting: invalidatePrewarmCache)
    }

    public func cleanup() {
        saveCurrentPosition(immediate: true)
        teardownTransientOverlays(stopWatcher: true)
        settingsCancellables.removeAll()
        SharedDocumentSync.shared.unregister(self)
    }

    public func setAppearance(_ mode: ReadingAppearance) {
        appearance = mode
        AppSettings.shared.defaultAppearance = mode
    }

    public func confirmDiscardOrSaveIfDirty(clearDirtyOnDiscard: Bool = true) -> Bool {
        guard hasUnsavedAnnotations, document != nil else { return true }
        if AppSettings.shared.autoSaveAnnotations, saveAnnotationsToPDF(silent: true) { return true }
        let name = fileURL?.lastPathComponent ?? "PDF"
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = tr("文档有未保存的修改", "Unsaved Changes")
        alert.informativeText = tr("「\(name)」包含尚未保存的标注或页面修改。是否在继续前保存？", "\"\(name)\" has unsaved annotations or page edits. Do you want to save before continuing?")
        alert.addButton(withTitle: tr("保存", "Save"))
        alert.addButton(withTitle: tr("不保存", "Don't Save"))
        alert.addButton(withTitle: tr("取消", "Cancel"))
        switch alert.runModal() {
        case .alertFirstButtonReturn: return saveAnnotationsToPDF(silent: false)
        case .alertSecondButtonReturn:
            if clearDirtyOnDiscard { hasUnsavedAnnotations = false }
            return true
        default: return false
        }
    }

    public func openFile(_ url: URL) {
        openFile(url, recordRecent: true)
    }

    func openFile(_ url: URL, recordRecent: Bool) {
        let canonicalNew = url.standardizedFileURL.resolvingSymlinksInPath().path
        if let current = canonicalFilePath, current == canonicalNew, hasLoadedContent { return }
        guard let validated = try? VellumFileSafety.validateDocumentURL(url) else {
            showToast(tr("不支持的文件格式或路径不安全", "Unsupported format or unsafe file path"), isError: true)
            return
        }

        if validated.kind != .pdf {
            guard confirmDiscardOrSaveIfDirty() else { return }
            saveCurrentPosition(immediate: true)
            teardownTransientOverlays(stopWatcher: true)
            resetNavigationHistory()
            documentGeneration += 1
            fileURL = validated.url
            documentKind = validated.kind
            document = nil
            pageCount = 1
            currentPageIndex = 0
            rebuildOutlineIndex(for: nil)
            annotations = []
            searchHits = []
            editHistory = []
            canUndo = false
            hasUnsavedAnnotations = false
            invalidateResearchIndex()
            loadScientificAsset(at: validated.url, kind: validated.kind, resetZoom: true)
            if recordRecent { NSDocumentController.shared.noteNewRecentDocumentURL(validated.url) }
            return
        }

        guard let doc = PDFDocument(url: validated.url), doc.pageCount > 0 else {
            showToast(tr("无法打开文档", "Unable to open PDF file"), isError: true)
            return
        }
        guard confirmDiscardOrSaveIfDirty() else { return }

        saveCurrentPosition(immediate: true)
        teardownTransientOverlays(stopWatcher: true)
        resetNavigationHistory()

        let s = AppSettings.shared
        let saved = s.rememberPosition ? PositionStore.shared.position(for: url) : nil
        displayLayout = saved.map { DisplayLayoutMode.from(raw: $0.displayModeRaw) } ?? s.defaultLayout
        let restorePos = saved ?? s.defaultZoomPreset.scaleFactor.map {
            SavedPosition(pageIndex: 0, pointX: 0, pointY: 99999, scaleFactor: Double($0), autoScales: false, displayModeRaw: s.defaultLayout.pdfDisplayMode.rawValue)
        }
        currentPageIndex = 0
        installPDFDocument(doc, url: url, restorePosition: restorePos, signature: PDFFileWatcher.readSignature(for: url), preserveSearch: false, bumpReloadTrigger: false, invalidatePrewarmCache: false)
        if recordRecent { NSDocumentController.shared.noteNewRecentDocumentURL(url) }
        startWatching(url)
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
                UserDefaults.standard.object(forKey: "vellum.autoHotReload") == nil ? true : UserDefaults.standard.bool(forKey: "vellum.autoHotReload")
            },
            onReload: { [weak self] callbackURL, callbackGen in
                Task { @MainActor in
                    guard let self, self.watcherGeneration == callbackGen,
                          self.canonicalFilePath == callbackURL.standardizedFileURL.resolvingSymlinksInPath().path else { return }
                    self.reloadCurrentDocumentPreservingPosition(fromExternalWatcher: true)
                }
            }
        )
        w.start()
        watcher = w
    }

    func applySiblingDocumentUpdate(pdfData: Data, signature: PDFFileWatcher.FileSignature?) {
        guard !hasUnsavedAnnotations, let url = fileURL, let syncedDoc = PDFDocument(data: pdfData), syncedDoc.pageCount > 0 else { return }
        let snapshot = captureViewportSnapshot() ?? pendingRestorePosition
        teardownTransientOverlays(stopWatcher: false)
        installPDFDocument(syncedDoc, url: url, restorePosition: snapshot, signature: signature, preserveSearch: true, bumpReloadTrigger: true, invalidatePrewarmCache: true)
    }

    private func loadScientificAsset(at url: URL, kind: VellumDocumentKind, resetZoom: Bool) {
        assetMetadata = try? ScientificAssetInspector.inspect(url: url)
        if resetZoom {
            assetAutoFit = true
            assetZoomScale = 1.0
        }
        if kind == .svg {
            if let rawSVG = try? String(contentsOf: url, encoding: .utf8), !rawSVG.isEmpty {
                svgSourceText = rawSVG
                assetImage = nil
                assetLoadError = nil
            } else {
                svgSourceText = nil
                assetImage = nil
                let msg = tr("无法读取 SVG 矢量源码", "Unable to read SVG source file")
                assetLoadError = msg
                showToast(msg, isError: true)
            }
            return
        }

        svgSourceText = nil
        let decodedCG: CGImage? = (try? ScientificAssetInspector.loadRasterCGImage(from: url)) ?? {
            guard let fallbackImg = NSImage(contentsOf: url),
                  let rawCG = fallbackImg.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
            return ScientificAssetInspector.normalizeToDisplayRGBA(rawCG)
        }()
        if let cg = decodedCG {
            assetImage = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            assetLoadError = nil
        } else {
            assetImage = nil
            let msg = kind == .psd
                ? tr("无法解码此 PSD 文件：请在 Photoshop 保存时勾选「最大兼容性」以写入合成图像层", "Unable to decode PSD: enable 'Maximize Compatibility' in Photoshop to embed a composite image")
                : tr("无法解码该科研素材图像文件", "Unable to decode scientific raster asset")
            assetLoadError = msg
            showToast(msg, isError: true)
        }
    }

    public func reloadCurrentDocumentPreservingPosition(fromExternalWatcher: Bool = false) {
        guard let url = fileURL else { return }
        if documentKind != .pdf {
            guard let validated = try? VellumFileSafety.validateDocumentURL(url) else { return }
            loadScientificAsset(at: validated.url, kind: validated.kind, resetZoom: false)
            if assetLoadError == nil { showToast(tr("素材已刷新", "Asset reloaded")) }
            return
        }
        if hasUnsavedAnnotations {
            if fromExternalWatcher {
                showToast(tr("磁盘文档已更新，当前有未保存修改未自动覆盖", "File updated on disk · Skipped reload to protect unsaved edits"))
                return
            } else if !confirmDiscardOrSaveIfDirty() { return }
        }
        guard let newDoc = PDFDocument(url: url), newDoc.pageCount > 0 else { return }
        let snapshot = captureViewportSnapshot() ?? pendingRestorePosition
        teardownTransientOverlays(stopWatcher: false)
        installPDFDocument(newDoc, url: url, restorePosition: snapshot, signature: PDFFileWatcher.readSignature(for: url), preserveSearch: true, bumpReloadTrigger: true, invalidatePrewarmCache: true)
        showToast(tr("文档已更新 · 已保持原位置", "Document reloaded · Position preserved"))
    }

    // MARK: - Viewport & Navigation

    public func captureViewportSnapshot() -> SavedPosition? {
        guard let pdfView, let doc = pdfView.document, pdfView.bounds.width > 1, pdfView.bounds.height > 1 else { return nil }
        let scrollView = pdfView.enclosingScrollView ?? pdfView.subviews.compactMap({ $0 as? NSScrollView }).first
        let topInset = max(0, scrollView?.contentInsets.top ?? 0)
        let topLeftInView = NSPoint(x: 16, y: max(0, pdfView.bounds.height - topInset - 2))
        let topCenter = NSPoint(x: pdfView.bounds.midX, y: max(0, pdfView.bounds.height - topInset - 24))
        guard let page = pdfView.page(for: topCenter, nearest: true) ?? pdfView.currentPage else { return nil }
        let pagePt = pdfView.convert(topLeftInView, to: page)
        let bounds = page.bounds(for: pdfView.displayBox)
        return SavedPosition(
            pageIndex: doc.index(for: page),
            pointX: Double(min(max(pagePt.x, bounds.minX), bounds.maxX)),
            pointY: Double(min(max(pagePt.y, bounds.minY), bounds.maxY)),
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
              let op = document.printOperation(for: printInfo, scalingMode: .pageScaleToFit, autoRotate: true) else { return }
        op.jobTitle = fileURL?.lastPathComponent ?? "Vellum"
        op.showsPrintPanel = true
        op.showsProgressPanel = true
        op.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    public func saveCurrentPosition(immediate: Bool = false) {
        guard AppSettings.shared.rememberPosition, let url = fileURL, let snap = captureViewportSnapshot() else { return }
        PositionStore.shared.save(snap, for: url, immediate: immediate)
    }

    public func jumpToPage(_ oneBasedPage: Int) {
        guard let pdfView, let doc = pdfView.document else { return }
        let idx = max(0, min(doc.pageCount - 1, oneBasedPage - 1))
        if idx != currentPageIndex { recordJumpAnchorBeforeNavigation() }
        if let page = doc.page(at: idx) {
            (pdfView as? InteractivePDFView)?.onExplicitNavigation?()
            if currentPageIndex != idx { currentPageIndex = idx }
            pdfView.go(to: page)
        }
    }

    public func jumpToAnnotation(_ item: AnnotationItem) {
        guard let pdfView else { return }
        recordJumpAnchorBeforeNavigation()
        pdfView.go(to: PDFDestination(page: item.page, at: NSPoint(x: item.bounds.minX, y: item.bounds.maxY + 40)))
    }

    public func goToPreviousPage() { pdfView?.goToPreviousPage(nil) }
    public func goToNextPage() { pdfView?.goToNextPage(nil) }

    private func applyScaleFactor(_ fixedScale: CGFloat?) {
        guard let pdfView else { return }
        if let fixedScale {
            pdfView.autoScales = false
            pdfView.scaleFactor = min(max(fixedScale, pdfView.minScaleFactor), pdfView.maxScaleFactor)
        } else {
            pdfView.autoScales = true
        }
        scalePercent = Int((pdfView.scaleFactor * 100).rounded())
        saveCurrentPosition()
    }

    public func zoomIn() {
        if let pdfView {
            applyScaleFactor(pdfView.scaleFactor * 1.15)
        } else if documentKind != .pdf, hasLoadedContent {
            assetAutoFit = false
            assetZoomScale = ScientificAssetViewportGeometry.clampedZoom(assetZoomScale * 1.2)
        }
    }

    public func zoomOut() {
        if let pdfView {
            applyScaleFactor(pdfView.scaleFactor / 1.15)
        } else if documentKind != .pdf, hasLoadedContent {
            assetAutoFit = false
            assetZoomScale = ScientificAssetViewportGeometry.clampedZoom(assetZoomScale / 1.2)
        }
    }

    public func zoomToFit() {
        if pdfView != nil {
            applyScaleFactor(nil)
        } else if documentKind != .pdf, hasLoadedContent {
            assetAutoFit = true
        }
    }

    public func zoomActualSize() {
        if pdfView != nil {
            applyScaleFactor(1.0)
        } else if documentKind != .pdf, hasLoadedContent {
            assetAutoFit = false
            assetZoomScale = 1.0
        }
    }

    // MARK: - Unified Chronological Undo & Annotations

    private func pushUndo(_ payload: DocumentUndoEntry.Payload) {
        editHistory.append(DocumentUndoEntry(generation: documentGeneration, payload: payload))
        if editHistory.count > 40 { editHistory.removeFirst() }
        canUndo = !editHistory.isEmpty
    }

    private func finalizeAnnotationMutation(toastZh: String? = nil, toastEn: String? = nil, dismissPopovers: Bool = false) {
        if dismissPopovers { dismissAnnotationPopovers() }
        pdfView?.needsDisplay = true
        refreshAnnotationsIndex()
        let saved = persistMutationAndCheck()
        if let toastZh, let toastEn, (saved || !AppSettings.shared.autoSaveAnnotations) {
            showToast(tr(toastZh, toastEn))
        }
    }

    public func undoLastEdit() {
        while let top = editHistory.last, top.generation != documentGeneration { editHistory.removeLast() }
        guard let entry = editHistory.popLast() else { canUndo = false; return }
        canUndo = !editHistory.isEmpty

        switch entry.payload {
        case let .addedAnnotation(page, annotation):
            page.removeAnnotation(annotation)
            finalizeAnnotationMutation(toastZh: "已撤销标注操作", toastEn: "Annotation undone", dismissPopovers: true)
        case let .removedAnnotation(page, annotation):
            page.addAnnotation(annotation)
            finalizeAnnotationMutation(toastZh: "已撤销标注操作", toastEn: "Annotation undone", dismissPopovers: true)
        case let .modifiedAnnotation(annotation, oldColor, oldInterior, oldType, oldContents):
            annotation.color = oldColor
            annotation.interiorColor = oldInterior
            annotation.type = oldType
            annotation.contents = oldContents
            finalizeAnnotationMutation(toastZh: "已撤销标注操作", toastEn: "Annotation undone", dismissPopovers: true)
        case let .replacedAnnotations(page, added, removed):
            page.removeAnnotation(added)
            for old in removed { page.addAnnotation(old) }
            finalizeAnnotationMutation(toastZh: "已撤销标注操作", toastEn: "Annotation undone", dismissPopovers: true)
        case let .insertedPages(indices):
            guard let doc = document else { return }
            PageStructuralOps.undoInsertedPages(indices, in: doc)
            let nextSel = max(0, min(doc.pageCount - 1, indices.min() ?? 0))
            finishPageMutation(newSelection: showPageThumbnails ? [nextSel] : [], toastZh: "已撤销页面插入", toastEn: "Page insertion undone")
        case let .rotatedPages(indices, deltaDegrees):
            guard let doc = document else { return }
            PageStructuralOps.rotatePages(at: indices, by: -deltaDegrees, in: doc)
            finishPageMutation(newSelection: Set(indices.filter { $0 >= 0 && $0 < doc.pageCount }), toastZh: "已撤销页面旋转", toastEn: "Page rotation undone")
        case let .documentSnapshot(snapshotData, bookmarkIndexMap):
            guard let restoredDoc = PDFDocument(data: snapshotData), restoredDoc.pageCount > 0 else { return }
            let snap = captureViewportSnapshot()
            dismissAnnotationPopovers()
            editHistory.removeAll { if case .documentSnapshot = $0.payload { return false } else { return true } }
            canUndo = !editHistory.isEmpty
            pendingRestorePosition = snap
            pendingBookmarkIndexMap = bookmarkIndexMap
            document = restoredDoc
            finishPageMutation(newSelection: showPageThumbnails ? [max(0, min(restoredDoc.pageCount - 1, currentPageIndex))] : [], toastZh: "已撤销页面操作", toastEn: "Page edit undone")
        }
    }

    public func dismissAnnotationPopovers() {
        selectionPopover = nil
        editingAnnotation = nil
    }

    public func refreshAnnotationsIndex() {
        annotations = document.map(AnnotationEngine.extractAnnotations(from:)) ?? []
    }

    public var filteredAnnotations: [AnnotationItem] {
        annotationColorFilter.map { filter in annotations.filter { $0.color == filter } } ?? annotations
    }

    public func applyTextAnnotation(kind: AnnotationKind, color: AnnotationColor, openNoteEditorAfter: Bool = false) {
        guard let ctx = selectionPopover else { return }
        let s = AppSettings.shared
        let created = AnnotationEngine.createTextMarkup(from: ctx.selection, kind: kind, color: color, highlightOpacity: s.highlightOpacity)
        guard let first = created.first else { dismissAnnotationPopovers(); return }
        for pair in created {
            pushUndo(pair.removed.isEmpty ? .addedAnnotation(page: pair.page, annotation: pair.annotation) : .replacedAnnotations(page: pair.page, added: pair.annotation, removed: pair.removed))
        }
        pdfView?.clearSelection()
        activeMarkupKind = kind
        s.defaultAnnotationColor = color
        refreshAnnotationsIndex()
        let ok = persistMutationAndCheck()
        if openNoteEditorAfter {
            selectionPopover = nil
            editingAnnotation = ExistingAnnotationContext(annotation: first.annotation, page: first.page, kind: kind, color: color, anchorPoint: ctx.anchorPoint, openNoteEditor: true)
        } else {
            dismissAnnotationPopovers()
            if ok || !s.autoSaveAnnotations { showToast(tr("已添加\(kind.label(english: false))", "\(kind.label(english: true)) added")) }
        }
    }

    public func addRectangleAnnotation(page: PDFPage, rect: CGRect, anchorPoint: CGPoint) {
        let s = AppSettings.shared
        let color = s.defaultAnnotationColor
        let annot = AnnotationEngine.createRectangle(on: page, rect: rect, color: color, highlightOpacity: s.highlightOpacity)
        pushUndo(.addedAnnotation(page: page, annotation: annot))
        editingAnnotation = ExistingAnnotationContext(annotation: annot, page: page, kind: .rectangle, color: color, anchorPoint: anchorPoint)
        finalizeAnnotationMutation(toastZh: "已添加区域框选", toastEn: "Area box added")
    }

    private func mutateEditingAnnotation(toastZh: String? = nil, toastEn: String? = nil, apply: (ExistingAnnotationContext) -> ExistingAnnotationContext?) {
        guard let ctx = editingAnnotation else { return }
        pushUndo(.modifiedAnnotation(annotation: ctx.annotation, oldColor: ctx.annotation.color, oldInterior: ctx.annotation.interiorColor, oldType: ctx.annotation.type, oldContents: ctx.annotation.contents))
        if let updated = apply(ctx) { editingAnnotation = updated }
        finalizeAnnotationMutation(toastZh: toastZh, toastEn: toastEn)
    }

    public func updateEditingAnnotationColor(_ newColor: AnnotationColor) {
        mutateEditingAnnotation { ctx in
            let s = AppSettings.shared
            AnnotationEngine.applyStyle(to: ctx.annotation, kind: ctx.kind, color: newColor, highlightOpacity: s.highlightOpacity)
            s.defaultAnnotationColor = newColor
            return ExistingAnnotationContext(annotation: ctx.annotation, page: ctx.page, kind: ctx.kind, color: newColor, anchorPoint: ctx.anchorPoint)
        }
    }

    public func updateEditingAnnotationKind(_ newKind: AnnotationKind) {
        guard let ctx = editingAnnotation, ctx.kind.isTextMarkup, newKind.isTextMarkup else { return }
        mutateEditingAnnotation { cur in
            AnnotationEngine.applyStyle(to: cur.annotation, kind: newKind, color: cur.color, highlightOpacity: AppSettings.shared.highlightOpacity)
            return ExistingAnnotationContext(annotation: cur.annotation, page: cur.page, kind: newKind, color: cur.color, anchorPoint: cur.anchorPoint)
        }
    }

    public func updateEditingAnnotationNote(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        mutateEditingAnnotation(toastZh: "笔记已保存", toastEn: "Note saved") { ctx in
            ctx.annotation.contents = trimmed.isEmpty ? nil : trimmed
            return nil
        }
    }

    public func copyEditingAnnotationText() {
        guard let ctx = editingAnnotation else { return }
        let text = AnnotationEngine.extractQuotedText(for: ctx.annotation, on: ctx.page)
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        showToast(tr("已复制标注文字", "Copied annotated text"))
    }

    public func deleteEditingAnnotation() {
        guard let ctx = editingAnnotation else { return }
        deleteAnnotation(ctx.annotation, on: ctx.page)
        dismissAnnotationPopovers()
    }

    public func deleteAnnotation(_ annotation: PDFAnnotation, on page: PDFPage) {
        page.removeAnnotation(annotation)
        pushUndo(.removedAnnotation(page: page, annotation: annotation))
        finalizeAnnotationMutation(toastZh: "已删除标注", toastEn: "Annotation deleted")
    }

    @discardableResult
    private func persistMutationAndCheck() -> Bool {
        hasUnsavedAnnotations = true
        return AppSettings.shared.autoSaveAnnotations ? saveAnnotationsToPDF(silent: true) : false
    }

    @discardableResult
    public func saveAnnotationsToPDF(silent: Bool = false) -> Bool {
        guard let doc = document, let url = fileURL else { return false }
        if let expected = lastKnownDiskSignature, let currentDiskSig = PDFFileWatcher.readSignature(for: url), currentDiskSig != expected {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = tr("检测到外部修改冲突", "External File Change Detected")
            alert.informativeText = tr("磁盘上的「\(url.lastPathComponent)」已被其他程序修改。是否覆盖磁盘文件？", "\"\(url.lastPathComponent)\" was modified on disk by another process. Overwrite it with your changes?")
            alert.addButton(withTitle: tr("覆盖保存", "Overwrite"))
            alert.addButton(withTitle: tr("取消", "Cancel"))
            if alert.runModal() != .alertFirstButtonReturn {
                hasUnsavedAnnotations = true
                return false
            }
        }
        guard let pdfData = doc.dataRepresentation() else {
            hasUnsavedAnnotations = true
            showToast(tr("保存失败：无法序列化文档", "Save failed: unable to serialize PDF"), isError: true)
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
                SharedDocumentSync.shared.broadcastDocumentSaved(canonicalPath: canonical, pdfData: pdfData, signature: newSig, from: windowID)
            }
            if !silent { showToast(tr("标注已保存", "Annotations saved")) }
            return true
        } catch {
            watcher?.endSelfWrite(writtenSignature: nil)
            hasUnsavedAnnotations = true
            showToast(tr("保存失败：\(error.localizedDescription)", "Save failed: \(error.localizedDescription)"), isError: true)
            return false
        }
    }

    public func copyAnnotationsAsMarkdown() {
        let items = filteredAnnotations
        guard !items.isEmpty else { showToast(tr("暂无可导出的标注", "No annotations to export")); return }
        let title = fileURL?.deletingPathExtension().lastPathComponent ?? "Vellum"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(AnnotationEngine.exportMarkdown(title: title, items: items, english: AppSettings.shared.isEnglish), forType: .string)
        showToast(tr("已复制 \(items.count) 条标注摘录", "Copied \(items.count) annotations as Markdown"))
    }

    public func exportAnnotationsToMarkdownFile() {
        let items = filteredAnnotations
        guard !items.isEmpty else { showToast(tr("暂无可导出的标注", "No annotations to export")); return }
        let title = fileURL?.deletingPathExtension().lastPathComponent ?? "Vellum"
        let md = AnnotationEngine.exportMarkdown(title: title, items: items, english: AppSettings.shared.isEnglish)
        runModalSaveExport(defaultFilename: "\(title)-notes.md", contentType: .plainText) { dest in
            try VellumFileSafety.atomicWriteUTF8Text(md, to: dest)
            return ("已导出至 \(dest.lastPathComponent)", "Exported to \(dest.lastPathComponent)")
        }
    }

    // MARK: - Contact Sheet Selection, Bookmarks & Page Operations

    public func setPageThumbnailsVisible(_ visible: Bool) {
        guard document != nil, visible != showPageThumbnails else { return }
        dismissAnnotationPopovers()
        isAreaSelectionMode = false
        showPageThumbnails = visible
        if visible {
            if selectedPageIndices.isEmpty && pageCount > 0 { syncSidebarSelectionToCurrentPageForcing() }
        } else {
            clearThumbnailSelection()
        }
    }

    public func selectThumbnail(index: Int, commandPressed: Bool, shiftPressed: Bool) {
        guard index >= 0 && index < pageCount else { return }
        if shiftPressed, let anchor = lastSelectedPageIndex {
            let span = Set(min(anchor, index)...max(anchor, index))
            selectedPageIndices = commandPressed ? selectedPageIndices.union(span) : span
        } else if commandPressed {
            if selectedPageIndices.remove(index) == nil {
                selectedPageIndices.insert(index)
                lastSelectedPageIndex = index
            }
        } else {
            selectedPageIndices = [index]
            lastSelectedPageIndex = index
        }
    }

    public func sidebarTargets(for index: Int) -> [Int]? {
        selectedPageIndices.count > 1 && selectedPageIndices.contains(index) ? nil : [index]
    }

    public func syncSidebarSelectionToCurrentPage() {
        guard !showPageThumbnails, selectedPageIndices.count <= 1, pageCount > 0 else { return }
        let cur = max(0, min(pageCount - 1, currentPageIndex))
        if selectedPageIndices != [cur] { selectedPageIndices = [cur]; lastSelectedPageIndex = cur }
    }

    public func syncSidebarSelectionToCurrentPageForcing() {
        guard pageCount > 0 else { return }
        let cur = max(0, min(pageCount - 1, currentPageIndex))
        selectedPageIndices = [cur]
        lastSelectedPageIndex = cur
    }

    public func selectAllThumbnails() { if pageCount > 0 { selectedPageIndices = Set(0..<pageCount) } }
    public func clearThumbnailSelection() { selectedPageIndices = []; lastSelectedPageIndex = nil }

    func effectivePageTargets(explicit: [Int]? = nil) -> [Int] {
        guard let doc = document, doc.pageCount > 0 else { return [] }
        if let explicit { return Array(Set(explicit.filter { $0 >= 0 && $0 < doc.pageCount })).sorted() }
        if (showPageThumbnails && !selectedPageIndices.isEmpty) || selectedPageIndices.count > 1 {
            return selectedPageIndices.filter { $0 >= 0 && $0 < doc.pageCount }.sorted()
        }
        return [max(0, min(doc.pageCount - 1, currentPageIndex))]
    }

    private func resolvedInsertionIndex(explicit: Int?, in doc: PDFDocument) -> Int {
        if let explicit { return max(0, min(doc.pageCount, explicit)) }
        return effectivePageTargets().last.map { min(doc.pageCount, $0 + 1) } ?? doc.pageCount
    }

    private func pushPageUndoSnapshot() {
        guard let data = document?.dataRepresentation() else { return }
        pushUndo(.documentSnapshot(data, bookmarkIndexMap: Dictionary(uniqueKeysWithValues: bookmarks.map { ($0.id, $0.pageIndex) })))
    }

    public var bookmarks: [StoredBookmark] {
        guard let url = fileURL, let document else { return [] }
        return BookmarkStore.shared.bookmarks(for: url).filter { $0.pageIndex < document.pageCount }
    }

    public func addBookmark() {
        guard let url = fileURL, let doc = document, doc.pageCount > 0 else { return }
        let index = max(0, min(doc.pageCount - 1, currentPageIndex))
        guard let bookmark = BookmarkStore.shared.add(for: url, pageIndex: index) else {
            showToast(tr("本页已有书签", "This page is already bookmarked"))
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

    public func jumpToBookmark(_ bookmark: StoredBookmark) { jumpToPage(bookmark.pageIndex + 1) }
    public func beginBookmarkRename(_ bookmark: StoredBookmark) { bookmarkTitleDraft = bookmark.title ?? ""; editingBookmarkID = bookmark.id }
    public func cancelBookmarkRename() { editingBookmarkID = nil }

    public func commitBookmarkRename() {
        guard let id = editingBookmarkID, let url = fileURL else { return }
        editingBookmarkID = nil
        BookmarkStore.shared.rename(id: id, to: bookmarkTitleDraft, for: url)
    }

    private func attachBookmarks() {
        guard let url = fileURL, let doc = document, doc.pageCount > 0 else { bookmarkPages = [:]; return }
        bookmarkPages = Dictionary(uniqueKeysWithValues: BookmarkStore.shared.bookmarks(for: url)
            .filter { $0.pageIndex < doc.pageCount }
            .compactMap { bm in doc.page(at: bm.pageIndex).map { (bm.id, $0) } })
    }

    private func reconcileBookmarks() {
        guard let url = fileURL, let doc = document, doc.pageCount > 0 else { return }
        let indexMapBeforeEdit = pendingBookmarkIndexMap
        pendingBookmarkIndexMap = nil
        let list = BookmarkStore.shared.bookmarks(for: url)
        guard !list.isEmpty || !bookmarkPages.isEmpty else { return }

        var pages = bookmarkPages
        var kept: [StoredBookmark] = []
        for var bookmark in list {
            let page: PDFPage? = if let indexMapBeforeEdit {
                doc.page(at: indexMapBeforeEdit[bookmark.id] ?? bookmark.pageIndex)
            } else if let tracked = pages[bookmark.id], doc.index(for: tracked) != NSNotFound {
                tracked
            } else if pages[bookmark.id] != nil {
                nil
            } else {
                doc.page(at: bookmark.pageIndex)
            }
            guard let page else { pages[bookmark.id] = nil; continue }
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
        let keepSidebar = selectedPageIndices.count > 1
        selectedPageIndices = (showPageThumbnails || keepSidebar) ? newSelection.filter { $0 >= 0 && $0 < doc.pageCount } : []
        lastSelectedPageIndex = selectedPageIndices.sorted().last
        rebuildOutlineIndex(for: doc)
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
        if persistMutationAndCheck() || !AppSettings.shared.autoSaveAnnotations { showToast(tr(toastZh, toastEn)) }
    }

    public func insertBlankPage(at explicitIndex: Int? = nil) {
        guard let doc = document else { return }
        let insertIdx = resolvedInsertionIndex(explicit: explicitIndex, in: doc)
        let refPage = doc.page(at: max(0, min(doc.pageCount - 1, insertIdx - 1))) ?? doc.page(at: 0)
        guard let blank = PageStructuralOps.makeBlankPage(matching: refPage) else { return }
        let inserted = PageStructuralOps.insertPages([blank], into: doc, at: insertIdx)
        pushUndo(.insertedPages(indices: inserted))
        finishPageMutation(newSelection: Set(inserted), toastZh: "已在第 \(insertIdx + 1) 页插入空白页", toastEn: "Inserted blank page at page \(insertIdx + 1)")
    }

    public func appendPDFFiles(_ urls: [URL], at explicitIndex: Int? = nil) {
        guard let doc = document else { return }
        var incoming: [PDFPage] = []
        for url in urls where url.pathExtension.lowercased() == "pdf" {
            if let extDoc = PDFDocument(url: url), extDoc.pageCount > 0 {
                incoming.append(contentsOf: PageStructuralOps.clonePagesInMemory((0..<extDoc.pageCount).compactMap(extDoc.page(at:))))
            }
        }
        guard !incoming.isEmpty else { return }
        let insertIdx = resolvedInsertionIndex(explicit: explicitIndex, in: doc)
        pushPageUndoSnapshot()
        let inserted = PageStructuralOps.insertPages(incoming, into: doc, at: insertIdx)
        finishPageMutation(newSelection: Set(inserted), toastZh: "已插入 \(inserted.count) 页文档", toastEn: "Inserted \(inserted.count) page(s)")
    }

    public func promptAppendPDFFile(at explicitIndex: Int? = nil) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        if panel.runModal() == .OK { appendPDFFiles(panel.urls, at: explicitIndex) }
    }

    public func rotateSelectedPages(by deltaDegrees: Int = 90, explicitIndices: [Int]? = nil) {
        guard let doc = document else { return }
        let targets = effectivePageTargets(explicit: explicitIndices)
        guard !targets.isEmpty else { return }
        pushUndo(.rotatedPages(indices: targets, deltaDegrees: deltaDegrees))
        PageStructuralOps.rotatePages(at: targets, by: deltaDegrees, in: doc)
        finishPageMutation(newSelection: Set(targets), toastZh: "已旋转 \(targets.count) 页", toastEn: "Rotated \(targets.count) page(s)")
    }

    public func copySelectedPages(explicitIndices: [Int]? = nil) {
        guard let doc = document else { return }
        let pages = effectivePageTargets(explicit: explicitIndices).compactMap(doc.page(at:))
        guard !pages.isEmpty else { return }
        if PDFPageClipboard.shared.copy(pages: pages) {
            showToast(tr("已复制 \(pages.count) 页", "Copied \(pages.count) page(s)"))
        } else {
            showToast(tr("复制页面失败", "Failed to copy page(s)"), isError: true)
        }
    }

    public func pasteCopiedPages(at explicitIndex: Int? = nil) {
        guard let doc = document else { return }
        let pages = PDFPageClipboard.shared.makePagesForPaste()
        guard !pages.isEmpty else {
            showToast(tr("剪贴板中没有可粘贴的页面", "No copied pages in clipboard"), isError: true)
            return
        }
        let inserted = PageStructuralOps.insertPages(pages, into: doc, at: resolvedInsertionIndex(explicit: explicitIndex, in: doc))
        pushUndo(.insertedPages(indices: inserted))
        finishPageMutation(newSelection: Set(inserted), toastZh: "已粘贴 \(inserted.count) 页", toastEn: "Pasted \(inserted.count) page(s)")
    }

    public func extractSelectedPages(explicitIndices: [Int]? = nil) {
        guard let doc = document else { return }
        let targets = effectivePageTargets(explicit: explicitIndices)
        guard !targets.isEmpty, let extracted = PageStructuralOps.extractDocument(from: doc, indices: targets) else { return }
        let baseName = fileURL?.deletingPathExtension().lastPathComponent ?? "Vellum"
        runModalSaveExport(
            defaultFilename: "\(baseName)-extracted.pdf",
            contentType: .pdf,
            failureZhPrefix: "提取失败",
            failureEnPrefix: "Extract failed"
        ) { dest in
            try VellumFileSafety.atomicWriteValidatedDocument(extracted, to: dest)
            return ("已提取 \(targets.count) 页至 \(dest.lastPathComponent)", "Extracted \(targets.count) page(s) to \(dest.lastPathComponent)")
        }
    }

    public func deleteSelectedPages(explicitIndices: [Int]? = nil) {
        guard let doc = document else { return }
        let targets = effectivePageTargets(explicit: explicitIndices)
        guard !targets.isEmpty else { return }
        guard targets.count < doc.pageCount else {
            showToast(tr("至少需要保留 1 页，无法删除全部页面", "Cannot delete all pages — at least 1 page must remain"), isError: true)
            return
        }
        pushPageUndoSnapshot()
        for idx in targets.reversed() { doc.removePage(at: idx) }
        finishPageMutation(newSelection: [max(0, min(doc.pageCount - 1, targets.first ?? 0))], toastZh: "已删除 \(targets.count) 页", toastEn: "Deleted \(targets.count) page(s)")
    }

    @discardableResult
    public func movePages(draggedSourceIndex: Int, to destinationSlot: Int) -> Bool {
        guard let doc = document, draggedSourceIndex >= 0, draggedSourceIndex < doc.pageCount else { return false }
        let moving = (selectedPageIndices.contains(draggedSourceIndex) && (showPageThumbnails || selectedPageIndices.count > 1))
            ? selectedPageIndices.filter { $0 >= 0 && $0 < doc.pageCount }.sorted()
            : [draggedSourceIndex]
        return movePages(indices: moving, to: destinationSlot)
    }

    @discardableResult
    public func movePages(indices: [Int], to destinationSlot: Int) -> Bool {
        guard let doc = document else { return false }
        let valid = Array(Set(indices.filter { $0 >= 0 && $0 < doc.pageCount })).sorted()
        guard !valid.isEmpty, PageStructuralOps.moveChangesOrder(pageCount: doc.pageCount, selectedIndices: valid, to: destinationSlot) else { return false }
        pushPageUndoSnapshot()
        let landed = PageStructuralOps.reorderPages(in: doc, selectedIndices: valid, to: destinationSlot)
        finishPageMutation(newSelection: Set(landed), toastZh: "已调整 \(valid.count) 页顺序", toastEn: "Reordered \(valid.count) page(s)")
        return true
    }

    // MARK: - Search & Status Toast

    public static func isASCIIWordUnit(_ unit: UInt16) -> Bool { ResearchDocumentIndexer.isASCIIWordUnit(unit) }

    public static func matchesExactBoundaries(leadingText: String, leadingRange: NSRange, trailingText: String, trailingRange: NSRange, query: String) -> Bool {
        ResearchDocumentIndexer.matchesExactBoundaries(leadingText: leadingText, leadingRange: leadingRange, trailingText: trailingText, trailingRange: trailingRange, query: query)
    }

    private static func selectionMatchesExact(_ sel: PDFSelection, query: String) -> Bool {
        if let raw = sel.string {
            let norm = raw.replacingOccurrences(of: "\r\n", with: " ").replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
            if raw != query && norm != query { return false }
        }
        guard let firstPage = sel.pages.first, let lastPage = sel.pages.last else { return true }
        let firstCount = sel.numberOfTextRanges(on: firstPage), lastCount = sel.numberOfTextRanges(on: lastPage)
        guard firstCount > 0, lastCount > 0 else { return true }
        return matchesExactBoundaries(leadingText: firstPage.string ?? "", leadingRange: sel.range(at: 0, on: firstPage), trailingText: lastPage.string ?? "", trailingRange: sel.range(at: lastCount - 1, on: lastPage), query: query)
    }

    public func toggleSearchExactMatch() {
        searchExactMatch.toggle()
        if !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { performSearch(searchQuery) }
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
        var selections = doc.findString(trimmed, withOptions: searchExactMatch ? [] : [.caseInsensitive])
        if searchExactMatch { selections = selections.filter { Self.selectionMatchesExact($0, query: trimmed) } }
        let hits: [SearchHit] = selections.prefix(250).compactMap { sel in
            guard let page = sel.pages.first else { return nil }
            let idx = doc.index(for: page)
            let extended = (sel.copy() as? PDFSelection) ?? sel
            extended.extendForLineBoundaries()
            let snippet = (extended.string ?? sel.string ?? trimmed).replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            return SearchHit(selection: sel, pageIndex: idx, pageLabel: "\(idx + 1)", snippet: String(snippet.prefix(110)))
        }
        let previousIndex = activeSearchIndex
        searchHits = hits
        pdfView?.highlightedSelections = hits.isEmpty ? nil : hits.map(\.selection)
        if moveToFirstHit {
            activeSearchIndex = 0
            if let first = hits.first { selectSearchHit(at: 0, focus: first) } else { pdfView?.clearSelection() }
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

    public func submitSearch() {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, trimmed == lastSearchedQuery, searchExactMatch == lastSearchedExactMatch, !searchHits.isEmpty {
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
            Task { @MainActor in withAnimation(.easeOut(duration: 0.25)) { self?.statusMessage = nil } }
        }
        statusDismissTask = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: item)
    }

    private func rebuildOutlineIndex(for doc: PDFDocument?) {
        guard let doc else {
            outlineNodes = []
            flattenedOutline = []
            outlineNodesByID = [:]
            outlineSyncIndex = OutlineSyncIndex(entries: [])
            return
        }
        let tree = OutlineNode.buildTree(from: doc.outlineRoot, in: doc)
        var flat: [(node: OutlineNode, depth: Int)] = []
        var byID: [String: OutlineNode] = [:]
        var syncEntries: [OutlineSyncEntry] = []
        func walk(_ nodes: [OutlineNode], depth: Int) {
            for node in nodes {
                flat.append((node, depth))
                byID[node.id] = node
                if let idx = node.pageIndex {
                    syncEntries.append(OutlineSyncEntry(id: node.id, pageIndex: idx, depth: depth))
                }
                if let kids = node.children { walk(kids, depth: depth + 1) }
            }
        }
        walk(tree, depth: 0)
        outlineNodes = tree
        flattenedOutline = flat
        outlineNodesByID = byID
        outlineSyncIndex = OutlineSyncIndex(entries: syncEntries)
    }

    public func outlineNode(id: String) -> OutlineNode? {
        outlineNodesByID[id]
    }

    public func navigateToDestination(_ rawDest: PDFDestination, recordHistory: Bool = true) {
        guard let targetPage = rawDest.page, targetPage.document === document, let view = pdfView else { return }
        if recordHistory { recordJumpAnchorBeforeNavigation() }
        let safePt = ViewportOverlayGeometry.sanitizeDestinationPoint(
            rawPoint: rawDest.point,
            pageBounds: targetPage.bounds(for: view.displayBox)
        )
        view.go(to: PDFDestination(page: targetPage, at: safePt))
        (view as? InteractivePDFView)?.updateScrollHUDImmediate()
    }
}
