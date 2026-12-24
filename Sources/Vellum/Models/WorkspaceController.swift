import AppKit
import Combine
import Foundation
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import VellumCore

public enum WorkspacePane: Equatable {
    case left, right
}

/// Window-level coordinator owning primary & optional comparison panes, Pure Full Screen chrome, and Split Visual Diff.
@MainActor
public final class WorkspaceController: ObservableObject {
    private static var nextMountOrder: Int = 0
    let tabID = UUID()
    let mountOrder: Int
    @Published public private(set) var primaryState = ReaderState()
    @Published public private(set) var splitState: ReaderState? {
        didSet { splitObserver = splitState?.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() } }
    }
    @Published public var activePane: WorkspacePane = .left

    @Published public var showSidebar: Bool = true
    @Published var sidebarWidth = ReaderSidebarMetrics.minimumWidth
    @Published public var isPureFullScreen: Bool = false
    @Published public var showFullScreenHoverBar: Bool = false
    @Published public var isTopChromeHidden: Bool = false

    @Published public var isVisualDiffEnabled: Bool = false
    @Published public var visualDiffOverlayImage: NSImage? = nil
    @Published public var visualDiffChangedPercent: Double = 0.0
    @Published public var isLeftPaneLocked: Bool = false
    @Published public var showPreflightSheet: Bool = false
    @Published public var showCompressionSheet: Bool = false
    @Published public var showCommandPalette: Bool = false

    private final class CachedVisualDiff: NSObject {
        let image: NSImage?
        let changedPercent: Double
        init(image: NSImage?, changedPercent: Double) { self.image = image; self.changedPercent = changedPercent }
    }

    private struct UncheckedDiffJob: @unchecked Sendable {
        let leftDoc: PDFDocument
        let rightDoc: PDFDocument
        let leftIdx: Int
        let rightIdx: Int
    }

    private var sidebarBeforePureFullScreen: Bool = true
    private var sidebarBeforeContactSheet: Bool = true
    private var primaryObserver: AnyCancellable?
    private var splitObserver: AnyCancellable?
    private var diffPageSyncObserver: AnyCancellable?
    private var diffDebounceWorkItem: DispatchWorkItem?
    private var diffGeneration: Int = 0
    private let diffCache: NSCache<NSString, CachedVisualDiff> = {
        let c = NSCache<NSString, CachedVisualDiff>(); c.countLimit = 24; return c
    }()
    private var isSyncingLinkedPage: Bool = false

    public init(primaryState: ReaderState = ReaderState()) {
        Self.nextMountOrder += 1
        self.mountOrder = Self.nextMountOrder
        self.primaryState = primaryState
        observePrimaryState()
    }

    public var focusedState: ReaderState { (activePane == .right ? splitState : nil) ?? primaryState }
    public var isSplitViewActive: Bool { splitState != nil }

    var hasDistinctComparison: Bool {
        guard let left = primaryState.canonicalFilePath, let right = splitState?.canonicalFilePath else { return false }
        return left != right
    }

    var canShowVisualDiff: Bool {
        hasDistinctComparison && primaryState.document != nil && splitState?.document != nil
    }

    var windowTitle: String { tabTitle(for: .left) }

    func tabTitle(for pane: WorkspacePane) -> String {
        let state = pane == .right ? (splitState ?? primaryState) : primaryState
        let title = state.fileURL?.lastPathComponent ?? "Vellum"
        return state.hasUnsavedAnnotations ? "\(title) •" : title
    }

    private func observePrimaryState() {
        primaryObserver = primaryState.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }

    private var anyPaneInContactSheet: Bool { primaryState.showPageThumbnails || (splitState?.showPageThumbnails ?? false) }

    private var panesBackgroundFirst: [ReaderState] {
        (activePane == .left ? [splitState, primaryState] : [primaryState, splitState]).compactMap { $0 }
    }

    private func snapshotPanes(_ states: [ReaderState?], persistToDisk: Bool = false) {
        for state in states.compactMap({ $0 }) {
            if let snapshot = state.captureViewportSnapshot() {
                state.pendingRestorePosition = snapshot
                if persistToDisk { state.saveCurrentPosition(immediate: true) }
            }
            if persistToDisk, state.showSearchBar, !state.searchQuery.isEmpty {
                state.pendingSearchAfterDocumentAttach = state.searchQuery
            }
        }
    }

    // MARK: - Window-Level Sidebar, Contact Sheet & Pure Full Screen

    public func setTopChromeHidden(_ hidden: Bool) {
        let canHide = !isPureFullScreen && focusedState.document != nil && !anyPaneInContactSheet
            && !focusedState.showSearchBar && WindowRouter.shared.draggingTabID == nil
        let target = hidden && canHide
        if isTopChromeHidden != target { isTopChromeHidden = target }
    }

    public func setSidebarMode(visible: Bool, tab: SidebarTab? = nil) {
        isTopChromeHidden = false
        if focusedState.showPageThumbnails { focusedState.setPageThumbnailsVisible(false) }
        if let tab { focusedState.sidebarTab = tab }
        showSidebar = visible
    }

    public func setContactSheetVisible(_ visible: Bool, for target: ReaderState? = nil) {
        let pane = target ?? focusedState
        guard pane.document != nil else { return }
        if visible { isTopChromeHidden = false }
        if pane.showPageThumbnails != visible { pane.setPageThumbnailsVisible(visible) }
    }

    public func toggleContactSheet(for target: ReaderState? = nil) {
        let pane = target ?? focusedState
        setContactSheetVisible(!pane.showPageThumbnails, for: pane)
    }

    private func restoreExitedFullScreenState() {
        isPureFullScreen = false
        showFullScreenHoverBar = false
        if anyPaneInContactSheet { sidebarBeforeContactSheet = sidebarBeforePureFullScreen }
        else { showSidebar = sidebarBeforePureFullScreen }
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
            restoreExitedFullScreenState()
        }
    }

    public func syncExitedFullScreenFromSystem() {
        if isPureFullScreen { restoreExitedFullScreenState() }
    }

    func preserveViewports() { snapshotPanes([primaryState, splitState], persistToDisk: true) }

    func confirmClose() -> Bool {
        primaryState.confirmDiscardOrSaveIfDirty(clearDirtyOnDiscard: false)
            && (splitState?.confirmDiscardOrSaveIfDirty(clearDirtyOnDiscard: false) ?? true)
    }

    // MARK: - Split View & Visual Diff

    private func resetVisualDiffState(clearCache: Bool) {
        isVisualDiffEnabled = false
        diffDebounceWorkItem?.cancel()
        diffDebounceWorkItem = nil
        diffGeneration &+= 1
        if clearCache { diffCache.removeAllObjects() }
        diffPageSyncObserver = nil
        visualDiffOverlayImage = nil
        visualDiffChangedPercent = 0
    }

    public func toggleSplitView() {
        if isSplitViewActive { WindowRouter.shared.exitSplitView(self) }
        else { openSamePDFSideBySide() }
    }

    func openSamePDFSideBySide() {
        guard !isSplitViewActive, primaryState.document != nil, let url = primaryState.fileURL,
              let right = prepareRightPane(for: url) else { return }
        let pageIndex = max(0, min(primaryState.currentPageIndex, right.pageCount - 1))
        snapshotPanes([primaryState])
        let viewport = primaryState.pendingRestorePosition
        let pageViewport = viewport.flatMap { $0.pageIndex == pageIndex ? $0 : nil }
        right.displayLayout = primaryState.displayLayout
        right.pendingRestorePosition = SavedPosition(
            pageIndex: pageIndex,
            pointX: pageViewport?.pointX ?? 0,
            pointY: pageViewport?.pointY ?? 99_999,
            scaleFactor: viewport?.scaleFactor ?? 1,
            autoScales: viewport?.autoScales ?? true,
            displayModeRaw: right.displayLayout.pdfDisplayMode.rawValue
        )
        right.currentPageIndex = pageIndex
        splitState = right
        activePane = .right
    }

    private func prepareRightPane(for url: URL) -> ReaderState? {
        let reader = ReaderState()
        reader.openFile(url, recordRecent: false)
        guard reader.hasLoadedContent, reader.assetLoadError == nil else {
            let message = reader.assetLoadError ?? AppSettings.shared.t("无法在右侧打开文件", "Unable to open file on the right")
            reader.cleanup()
            focusedState.showToast(message, isError: true)
            return nil
        }
        return reader
    }

    public func openURLInSplitPane(_ url: URL) {
        let previous = splitState
        if let previous, previous.assetLoadError == nil,
           previous.canonicalFilePath == url.standardizedFileURL.resolvingSymlinksInPath().path {
            activePane = .right
            return
        }
        guard let right = prepareRightPane(for: url) else { return }
        if let previous, !previous.confirmDiscardOrSaveIfDirty() {
            right.cleanup()
            return
        }
        if previous == nil { snapshotPanes([primaryState]) }
        previous?.cleanup()
        splitState = right
        activePane = .right
        if let openedURL = right.fileURL { NSDocumentController.shared.noteNewRecentDocumentURL(openedURL) }
        if isVisualDiffEnabled {
            if canShowVisualDiff {
                diffCache.removeAllObjects()
                refreshVisualDiff()
            } else {
                resetVisualDiffState(clearCache: true)
            }
        }
    }

    public func toggleVisualDiff() {
        guard canShowVisualDiff else { return }
        if !isVisualDiffEnabled {
            isVisualDiffEnabled = true
            bindLinkedDiffSync()
            refreshVisualDiff()
        } else {
            resetVisualDiffState(clearCache: false)
        }
    }

    private func bindLinkedDiffSync() {
        diffPageSyncObserver = primaryState.$currentPageIndex.removeDuplicates().dropFirst().sink { [weak self] newPage in
            guard let self, self.isVisualDiffEnabled, !self.isSyncingLinkedPage, !self.isLeftPaneLocked else { return }
            if let right = self.splitState, right.document != nil {
                self.isSyncingLinkedPage = true
                let clamped = max(0, min(max(0, right.pageCount - 1), newPage))
                if right.currentPageIndex != clamped { right.jumpToPage(clamped + 1) }
                self.isSyncingLinkedPage = false
            }
            self.diffDebounceWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.refreshVisualDiff() }
            self.diffDebounceWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(60), execute: work)
        }
    }

    public func refreshVisualDiff() {
        diffGeneration &+= 1
        let token = diffGeneration
        guard isVisualDiffEnabled, let leftDoc = primaryState.document, let rightDoc = splitState?.document else {
            visualDiffOverlayImage = nil
            visualDiffChangedPercent = 0
            return
        }
        let leftIdx = max(0, min(leftDoc.pageCount - 1, primaryState.currentPageIndex))
        let rightIdx = max(0, min(rightDoc.pageCount - 1, splitState?.currentPageIndex ?? leftIdx))
        let cacheKey = "\(ObjectIdentifier(leftDoc))|\(leftIdx)|\(ObjectIdentifier(rightDoc))|\(rightIdx)"
        if let cached = diffCache.object(forKey: cacheKey as NSString) {
            visualDiffOverlayImage = cached.image
            visualDiffChangedPercent = cached.changedPercent
            return
        }

        let job = UncheckedDiffJob(leftDoc: leftDoc, rightDoc: rightDoc, leftIdx: leftIdx, rightIdx: rightIdx)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let leftPage = job.leftDoc.page(at: job.leftIdx), let rightPage = job.rightDoc.page(at: job.rightIdx) else { return }
            let result = VisualDiffEngine.computePageDiff(leftPage: leftPage, rightPage: rightPage, maxDimension: 640)
            let percent = result.changedRatio * 100.0
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isVisualDiffEnabled, self.diffGeneration == token else { return }
                let nsImg = result.diffImage.map { NSImage(cgImage: $0, size: NSSize(width: result.width, height: result.height)) }
                self.diffCache.setObject(CachedVisualDiff(image: nsImg, changedPercent: percent), forKey: cacheKey as NSString)
                self.visualDiffOverlayImage = nsImg
                self.visualDiffChangedPercent = percent
            }
        }
    }

    func closePane(_ pane: WorkspacePane) {
        guard let right = splitState else { return }
        let closing = pane == .left ? primaryState : right
        let keeping = pane == .left ? right : primaryState
        guard closing.confirmDiscardOrSaveIfDirty() else { return }
        snapshotPanes([keeping])
        resetVisualDiffState(clearCache: true)
        isLeftPaneLocked = false
        if pane == .left {
            primaryState = keeping
            observePrimaryState()
        }
        closing.cleanup()
        splitState = nil
        activePane = .left
    }

    public func swapSplitPanes() {
        guard let right = splitState else { return }
        let left = primaryState
        snapshotPanes([left, right])
        primaryState = right
        observePrimaryState()
        splitState = left
        activePane = (activePane == .left) ? .right : .left
        if isVisualDiffEnabled {
            bindLinkedDiffSync()
            refreshVisualDiff()
        }
    }

    func mergeSplitPane(with otherState: ReaderState, placingOtherOn side: WorkspacePane) {
        guard splitState == nil else { return }
        snapshotPanes([primaryState, otherState])
        if side == .right {
            splitState = otherState
            activePane = .right
        } else {
            let existing = primaryState
            primaryState = otherState
            observePrimaryState()
            splitState = existing
            activePane = .left
        }
        isTopChromeHidden = false
    }

    func detachSplitStatePreservingViewports() -> ReaderState? {
        guard let right = splitState else { return nil }
        snapshotPanes([primaryState, right])
        resetVisualDiffState(clearCache: true)
        isLeftPaneLocked = false
        splitState = nil
        activePane = .left
        return right
    }

    public func showFileInFinder(_ url: URL?) {
        if let url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    func promptOpenFileOnRight() {
        let previous = splitState
        let panel = NSOpenPanel()
        panel.allowedContentTypes = VellumSupportedContentTypes.all
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.title = previous == nil
            ? AppSettings.shared.t("在右侧打开文件", "Open File on Right")
            : AppSettings.shared.t("替换右侧文件", "Replace File on Right")
        let didChoose: (NSApplication.ModalResponse) -> Void = { [weak self, weak panel] response in
            guard let self, self.splitState === previous, response == .OK, let url = panel?.url else { return }
            self.openURLInSplitPane(url)
        }
        if let window = WindowRouter.shared.window(for: self) {
            if window.attachedSheet == nil { panel.beginSheetModal(for: window, completionHandler: didChoose) }
        } else {
            panel.begin(completionHandler: didChoose)
        }
    }

    public func saveAllPositionsImmediately() {
        for pane in panesBackgroundFirst { pane.saveCurrentPosition(immediate: true) }
    }

    public func cleanupAll() {
        for pane in panesBackgroundFirst { pane.cleanup() }
    }
}
