import AppKit
import Combine
import Foundation
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import VellumCore

public enum WorkspacePane: Equatable {
    case left
    case right
}

/// Window-level coordinator owning:
/// - One primary reader and an optional comparison pane per tab
/// - Side-by-side Split View (same PDF or two different PDFs)
/// - Single source of truth for window-level `showSidebar`, `isPureFullScreen`, and `showFullScreenHoverBar`
/// - Pane changes forwarded to the window chrome and commands.
@MainActor
public final class WorkspaceController: ObservableObject {
    private static var nextMountOrder: Int = 0
    let tabID = UUID()
    /// Stable monotonic mount order so reordering tabs never churns the window ZStack hierarchy.
    let mountOrder: Int
    @Published public private(set) var primaryState = ReaderState()
    @Published public private(set) var splitState: ReaderState? {
        didSet { observeSplitState() }
    }
    @Published public var activePane: WorkspacePane = .left

    // Reader chrome is stored with the tab so switching restores its view.
    @Published public var showSidebar: Bool = true
    @Published var sidebarWidth = ReaderSidebarMetrics.minimumWidth
    @Published public var isPureFullScreen: Bool = false
    @Published public var showFullScreenHoverBar: Bool = false
    @Published public var isTopChromeHidden: Bool = false

    // Researcher workspace features (#3/#4 Split Visual Diff, #9 Preflight, #10 Command Palette)
    @Published public var isVisualDiffEnabled: Bool = false
    @Published public var visualDiffOverlayImage: NSImage? = nil
    @Published public var visualDiffChangedPercent: Double = 0.0
    @Published public var isLeftPaneLocked: Bool = false
    @Published public var showPreflightSheet: Bool = false
    @Published public var showCommandPalette: Bool = false

    private final class CachedVisualDiff: NSObject {
        let image: NSImage?
        let changedPercent: Double
        init(image: NSImage?, changedPercent: Double) {
            self.image = image
            self.changedPercent = changedPercent
        }
    }

    private final class UncheckedDiffInputs: @unchecked Sendable {
        let leftDoc: PDFDocument
        let rightDoc: PDFDocument
        let leftIdx: Int
        let rightIdx: Int
        init(leftDoc: PDFDocument, rightDoc: PDFDocument, leftIdx: Int, rightIdx: Int) {
            self.leftDoc = leftDoc
            self.rightDoc = rightDoc
            self.leftIdx = leftIdx
            self.rightIdx = rightIdx
        }
    }

    private var sidebarBeforePureFullScreen: Bool = true
    private var sidebarBeforeContactSheet: Bool = true
    private var primaryObserver: AnyCancellable?
    private var splitObserver: AnyCancellable?
    private var diffPageSyncObserver: AnyCancellable?
    private var diffDebounceWorkItem: DispatchWorkItem?
    private var diffGeneration: Int = 0
    private let diffCache: NSCache<NSString, CachedVisualDiff> = {
        let c = NSCache<NSString, CachedVisualDiff>()
        c.countLimit = 24
        return c
    }()
    private var isSyncingLinkedPage: Bool = false

    public init(primaryState: ReaderState = ReaderState()) {
        Self.nextMountOrder += 1
        self.mountOrder = Self.nextMountOrder
        self.primaryState = primaryState
        observePrimaryState()
    }

    public var focusedState: ReaderState {
        if activePane == .right, let splitState {
            return splitState
        }
        return primaryState
    }

    public var isSplitViewActive: Bool {
        splitState != nil
    }

    var hasDistinctComparison: Bool {
        guard let left = primaryState.canonicalFilePath,
              let right = splitState?.canonicalFilePath else { return false }
        return left != right
    }

    var windowTitle: String { tabTitle(for: .left) }

    func tabTitle(for pane: WorkspacePane) -> String {
        let state = pane == .right ? splitState ?? primaryState : primaryState
        let title = state.fileURL?.lastPathComponent ?? "Vellum"
        return state.hasUnsavedAnnotations ? "\(title) •" : title
    }

