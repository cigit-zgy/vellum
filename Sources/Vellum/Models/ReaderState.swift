import AppKit
import Combine
import Foundation
import PDFKit
import SwiftUI
import VellumCore

/// Broadcasts saved PDF revisions across sibling Split View / multi-tab panes viewing the same file.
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

    func broadcastDocumentSaved(
        canonicalPath: String,
        pdfData: Data,
        signature: PDFFileWatcher.FileSignature?,
        from senderID: UUID
    ) {
        listeners.removeAll { $0.state == nil }
        for entry in listeners {
            guard let target = entry.state, target.windowID != senderID, target.canonicalFilePath == canonicalPath else { continue }
            target.applySiblingDocumentUpdate(pdfData: pdfData, signature: signature)
        }
    }
}

/// Per-pane / per-tab reader state with algebraic chronological undo, conflict-checked atomic saves,
/// live Preferences streaming, and cross-pane synchronization.
@MainActor
public final class ReaderState: ObservableObject {
    public let windowID = UUID()

    @Published public var fileURL: URL?
    @Published public var document: PDFDocument?
    @Published public var currentPageIndex: Int = 0
    @Published public var pageCount: Int = 0
    @Published public var scalePercent: Int = 100
    @Published public var displayLayout: DisplayLayoutMode
    @Published public var appearance: ReadingAppearance
    @Published public var sidebarTab: SidebarTab = .thumbnails
    @Published public var outlineNodes: [OutlineNode] = []
    @Published public var selectedOutlineID: String? = nil

    // Search
    @Published public var searchQuery: String = ""
    @Published public var searchExactMatch: Bool = false
    @Published public var searchHits: [SearchHit] = []
    @Published public var activeSearchIndex: Int = 0
    @Published public var showSearchBar: Bool = false
    @Published public private(set) var hasSearchedCurrentQuery: Bool = false
    @Published public var searchFocusToken: Int = 0
    private var lastSearchedQuery: String = ""
    private var lastSearchedExactMatch: Bool = false

    // Annotations
    @Published public var annotations: [AnnotationItem] = []
    @Published public var annotationColorFilter: AnnotationColor? = nil
    @Published public var activeMarkupKind: AnnotationKind = .highlight
    @Published public var continuousMarkupKind: AnnotationKind? = nil
    @Published public var isAreaSelectionMode: Bool = false
    @Published public var selectionPopover: SelectionPopoverContext? = nil
    @Published public var selectedAnnotation: SelectedAnnotationContext? = nil
    @Published public var editingAnnotation: ExistingAnnotationContext? = nil
    @Published public var hasUnsavedAnnotations: Bool = false

    // Contact Sheet / Page Selection
    @Published public var showPageThumbnails: Bool = false
    @Published public var selectedPageIndices: Set<Int> = []
    @Published public var lastSelectedPageIndex: Int? = nil
    @Published public var pageMutationToken: Int = 0

    // Bookmarks
    @Published public var selectedBookmarkID: UUID?
    @Published public var editingBookmarkID: UUID?
    @Published public var bookmarkTitleDraft: String = ""
    private var bookmarkPages: [UUID: PDFPage] = [:]
    private var pendingBookmarkIndexMap: [UUID: Int]?

    // Unified Undo
    @Published public var canUndo: Bool = false
    private var editHistory: [DocumentUndoEntry] = []
    private var documentGeneration: Int = 0

    // Status Toast & Reload Counters
    @Published public var statusMessage: String?
    @Published public var statusIsError: Bool = false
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

