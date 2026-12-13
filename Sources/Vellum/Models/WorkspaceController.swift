import AppKit
import Combine
import Foundation
import SwiftUI
import VellumCore

public enum WorkspacePane: Equatable {
    case left, right
}

/// Per-tab coordinator owning primary and optional Split View comparison panes plus tab-scoped chrome state.
@MainActor
public final class WorkspaceController: ObservableObject {
    private static var nextMountOrder: Int = 0
    let tabID = UUID()
    let mountOrder: Int
    @Published public private(set) var primaryState = ReaderState()
    @Published public private(set) var splitState: ReaderState? { didSet { observeSplitState() } }
    @Published public var activePane: WorkspacePane = .left

    @Published public var showSidebar: Bool = true
    @Published var sidebarWidth = ReaderSidebarMetrics.minimumWidth
    @Published public var isPureFullScreen: Bool = false
    @Published public var showFullScreenHoverBar: Bool = false
    @Published public var isTopChromeHidden: Bool = false

    private var sidebarBeforePureFullScreen: Bool = true
    private var sidebarBeforeContactSheet: Bool = true
    private var primaryObserver: AnyCancellable?
    private var splitObserver: AnyCancellable?

    public init(primaryState: ReaderState = ReaderState()) {
        Self.nextMountOrder += 1
        self.mountOrder = Self.nextMountOrder
        self.primaryState = primaryState
        observePrimaryState()
    }

    public var focusedState: ReaderState { (activePane == .right ? splitState : nil) ?? primaryState }
    public var isSplitViewActive: Bool { splitState != nil }
    var windowTitle: String { tabTitle(for: .left) }

    var hasDistinctComparison: Bool {
        guard let left = primaryState.canonicalFilePath, let right = splitState?.canonicalFilePath else { return false }
        return left != right
    }

    func tabTitle(for pane: WorkspacePane) -> String {
        let state = pane == .right ? (splitState ?? primaryState) : primaryState
        let title = state.fileURL?.lastPathComponent ?? "Vellum"
        return state.hasUnsavedAnnotations ? "\(title) •" : title
    }

    private var panesInSaveOrder: [ReaderState] {
        activePane == .left ? [splitState, primaryState].compactMap { $0 } : [primaryState, splitState].compactMap { $0 }
    }

    private var anyPaneInContactSheet: Bool {
        primaryState.showPageThumbnails || (splitState?.showPageThumbnails ?? false)
    }

    private func observePrimaryState() {
        primaryObserver = primaryState.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }

    private func observeSplitState() {
        splitObserver = splitState?.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }

    private func snapshotBothViewports() {
        for s in [primaryState, splitState].compactMap({ $0 }) {
            if let snap = s.captureViewportSnapshot() { s.pendingRestorePosition = snap }
        }
    }

    // MARK: - Chrome, Contact Sheet & Pure Full Screen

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
        pane.setPageThumbnailsVisible(visible)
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
            exitPureFullScreenState()
        }
    }

    public func syncExitedFullScreenFromSystem() {
        guard isPureFullScreen else { return }
        exitPureFullScreenState()
    }

    private func exitPureFullScreenState() {
        isPureFullScreen = false
        showFullScreenHoverBar = false
        if anyPaneInContactSheet { sidebarBeforeContactSheet = sidebarBeforePureFullScreen } else { showSidebar = sidebarBeforePureFullScreen }
    }

    func preserveViewports() {
        for s in [primaryState, splitState].compactMap({ $0 }) {
            if let snap = s.captureViewportSnapshot() {
                s.pendingRestorePosition = snap
                s.saveCurrentPosition(immediate: true)
            }
            if s.showSearchBar, !s.searchQuery.isEmpty { s.pendingSearchAfterDocumentAttach = s.searchQuery }
        }
    }

    func confirmClose() -> Bool {
        primaryState.confirmDiscardOrSaveIfDirty(clearDirtyOnDiscard: false)
            && (splitState?.confirmDiscardOrSaveIfDirty(clearDirtyOnDiscard: false) ?? true)
    }

    // MARK: - Split View

    public func toggleSplitView() { splitState != nil ? closeSplitView() : compareSamePDF() }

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
            guard right.document != nil else { right.cleanup(); return }
            splitState = right
        }
        activePane = .right
    }

    public func closeSplitView() {
        guard let right = splitState, right.confirmDiscardOrSaveIfDirty() else { return }
        right.cleanup()
        splitState = nil
        activePane = .left
    }

    func closePane(_ pane: WorkspacePane) {
        guard splitState != nil else { return }
        if pane == .right { closeSplitView(); return }
        guard primaryState.confirmDiscardOrSaveIfDirty() else { return }
        swapSplitPanes()
        splitState?.cleanup()
        splitState = nil
        activePane = .left
    }

    public func swapSplitPanes() {
        guard let right = splitState else { return }
        snapshotBothViewports()
        let left = primaryState
        primaryState = right
        observePrimaryState()
        splitState = left
        activePane = (activePane == .left) ? .right : .left
    }

    func mergeSplitPane(with otherState: ReaderState, placingOtherOn side: WorkspacePane) {
        guard splitState == nil else { return }
        if let snap = primaryState.captureViewportSnapshot() { primaryState.pendingRestorePosition = snap }
        if let snap = otherState.captureViewportSnapshot() { otherState.pendingRestorePosition = snap }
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
        snapshotBothViewports()
        splitState = nil
        activePane = .left
        return right
    }

    public func showFileInFinder(_ url: URL?) {
        if let url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    public func promptOpenFileInSplitView() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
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

    public func saveAllPositionsImmediately() { panesInSaveOrder.forEach { $0.saveCurrentPosition(immediate: true) } }
    public func cleanupAll() { panesInSaveOrder.forEach { $0.cleanup() } }
}