    private func observePrimaryState() {
        primaryObserver = primaryState.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    private func observeSplitState() {
        splitObserver = splitState?.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    // MARK: - Window-Level Sidebar, Contact Sheet & Pure Full Screen

    public func setTopChromeHidden(_ hidden: Bool) {
        let canHide = !isPureFullScreen
            && focusedState.document != nil
            && !anyPaneInContactSheet
            && !focusedState.showSearchBar
            && WindowRouter.shared.draggingTabID == nil
        let target = hidden && canHide
        guard isTopChromeHidden != target else { return }
        isTopChromeHidden = target
    }

    public func setSidebarMode(visible: Bool, tab: SidebarTab? = nil) {
        isTopChromeHidden = false
        if focusedState.showPageThumbnails {
            focusedState.setPageThumbnailsVisible(false)
        }
        if let tab {
            focusedState.sidebarTab = tab
        }
        showSidebar = visible
    }

    private var anyPaneInContactSheet: Bool {
        primaryState.showPageThumbnails || (splitState?.showPageThumbnails ?? false)
    }

    public func setContactSheetVisible(_ visible: Bool, for target: ReaderState? = nil) {
        let pane = target ?? focusedState
        guard pane.document != nil else { return }
        if visible {
            isTopChromeHidden = false
            if !pane.showPageThumbnails {
                // Keep SidebarView mounted in place so opening Contact Sheet never resizes PDFView mid-animation!
                pane.setPageThumbnailsVisible(true)
            }
        } else {
            if pane.showPageThumbnails {
                pane.setPageThumbnailsVisible(false)
            }
        }
    }

    public func toggleContactSheet(for target: ReaderState? = nil) {
        let pane = target ?? focusedState
        setContactSheetVisible(!pane.showPageThumbnails, for: pane)
    }

    public func togglePureFullScreen() {
        isTopChromeHidden = false
        if !isPureFullScreen {
            sidebarBeforePureFullScreen = anyPaneInContactSheet ? sidebarBeforeContactSheet : showSidebar
            showSidebar = false
            focusedState.dismissAnnotationPopovers()
            isPureFullScreen = true
            showFullScreenHoverBar = false
        } else {
            isPureFullScreen = false
            showFullScreenHoverBar = false
            if anyPaneInContactSheet {
                sidebarBeforeContactSheet = sidebarBeforePureFullScreen
            } else {
                showSidebar = sidebarBeforePureFullScreen
            }
        }
    }

    public func syncExitedFullScreenFromSystem() {
        guard isPureFullScreen else { return }
        isPureFullScreen = false
        showFullScreenHoverBar = false
        if anyPaneInContactSheet {
            sidebarBeforeContactSheet = sidebarBeforePureFullScreen
        } else {
            showSidebar = sidebarBeforePureFullScreen
        }
    }

    func preserveViewports() {
        for state in [primaryState, splitState].compactMap({ $0 }) {
            if let snapshot = state.captureViewportSnapshot() {
                state.pendingRestorePosition = snapshot
                state.saveCurrentPosition(immediate: true)
            }
            if state.showSearchBar, !state.searchQuery.isEmpty {
                state.pendingSearchAfterDocumentAttach = state.searchQuery
            }
        }
    }

    func confirmClose() -> Bool {
        primaryState.confirmDiscardOrSaveIfDirty(clearDirtyOnDiscard: false)
            && (splitState?.confirmDiscardOrSaveIfDirty(clearDirtyOnDiscard: false) ?? true)
    }

    // MARK: - Split View

    public func toggleSplitView() {
        if splitState != nil {
            closeSplitView()
        } else {
            compareSamePDF()
        }
    }

    func compareSamePDF() {
        guard let url = primaryState.fileURL else { return }
        if let right = splitState, right.canonicalFilePath == primaryState.canonicalFilePath {
            activePane = .right
        } else {
            openURLInSplitPane(url)
        }
    }

    public func openURLInSplitPane(_ url: URL) {
        if let right = splitState {
            right.openFile(url)
        } else {
            let right = ReaderState(initialURL: url)
            guard right.hasLoadedContent else {
                right.cleanup()
                return
            }
            splitState = right
        }
        activePane = .right
        if isVisualDiffEnabled {
            refreshVisualDiff()
        }
    }

    public func closeSplitView() {
        guard let right = splitState else { return }
        guard right.confirmDiscardOrSaveIfDirty() else { return }
        isVisualDiffEnabled = false
        diffDebounceWorkItem?.cancel()
        diffDebounceWorkItem = nil
        diffGeneration &+= 1
        diffCache.removeAllObjects()
        visualDiffOverlayImage = nil
        visualDiffChangedPercent = 0
        diffPageSyncObserver = nil
        isLeftPaneLocked = false
        right.cleanup()
        splitState = nil
        activePane = .left
    }

    // MARK: - #4 Split Visual Diff & Linked Page Sync

    public func toggleVisualDiff() {
        if !isSplitViewActive {
            compareSamePDF()
        }
        guard splitState != nil else { return }
        isVisualDiffEnabled.toggle()
        if isVisualDiffEnabled {
            bindLinkedDiffSync()
            refreshVisualDiff()
        } else {
            diffDebounceWorkItem?.cancel()
            diffDebounceWorkItem = nil
            diffGeneration &+= 1
            diffPageSyncObserver = nil
            visualDiffOverlayImage = nil
            visualDiffChangedPercent = 0
        }
    }

    private func bindLinkedDiffSync() {
        diffPageSyncObserver = primaryState.$currentPageIndex
            .removeDuplicates()
            .sink { [weak self] newPage in
                guard let self, self.isVisualDiffEnabled, !self.isSyncingLinkedPage, !self.isLeftPaneLocked else { return }
                if let right = self.splitState, right.document != nil {
                    self.isSyncingLinkedPage = true
                    let clamped = max(0, min(max(0, right.pageCount - 1), newPage))
                    if right.currentPageIndex != clamped {
                        right.jumpToPage(clamped + 1)
                    }
                    self.isSyncingLinkedPage = false
                }
                self.scheduleDebouncedVisualDiff()
            }
    }

    private func scheduleDebouncedVisualDiff() {
        diffDebounceWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.refreshVisualDiff()
        }
        diffDebounceWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(60), execute: work)
    }