    public var canonicalFilePath: String? {
        fileURL.map(ExternalPDFURL.canonicalPath(of:))
    }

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
        s.$defaultAppearance.dropFirst().removeDuplicates()
            .sink { [weak self] mode in if let self, self.appearance != mode { self.appearance = mode } }
            .store(in: &settingsCancellables)
        s.$warmthIntensity.dropFirst().removeDuplicates()
            .sink { [weak self] _ in
                guard let self, !AppSettings.shared.isResettingDefaults, self.document != nil, self.appearance != .vellum else { return }
                self.appearance = .vellum
            }
            .store(in: &settingsCancellables)
        s.$darkContrast.dropFirst().removeDuplicates()
            .sink { [weak self] _ in
                guard let self, !AppSettings.shared.isResettingDefaults, self.document != nil, self.appearance != .dark else { return }
                self.appearance = .dark
            }
            .store(in: &settingsCancellables)
        s.$defaultLayout.dropFirst().removeDuplicates()
            .sink { [weak self] layout in if let self, self.displayLayout != layout { self.displayLayout = layout } }
            .store(in: &settingsCancellables)
        s.$defaultZoomPreset.dropFirst().removeDuplicates()
            .sink { [weak self] preset in
                guard let self, let pdfView = self.pdfView, self.document != nil else { return }
                if let fixed = preset.scaleFactor {
                    pdfView.autoScales = false
                    pdfView.scaleFactor = fixed
                } else {
                    pdfView.autoScales = true
                }
                self.scalePercent = Int((pdfView.scaleFactor * 100).rounded())
                self.saveCurrentPosition()
            }
            .store(in: &settingsCancellables)
    }

    public func cleanup() {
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

    // MARK: - Open, Reload & Sync

    public func confirmDiscardOrSaveIfDirty(clearDirtyOnDiscard: Bool = true) -> Bool {
        guard hasUnsavedAnnotations, document != nil else { return true }
        if AppSettings.shared.autoSaveAnnotations, saveAnnotationsToPDF(silent: true) { return true }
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
        case .alertFirstButtonReturn:  return saveAnnotationsToPDF(silent: false)
        case .alertSecondButtonReturn:
            if clearDirtyOnDiscard { hasUnsavedAnnotations = false }
            return true
        default: return false
        }
    }

    public func openFile(_ url: URL) {
        let canonicalNew = ExternalPDFURL.canonicalPath(of: url)
        if canonicalFilePath == canonicalNew, document != nil { return }
        guard let doc = PDFDocument(url: url), doc.pageCount > 0 else {
            showToast(AppSettings.shared.t("无法打开文档", "Unable to open PDF file"), isError: true)
            return
        }
        guard confirmDiscardOrSaveIfDirty() else { return }

        saveCurrentPosition(immediate: true)
        dismissAnnotationPopovers()
        clearSelectedAnnotation()

        let s = AppSettings.shared
        let saved = s.rememberPosition ? PositionStore.shared.position(for: url) : nil
        if let saved {
            pendingRestorePosition = saved
            displayLayout = DisplayLayoutMode.from(raw: saved.displayModeRaw)
        } else {
            displayLayout = s.defaultLayout
            pendingRestorePosition = s.defaultZoomPreset.scaleFactor.map {
                SavedPosition(pageIndex: 0, pointX: 0, pointY: 99999, scaleFactor: Double($0),
                              autoScales: false, displayModeRaw: s.defaultLayout.pdfDisplayMode.rawValue)
            }
        }

        fileURL = url
        installDocument(doc, pageIndex: min(saved?.pageIndex ?? 0, max(0, doc.pageCount - 1)),
                        diskSignature: PDFFileWatcher.readSignature(for: url), resetSearch: true)
        showPageThumbnails = false
        isAreaSelectionMode = false
        continuousMarkupKind = nil
        selectedBookmarkID = nil
        editingBookmarkID = nil
        selectedOutlineID = nil
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
        startWatching(url)
    }

    private func installDocument(
        _ doc: PDFDocument,
        pageIndex: Int,
        diskSignature: PDFFileWatcher.FileSignature?,
        resetSearch: Bool
    ) {
        documentGeneration += 1
        editHistory = []
        canUndo = false
        selectedPageIndices = []
        lastSelectedPageIndex = nil
        document = doc
        lastKnownDiskSignature = diskSignature
        pageCount = doc.pageCount
        currentPageIndex = max(0, min(doc.pageCount - 1, pageIndex))
        outlineNodes = OutlineNode.buildTree(from: doc.outlineRoot)
        pageMutationToken += 1
        hasUnsavedAnnotations = false
        if resetSearch {
            searchHits = []
            searchQuery = ""
            hasSearchedCurrentQuery = false
            lastSearchedQuery = ""
            lastSearchedExactMatch = false
            pendingSearchAfterDocumentAttach = nil
        } else if !searchQuery.isEmpty {
            pendingSearchAfterDocumentAttach = searchQuery
        }
        attachBookmarks()
        refreshAnnotationsIndex()
    }

    private func startWatching(_ url: URL) {
        watcher?.stop()
        watcherGeneration += 1
        let gen = watcherGeneration
        let w = PDFFileWatcher(url: url, generation: gen) { [weak self] callbackURL, callbackGen in
            Task { @MainActor in
                guard let self,
                      self.watcherGeneration == callbackGen,
                      self.canonicalFilePath == ExternalPDFURL.canonicalPath(of: callbackURL) else { return }
                self.reloadCurrentDocumentPreservingPosition(fromExternalWatcher: true)
            }
        }
        w.start()
        watcher = w
    }

    func applySiblingDocumentUpdate(pdfData: Data, signature: PDFFileWatcher.FileSignature?) {
        guard !hasUnsavedAnnotations, let syncedDoc = PDFDocument(data: pdfData), syncedDoc.pageCount > 0 else { return }
        dismissAnnotationPopovers()
        clearSelectedAnnotation()
        pendingRestorePosition = captureViewportSnapshot() ?? pendingRestorePosition
        installDocument(syncedDoc, pageIndex: currentPageIndex, diskSignature: signature ?? lastKnownDiskSignature, resetSearch: false)
        reloadTriggerCount += 1
        if let sig = signature { watcher?.syncKnownSignature(sig) }
    }

    public func reloadCurrentDocumentPreservingPosition(fromExternalWatcher: Bool = false) {
        guard let url = fileURL else { return }
        if hasUnsavedAnnotations {
            if fromExternalWatcher {
                showToast(AppSettings.shared.t("磁盘文档已更新，当前有未保存修改未自动覆盖",
                                               "File updated on disk · Skipped reload to protect unsaved edits"))
                return
            } else if !confirmDiscardOrSaveIfDirty() {
                return
            }
        }
        guard let newDoc = PDFDocument(url: url), newDoc.pageCount > 0 else { return }
        dismissAnnotationPopovers()
        clearSelectedAnnotation()
        pendingRestorePosition = captureViewportSnapshot() ?? pendingRestorePosition
        installDocument(newDoc, pageIndex: currentPageIndex, diskSignature: PDFFileWatcher.readSignature(for: url), resetSearch: false)
        reloadTriggerCount += 1
        showToast(AppSettings.shared.t("文档已更新 · 已保持原位置", "Document reloaded · Position preserved"))
    }

    // MARK: - Viewport, Printing & Navigation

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
        guard let page = doc.page(at: idx) else { return }
        (pdfView as? InteractivePDFView)?.onExplicitNavigation?()
        if currentPageIndex != idx { currentPageIndex = idx }
        pdfView.go(to: page)
    }

    public func jumpToAnnotation(_ item: AnnotationItem) {
        guard let pdfView else { return }
        pdfView.go(to: PDFDestination(page: item.page, at: NSPoint(x: item.bounds.minX, y: item.bounds.maxY + 40)))
        selectAnnotation(item.annotation, on: item.page)
    }

    public func goToPreviousPage() { pdfView?.goToPreviousPage(nil) }
    public func goToNextPage() { pdfView?.goToNextPage(nil) }

    public func zoomIn()         { applyZoom { $0.autoScales = false; $0.scaleFactor = min($0.maxScaleFactor, $0.scaleFactor * 1.15) } }
    public func zoomOut()        { applyZoom { $0.autoScales = false; $0.scaleFactor = max($0.minScaleFactor, $0.scaleFactor / 1.15) } }
    public func zoomToFit()      { applyZoom { $0.autoScales = true } }
    public func zoomActualSize() { applyZoom { $0.autoScales = false; $0.scaleFactor = 1.0 } }

    private func applyZoom(_ mutate: (PDFView) -> Void) {
        guard let pdfView else { return }
        mutate(pdfView)
        scalePercent = Int((pdfView.scaleFactor * 100).rounded())
        saveCurrentPosition()
    }

    // MARK: - Unified Algebraic Undo

    private func pushUndo(_ payload: DocumentUndoEntry.Payload) {
        editHistory.append(DocumentUndoEntry(generation: documentGeneration, payload: payload))
        if editHistory.count > 40 { editHistory.removeFirst() }
        canUndo = !editHistory.isEmpty
    }

    public func undoLastEdit() {
        while let top = editHistory.last, top.generation != documentGeneration { editHistory.removeLast() }
        guard let entry = editHistory.popLast() else { canUndo = false; return }
        canUndo = !editHistory.isEmpty

        switch entry.payload {
        case let .annotationMutation(mutations):
            for m in mutations.reversed() { m.revert() }
            finalizeAnnotationMutation(toastZh: "已撤销标注操作", toastEn: "Annotation undone", clearSelection: true)

        case let .modifiedAnnotation(annotation, oldColor, oldInterior, oldType, oldContents):
            annotation.removeValue(forAnnotationKey: .appearanceDictionary)
            annotation.color = oldColor
            annotation.interiorColor = oldInterior
            annotation.type = oldType
            annotation.contents = oldContents
            finalizeAnnotationMutation(toastZh: "已撤销标注操作", toastEn: "Annotation undone", clearSelection: true)

        case let .documentSnapshot(snapshotData, bookmarkIndexMap):
            guard let restoredDoc = PDFDocument(data: snapshotData), restoredDoc.pageCount > 0 else { return }
            let snap = captureViewportSnapshot()
            dismissAnnotationPopovers()
            clearSelectedAnnotation()
            editHistory.removeAll { if case .documentSnapshot = $0.payload { return false }; return true }
            canUndo = !editHistory.isEmpty
            pendingRestorePosition = snap
            pendingBookmarkIndexMap = bookmarkIndexMap
            document = restoredDoc
            finishPageMutation(
                newSelection: showPageThumbnails ? [max(0, min(restoredDoc.pageCount - 1, currentPageIndex))] : [],
                toastZh: "已撤销页面操作",
                toastEn: "Page edit undone"
            )
        }
    }

    // MARK: - PDF Expert & Apple Preview Annotations

    public func dismissAnnotationPopovers() {
        selectionPopover = nil
        editingAnnotation = nil
    }

    public func selectAnnotation(_ annotation: PDFAnnotation, on page: PDFPage) {
        guard let kind = AnnotationKind.from(annotation: annotation) else { return }
        selectionPopover = nil
        if let editing = editingAnnotation, ObjectIdentifier(editing.annotation) != ObjectIdentifier(annotation) {
            editingAnnotation = nil
        }
        selectedAnnotation = SelectedAnnotationContext(
            annotation: annotation,
            page: page,
            kind: kind,
            color: AnnotationColor.match(annotation.color, in: AppSettings.shared.annotationPalette)
        )
        (pdfView as? InteractivePDFView)?.setSelectedAnnotation(annotation, on: page)
    }

    public func clearSelectedAnnotation() {
        if selectedAnnotation != nil { selectedAnnotation = nil }
        (pdfView as? InteractivePDFView)?.setSelectedAnnotation(nil, on: nil)
    }

    public func openAnnotationNoteEditor(_ annotation: PDFAnnotation, on page: PDFPage, anchorPoint: CGPoint) {
        guard let kind = AnnotationKind.from(annotation: annotation) else { return }
        selectAnnotation(annotation, on: page)
        editingAnnotation = ExistingAnnotationContext(
            annotation: annotation,
            page: page,
            kind: kind,
            color: AnnotationColor.match(annotation.color, in: AppSettings.shared.annotationPalette),
            anchorPoint: anchorPoint,
            openNoteEditor: true
        )
    }

    public func toggleContinuousMarkup(_ kind: AnnotationKind) {
        guard kind.isTextMarkup else { return }
        if continuousMarkupKind == kind {
            continuousMarkupKind = nil
        } else {
            isAreaSelectionMode = false
            continuousMarkupKind = kind
            activeMarkupKind = kind
            dismissAnnotationPopovers()
        }
    }

    public func toggleAreaSelectionMode() {
        isAreaSelectionMode.toggle()
        if isAreaSelectionMode {
            continuousMarkupKind = nil
            dismissAnnotationPopovers()
        }
    }

    public func copySelectionPopoverText() {
        guard let text = selectionPopover?.selection.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        pdfView?.clearSelection()
        dismissAnnotationPopovers()
        showToast(AppSettings.shared.t("已复制选中文字", "Copied selected text"))
    }

    public func copyAnnotationText(_ annotation: PDFAnnotation, on page: PDFPage) {
        let s = AppSettings.shared
        let quoted = AnnotationEngine.extractQuotedText(for: annotation, on: page)
        let note = (annotation.contents ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let payload = !quoted.isEmpty ? quoted : note
        guard !payload.isEmpty else {
            showToast(s.t("该标注没有可复制的文字", "No text to copy in this annotation"))
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(payload, forType: .string)
        showToast(s.t("已复制标注文字", "Copied annotation text"))
    }

    public func refreshAnnotationsIndex() {
        annotations = document.map { AnnotationEngine.extractAnnotations(from: $0, palette: AppSettings.shared.annotationPalette) } ?? []
        (pdfView as? InteractivePDFView)?.invalidateNoteBadgeCache()
    }

    public var filteredAnnotations: [AnnotationItem] {
        guard let filter = annotationColorFilter else { return annotations }
        return annotations.filter { $0.color.matchesVisually(filter) }
    }

    public func applyTextAnnotation(kind: AnnotationKind, color: AnnotationColor, openNoteEditorAfter: Bool = false) {
        guard let ctx = selectionPopover else { return }
        applyTextAnnotation(selection: ctx.selection, kind: kind, color: color, anchorPoint: ctx.anchorPoint, openNoteEditorAfter: openNoteEditorAfter)
    }

    public func applyTextAnnotation(
        selection: PDFSelection,
        kind: AnnotationKind,
        color: AnnotationColor,
        anchorPoint: CGPoint = .zero,
        openNoteEditorAfter: Bool = false
    ) {
        let s = AppSettings.shared
        let mutations = AnnotationEngine.createOrMergeTextMarkup(
            from: selection, kind: kind, color: color, highlightOpacity: s.highlightOpacity
        )
        guard let first = mutations.first, let firstAdded = first.added.first else {
            dismissAnnotationPopovers()
            return
        }
        let hadMerge = mutations.contains { !$0.removed.isEmpty }
        pushUndo(.annotationMutation(mutations))
        pdfView?.clearSelection()
        activeMarkupKind = kind
        s.defaultAnnotationColor = color

        if openNoteEditorAfter {
            selectionPopover = nil
            selectAnnotation(firstAdded, on: first.page)
            editingAnnotation = ExistingAnnotationContext(
                annotation: firstAdded, page: first.page, kind: kind, color: color, anchorPoint: anchorPoint, openNoteEditor: true
            )
            finalizeAnnotationMutation(toastZh: nil, toastEn: nil, clearSelection: false)
        } else {
            finalizeAnnotationMutation(
                toastZh: hadMerge ? "已融合\(kind.label(english: false))" : "已添加\(kind.label(english: false))",
                toastEn: hadMerge ? "\(kind.label(english: true)) merged" : "\(kind.label(english: true)) added",
                clearSelection: true
            )
        }
    }

    public func addRectangleAnnotation(page: PDFPage, rect: CGRect, anchorPoint: CGPoint) {
        let s = AppSettings.shared
        let mutation = AnnotationEngine.createOrMergeRectangle(
            on: page, rect: rect, color: s.defaultAnnotationColor, highlightOpacity: s.highlightOpacity
        )
        pushUndo(.annotationMutation([mutation]))
        if let added = mutation.added.first { selectAnnotation(added, on: page) }
        let merged = !mutation.removed.isEmpty
        finalizeAnnotationMutation(
            toastZh: merged ? "已融合区域框选" : "已添加区域框选",
            toastEn: merged ? "Area box merged" : "Area box added",
            clearSelection: false
        )
    }

    public func resizeTextAnnotation(_ annotation: PDFAnnotation, on page: PDFPage, to selection: PDFSelection) {
        let s = AppSettings.shared
        guard let mutation = AnnotationEngine.resizeTextMarkup(
            annotation, on: page, newSelection: selection, highlightOpacity: s.highlightOpacity, palette: s.annotationPalette
        ), let added = mutation.added.first else { return }
        pushUndo(.annotationMutation([mutation]))
        pdfView?.clearSelection()
        selectAnnotation(added, on: page)
        finalizeAnnotationMutation(toastZh: nil, toastEn: nil, clearSelection: false)
    }

    public func resizeRectangleAnnotation(_ annotation: PDFAnnotation, on page: PDFPage, to newBounds: CGRect) {
        let s = AppSettings.shared
        guard let mutation = AnnotationEngine.resizeRectangle(
            annotation, on: page, newBounds: newBounds, highlightOpacity: s.highlightOpacity, palette: s.annotationPalette
        ), let added = mutation.added.first else { return }
        pushUndo(.annotationMutation([mutation]))
        selectAnnotation(added, on: page)
        finalizeAnnotationMutation(toastZh: nil, toastEn: nil, clearSelection: false)
    }

    public func updateAnnotationColor(_ annotation: PDFAnnotation, on page: PDFPage, to newColor: AnnotationColor) {
        guard let kind = AnnotationKind.from(annotation: annotation) else { return }
        mutateExistingAnnotation(annotation, on: page, nextKind: kind, nextColor: newColor, nextContents: annotation.contents,
                                 updateDefaultColor: true, toastZh: nil, toastEn: nil)
    }

    public func updateAnnotationKind(_ annotation: PDFAnnotation, on page: PDFPage, to newKind: AnnotationKind) {
        guard let currentKind = AnnotationKind.from(annotation: annotation),
              currentKind.isTextMarkup, newKind.isTextMarkup, currentKind != newKind else { return }
        let color = AnnotationColor.match(annotation.color, in: AppSettings.shared.annotationPalette)
        mutateExistingAnnotation(annotation, on: page, nextKind: newKind, nextColor: color, nextContents: annotation.contents,
                                 updateDefaultColor: false, toastZh: nil, toastEn: nil)
    }

    public func updateEditingAnnotationColor(_ newColor: AnnotationColor) {
        guard let ctx = editingAnnotation else { return }
        updateAnnotationColor(ctx.annotation, on: ctx.page, to: newColor)
    }

    public func updateEditingAnnotationKind(_ newKind: AnnotationKind) {
        guard let ctx = editingAnnotation else { return }
        updateAnnotationKind(ctx.annotation, on: ctx.page, to: newKind)
    }

    public func updateEditingAnnotationNote(_ text: String) {
        guard let ctx = editingAnnotation else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        mutateExistingAnnotation(ctx.annotation, on: ctx.page, nextKind: ctx.kind, nextColor: ctx.color,
                                 nextContents: trimmed.isEmpty ? nil : trimmed, updateDefaultColor: false,
                                 toastZh: "笔记已保存", toastEn: "Note saved")
    }

    private func mutateExistingAnnotation(
        _ annotation: PDFAnnotation,
        on page: PDFPage,
        nextKind: AnnotationKind,
        nextColor: AnnotationColor,
        nextContents: String?,
        updateDefaultColor: Bool,
        toastZh: String?,
        toastEn: String?
    ) {
        let s = AppSettings.shared
        pushUndo(.modifiedAnnotation(
            annotation: annotation,
            oldColor: annotation.color,
            oldInterior: annotation.interiorColor,
            oldType: annotation.type,
            oldContents: annotation.contents
        ))
        AnnotationEngine.applyStyle(to: annotation, kind: nextKind, color: nextColor, highlightOpacity: s.highlightOpacity)
        annotation.contents = nextContents
        if let sel = selectedAnnotation, ObjectIdentifier(sel.annotation) == ObjectIdentifier(annotation) {
            selectedAnnotation = SelectedAnnotationContext(annotation: annotation, page: page, kind: nextKind, color: nextColor)
        }
        if let edit = editingAnnotation, ObjectIdentifier(edit.annotation) == ObjectIdentifier(annotation) {
            editingAnnotation = ExistingAnnotationContext(
                annotation: annotation, page: page, kind: nextKind, color: nextColor,
                anchorPoint: edit.anchorPoint, openNoteEditor: edit.openNoteEditor
            )
        }
        if updateDefaultColor { s.defaultAnnotationColor = nextColor }
        finalizeAnnotationMutation(toastZh: toastZh, toastEn: toastEn, clearSelection: false)
    }

    public func deleteSelectedAnnotation() {
        guard let ctx = selectedAnnotation else { return }
        deleteAnnotation(ctx.annotation, on: ctx.page)
    }

    public func deleteEditingAnnotation() {
        guard let ctx = editingAnnotation else { return }
        deleteAnnotation(ctx.annotation, on: ctx.page)
        dismissAnnotationPopovers()
    }

    public func deleteAnnotation(_ annotation: PDFAnnotation, on page: PDFPage) {
        page.removeAnnotation(annotation)
        pushUndo(.annotationMutation([PageAnnotationMutation(page: page, removed: [annotation], added: [])]))
        if let sel = selectedAnnotation, ObjectIdentifier(sel.annotation) == ObjectIdentifier(annotation) {
            clearSelectedAnnotation()
        }
        if let edit = editingAnnotation, ObjectIdentifier(edit.annotation) == ObjectIdentifier(annotation) {
            editingAnnotation = nil
        }
        finalizeAnnotationMutation(toastZh: "已删除标注", toastEn: "Annotation deleted", clearSelection: false)
    }

    /// Unified epilogue for every annotation mutation (single source of truth for repaint, index, save & toast).
    private func finalizeAnnotationMutation(toastZh: String?, toastEn: String?, clearSelection: Bool) {
        if clearSelection {
            dismissAnnotationPopovers()
            clearSelectedAnnotation()
        }
        pdfView?.needsDisplay = true
        pdfView?.documentView?.needsDisplay = true
        pdfView?.documentView?.subviews.forEach { $0.needsDisplay = true }
        (pdfView as? InteractivePDFView)?.updateSelectionBoxLayer()
        refreshAnnotationsIndex()
        let saved = persistMutationAndCheck()
        if let zh = toastZh, let en = toastEn, saved || !AppSettings.shared.autoSaveAnnotations {
            showToast(AppSettings.shared.t(zh, en))
        }
    }

    // MARK: - Persistence & Markdown Export

    @discardableResult
    private func persistMutationAndCheck() -> Bool {
        hasUnsavedAnnotations = true
        return AppSettings.shared.autoSaveAnnotations ? saveAnnotationsToPDF(silent: true) : false
    }

    @discardableResult
    public func saveAnnotationsToPDF(silent: Bool = false) -> Bool {
        guard let doc = document, let url = fileURL else { return false }
        let s = AppSettings.shared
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
            try pdfData.write(to: url, options: .atomic)
            let newSig = PDFFileWatcher.readSignature(for: url)
            lastKnownDiskSignature = newSig
            watcher?.endSelfWrite(writtenSignature: newSig)
            hasUnsavedAnnotations = false
            if let canonical = canonicalFilePath {
                SharedDocumentSync.shared.broadcastDocumentSaved(
                    canonicalPath: canonical, pdfData: pdfData, signature: newSig, from: windowID
                )
            }
            if !silent { showToast(s.t("标注已保存", "Annotations saved")) }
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
        guard !items.isEmpty else { showToast(s.t("暂无可导出的标注", "No annotations to export")); return }
        let title = fileURL?.deletingPathExtension().lastPathComponent ?? "Vellum"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(AnnotationEngine.exportMarkdown(title: title, items: items, english: s.isEnglish), forType: .string)
        showToast(s.t("已复制 \(items.count) 条标注摘录", "Copied \(items.count) annotations as Markdown"))
    }

    public func exportAnnotationsToMarkdownFile() {
        let s = AppSettings.shared
        let items = filteredAnnotations
        guard !items.isEmpty else { showToast(s.t("暂无可导出的标注", "No annotations to export")); return }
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

    // MARK: - Contact Sheet & Page Selection

    public func setPageThumbnailsVisible(_ visible: Bool) {
        guard document != nil, visible != showPageThumbnails else { return }
        dismissAnnotationPopovers()
        isAreaSelectionMode = false
        continuousMarkupKind = nil
        showPageThumbnails = visible
        if visible {
            if selectedPageIndices.isEmpty && pageCount > 0 {
                let cur = max(0, min(pageCount - 1, currentPageIndex))
                selectedPageIndices = [cur]
                lastSelectedPageIndex = cur
            }
        } else {
            selectedPageIndices = []
            lastSelectedPageIndex = nil
        }
    }

    public func togglePageThumbnails() { setPageThumbnailsVisible(!showPageThumbnails) }

    public func selectThumbnail(index: Int, commandPressed: Bool, shiftPressed: Bool) {
        guard index >= 0 && index < pageCount else { return }
        if shiftPressed, let anchor = lastSelectedPageIndex {
            let range = min(anchor, index)...max(anchor, index)
            if commandPressed { selectedPageIndices.formUnion(range) } else { selectedPageIndices = Set(range) }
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

    private func effectivePageTargets(explicit: [Int]? = nil) -> [Int] {
        guard let doc = document, doc.pageCount > 0 else { return [] }
        if let explicit { return PageOrderMath.validSorted(explicit, count: doc.pageCount) }
        if (showPageThumbnails && !selectedPageIndices.isEmpty) || selectedPageIndices.count > 1 {
            return PageOrderMath.validSorted(Array(selectedPageIndices), count: doc.pageCount)
        }
        return [max(0, min(doc.pageCount - 1, currentPageIndex))]
    }

    private func insertionSlot(explicitIndex: Int?, docCount: Int) -> Int {
        if let explicitIndex { return max(0, min(docCount, explicitIndex)) }
        if let last = effectivePageTargets().last { return min(docCount, last + 1) }
        return docCount
    }

    private func pushPageUndoSnapshot() {
        guard let data = document?.dataRepresentation() else { return }
        let map = Dictionary(uniqueKeysWithValues: bookmarks.map { ($0.id, $0.pageIndex) })
        pushUndo(.documentSnapshot(data, bookmarkIndexMap: map))
    }

    // MARK: - Bookmarks

    public var bookmarks: [StoredBookmark] {
        guard let url = fileURL, let document else { return [] }
        return BookmarkStore.shared.bookmarks(for: url).filter { $0.pageIndex < document.pageCount }
    }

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
            .compactMap { b in b.pageIndex < doc.pageCount ? doc.page(at: b.pageIndex).map { (b.id, $0) } : nil })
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
            let page: PDFPage?
            if let indexMapBeforeEdit {
                page = doc.page(at: indexMapBeforeEdit[bookmark.id] ?? bookmark.pageIndex)
            } else if let tracked = pages[bookmark.id], doc.index(for: tracked) != NSNotFound {
                page = tracked
            } else if pages[bookmark.id] != nil {
                page = nil
            } else {
                page = doc.page(at: bookmark.pageIndex)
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

    // MARK: - Page Structure Mutations

    private func finishPageMutation(newSelection: Set<Int>, toastZh: String, toastEn: String) {
        guard let doc = document else { return }
        reconcileBookmarks()
        pageCount = doc.pageCount
        currentPageIndex = max(0, min(doc.pageCount - 1, currentPageIndex))
        let keepSidebarSelection = selectedPageIndices.count > 1
        selectedPageIndices = (showPageThumbnails || keepSidebarSelection)
            ? newSelection.filter { $0 >= 0 && $0 < doc.pageCount } : []
        lastSelectedPageIndex = selectedPageIndices.sorted().last
        outlineNodes = OutlineNode.buildTree(from: doc.outlineRoot)
        refreshAnnotationsIndex()
        pageMutationToken += 1
        reloadTriggerCount += 1
        pdfView?.layoutDocumentView()
        pdfView?.needsDisplay = true
        if showSearchBar && !searchQuery.isEmpty {
            performSearch(searchQuery, moveToFirstHit: false)
        } else {
            searchHits = []
            pdfView?.highlightedSelections = nil
        }
        if persistMutationAndCheck() || !AppSettings.shared.autoSaveAnnotations {
            showToast(AppSettings.shared.t(toastZh, toastEn))
        }
    }

    public func insertBlankPage(at explicitIndex: Int? = nil) {
        guard let doc = document else { return }
        let idx = insertionSlot(explicitIndex: explicitIndex, docCount: doc.pageCount)
        let ref = doc.page(at: max(0, min(doc.pageCount - 1, idx - 1))) ?? doc.page(at: 0)
        guard let blank = PDFPageOperations.makeBlankPage(matching: ref) else { return }
        pushPageUndoSnapshot()
        doc.insert(blank, at: idx)
        finishPageMutation(newSelection: [idx], toastZh: "已在第 \(idx + 1) 页插入空白页", toastEn: "Inserted blank page at page \(idx + 1)")
    }

    public func appendPDFFiles(_ urls: [URL], at explicitIndex: Int? = nil) {
        guard let doc = document else { return }
        var incoming: [PDFPage] = []
        for url in urls where url.pathExtension.lowercased() == "pdf" {
            guard let ext = PDFDocument(url: url), ext.pageCount > 0 else { continue }
            for i in 0..<ext.pageCount { if let p = ext.page(at: i)?.copy() as? PDFPage { incoming.append(p) } }
        }
        guard !incoming.isEmpty else { return }
        let idx = insertionSlot(explicitIndex: explicitIndex, docCount: doc.pageCount)
        pushPageUndoSnapshot()
        for (offset, page) in incoming.enumerated() { doc.insert(page, at: idx + offset) }
        finishPageMutation(newSelection: Set(idx..<(idx + incoming.count)),
                           toastZh: "已插入 \(incoming.count) 页文档", toastEn: "Inserted \(incoming.count) page(s)")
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
        pushPageUndoSnapshot()
        for idx in targets { doc.page(at: idx)?.rotation = ((doc.page(at: idx)?.rotation ?? 0) + deltaDegrees + 360) % 360 }
        finishPageMutation(newSelection: Set(targets), toastZh: "已旋转 \(targets.count) 页", toastEn: "Rotated \(targets.count) page(s)")
    }

    public func copySelectedPages(explicitIndices: [Int]? = nil) {
        guard let doc = document else { return }
        let pages = effectivePageTargets(explicit: explicitIndices).compactMap { doc.page(at: $0) }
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
        let idx = insertionSlot(explicitIndex: explicitIndex, docCount: doc.pageCount)
        pushPageUndoSnapshot()
        for (offset, page) in pages.enumerated() { doc.insert(page, at: idx + offset) }
        finishPageMutation(newSelection: Set(idx..<(idx + pages.count)),
                           toastZh: "已粘贴 \(pages.count) 页", toastEn: "Pasted \(pages.count) page(s)")
    }

    public func extractSelectedPages(explicitIndices: [Int]? = nil) {
        guard let doc = document else { return }
        let targets = effectivePageTargets(explicit: explicitIndices)
        guard !targets.isEmpty, let extracted = PDFPageOperations.extractDocument(from: doc, indices: targets) else { return }
        let s = AppSettings.shared
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(fileURL?.deletingPathExtension().lastPathComponent ?? "Vellum")-extracted.pdf"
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
        if targets.count >= doc.pageCount {
            showToast(AppSettings.shared.t("至少需要保留 1 页，无法删除全部页面", "Cannot delete all pages — at least 1 page must remain"), isError: true)
            return
        }
        pushPageUndoSnapshot()
        for idx in targets.reversed() { doc.removePage(at: idx) }
        let nextSel = max(0, min(doc.pageCount - 1, targets.first ?? 0))
        finishPageMutation(newSelection: [nextSel], toastZh: "已删除 \(targets.count) 页", toastEn: "Deleted \(targets.count) page(s)")
    }

    @discardableResult
    public func movePages(draggedSourceIndex: Int, to destinationSlot: Int) -> Bool {
        guard let doc = document, draggedSourceIndex >= 0, draggedSourceIndex < doc.pageCount else { return false }
        let moving = (selectedPageIndices.contains(draggedSourceIndex) && (showPageThumbnails || selectedPageIndices.count > 1))
            ? PageOrderMath.validSorted(Array(selectedPageIndices), count: doc.pageCount) : [draggedSourceIndex]
        return movePages(indices: moving, to: destinationSlot)
    }

    @discardableResult
    public func movePages(indices: [Int], to destinationSlot: Int) -> Bool {
        guard let doc = document else { return false }
        let valid = PageOrderMath.validSorted(indices, count: doc.pageCount)
        guard !valid.isEmpty, PageOrderMath.moveChangesOrder(pageCount: doc.pageCount, selectedIndices: valid, to: destinationSlot) else {
            return false
        }
        pushPageUndoSnapshot()
        let landed = PDFPageOperations.reorderPages(in: doc, selectedIndices: valid, to: destinationSlot)
        finishPageMutation(newSelection: Set(landed), toastZh: "已调整 \(valid.count) 页顺序", toastEn: "Reordered \(valid.count) page(s)")
        return true
    }

    // MARK: - Search

    public func toggleSearchExactMatch() {
        searchExactMatch.toggle()
        if !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { performSearch(searchQuery) }
    }

    public func performSearch(_ query: String, moveToFirstHit: Bool = true) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        lastSearchedQuery = trimmed
        lastSearchedExactMatch = searchExactMatch
        guard !trimmed.isEmpty, let doc = document else {
            searchHits = []; activeSearchIndex = 0; hasSearchedCurrentQuery = false; pdfView?.highlightedSelections = nil
            return
        }
        hasSearchedCurrentQuery = true
        var selections = doc.findString(trimmed, withOptions: searchExactMatch ? [] : [.caseInsensitive])
        if searchExactMatch { selections = selections.filter { ExactSearchMatcher.selectionMatchesExact($0, query: trimmed) } }
        let hits: [SearchHit] = selections.prefix(250).compactMap { sel in
            guard let page = sel.pages.first else { return nil }
            let idx = doc.index(for: page)
            let extended = (sel.copy() as? PDFSelection) ?? sel
            extended.extendForLineBoundaries()
            let snippet = (extended.string ?? sel.string ?? trimmed)
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4, execute: item)
    }
}