    public func refreshVisualDiff() {
        diffGeneration &+= 1
        let token = diffGeneration
        guard isVisualDiffEnabled,
              let leftDoc = primaryState.document,
              let rightDoc = splitState?.document else {
            visualDiffOverlayImage = nil
            visualDiffChangedPercent = 0
            return
        }
        let leftIdx = max(0, min(leftDoc.pageCount - 1, primaryState.currentPageIndex))
        let rightIdx = max(0, min(rightDoc.pageCount - 1, splitState?.currentPageIndex ?? leftIdx))
        let cacheKeyString = "\(ObjectIdentifier(leftDoc))|\(leftIdx)|\(ObjectIdentifier(rightDoc))|\(rightIdx)"
        if let cached = diffCache.object(forKey: cacheKeyString as NSString) {
            visualDiffOverlayImage = cached.image
            visualDiffChangedPercent = cached.changedPercent
            return
        }

        let inputs = UncheckedDiffInputs(leftDoc: leftDoc, rightDoc: rightDoc, leftIdx: leftIdx, rightIdx: rightIdx)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let leftPage = inputs.leftDoc.page(at: inputs.leftIdx),
                  let rightPage = inputs.rightDoc.page(at: inputs.rightIdx) else {
                return
            }
            let result = VisualDiffEngine.computePageDiff(leftPage: leftPage, rightPage: rightPage, maxDimension: 640)
            let percent = result.changedRatio * 100.0
            let cgImage = result.diffImage
            let w = result.width
            let h = result.height
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isVisualDiffEnabled, self.diffGeneration == token else { return }
                let nsImg = cgImage.map { NSImage(cgImage: $0, size: NSSize(width: w, height: h)) }
                self.diffCache.setObject(CachedVisualDiff(image: nsImg, changedPercent: percent), forKey: cacheKeyString as NSString)
                self.visualDiffOverlayImage = nsImg
                self.visualDiffChangedPercent = percent
            }
        }
    }

    /// Closes one side of a Split View (same PDF or two PDFs) and keeps the other.
    func closePane(_ pane: WorkspacePane) {
        guard splitState != nil else { return }
        if pane == .right {
            closeSplitView()
        } else if primaryState.confirmDiscardOrSaveIfDirty() {
            swapSplitPanes()
            splitState?.cleanup()
            splitState = nil
            activePane = .left
        }
    }

    public func swapSplitPanes() {
        guard let right = splitState else { return }
        let left = primaryState
        // Preserve both panes' viewports across the swap and keep focus on the same PDF.
        if let leftSnap = left.captureViewportSnapshot() { left.pendingRestorePosition = leftSnap }
        if let rightSnap = right.captureViewportSnapshot() { right.pendingRestorePosition = rightSnap }
        primaryState = right
        observePrimaryState()
        splitState = left
        activePane = (activePane == .left) ? .right : .left
    }

    /// Merges another open tab's live `ReaderState` directly into Split View without reloading the PDF,
    /// preserving annotations, undo stack, bookmarks, and exact viewport position.
    func mergeSplitPane(with otherState: ReaderState, placingOtherOn side: WorkspacePane) {
        guard splitState == nil else { return }
        if let mySnap = primaryState.captureViewportSnapshot() {
            primaryState.pendingRestorePosition = mySnap
        }
        if let otherSnap = otherState.captureViewportSnapshot() {
            otherState.pendingRestorePosition = otherSnap
        }
        if side == .right {
            splitState = otherState
            activePane = .right
        } else {
            let existingPrimary = primaryState
            primaryState = otherState
            observePrimaryState()
            splitState = existingPrimary
            activePane = .left
        }
        isTopChromeHidden = false
    }

    /// Detaches the right split pane's `ReaderState` without destroying it, so it can become its own tab.
    func detachSplitStatePreservingViewports() -> ReaderState? {
        guard let right = splitState else { return nil }
        if let leftSnap = primaryState.captureViewportSnapshot() {
            primaryState.pendingRestorePosition = leftSnap
        }
        if let rightSnap = right.captureViewportSnapshot() {
            right.pendingRestorePosition = rightSnap
        }
        splitState = nil
        activePane = .left
        return right
    }

    public func showFileInFinder(_ url: URL?) {
        guard let url else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    public func promptOpenFileInSplitView() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = VellumSupportedContentTypes.all
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        let didChoose: (NSApplication.ModalResponse) -> Void = { [weak self, weak panel] response in
            guard response == .OK, let url = panel?.url else { return }
            self?.openURLInSplitPane(url)
        }
        if let window = WindowRouter.shared.window(for: self) {
            guard window.attachedSheet == nil else { return }
            panel.beginSheetModal(for: window, completionHandler: didChoose)
        } else {
            panel.begin(completionHandler: didChoose)
        }
    }

    /// Save the focused pane last when both panes show the same PDF.
    public func saveAllPositionsImmediately() {
        switch activePane {
        case .left:
            splitState?.saveCurrentPosition(immediate: true)
            primaryState.saveCurrentPosition(immediate: true)
        case .right:
            primaryState.saveCurrentPosition(immediate: true)
            splitState?.saveCurrentPosition(immediate: true)
        }
    }

    public func cleanupAll() {
        switch activePane {
        case .left:
            splitState?.cleanup()
            primaryState.cleanup()
        case .right:
            primaryState.cleanup()
            splitState?.cleanup()
        }
    }
}
