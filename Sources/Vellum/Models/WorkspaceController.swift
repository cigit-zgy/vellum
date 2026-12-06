import AppKit
import Combine
import Foundation
import SwiftUI

public enum WorkspacePane: Equatable {
    case left
    case right
}

/// Window-level coordinator owning:
/// - Document tabs (reorderable + tear-off preserving exact viewport)
/// - Side-by-side Split View (same PDF or two different PDFs)
/// - Single source of truth for window-level `showSidebar`, `isPureFullScreen`, and `showFullScreenHoverBar`
/// - Live subscription forwarding focused pane changes so window title/menus stay 100% reactive.
@MainActor
public final class WorkspaceController: ObservableObject {
    @Published public var tabs: [ReaderState]
    @Published public var activeTabID: UUID {
        didSet { rebindFocusedStateObserver() }
    }
    @Published public var splitState: ReaderState? = nil {
        didSet { rebindFocusedStateObserver() }
    }
    @Published public var activePane: WorkspacePane = .left {
        didSet { rebindFocusedStateObserver() }
    }

    // Window-level display chrome (single source of truth across tabs & Split View)
    @Published public var showSidebar: Bool = true
    @Published public var isPureFullScreen: Bool = false
    @Published public var showFullScreenHoverBar: Bool = false

    private var sidebarBeforePureFullScreen: Bool = true
    private var sidebarBeforeContactSheet: Bool = true
    private var focusedObserver: AnyCancellable?

    public init(initialState: ReaderState? = nil) {
        let initial = initialState ?? ReaderState()
        self.tabs = [initial]
        self.activeTabID = initial.windowID
        rebindFocusedStateObserver()
    }

    public var activeLeftTab: ReaderState {
        tabs.first(where: { $0.windowID == activeTabID }) ?? tabs[0]
    }

    public var focusedState: ReaderState {
        if activePane == .right, let splitState {
            return splitState
        }
        return activeLeftTab
    }

    public var isSplitViewActive: Bool {
        splitState != nil
    }

    private func rebindFocusedStateObserver() {
        focusedObserver = focusedState.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    // MARK: - Window-Level Sidebar, Contact Sheet & Pure Full Screen

    public func setSidebarMode(visible: Bool, tab: SidebarTab? = nil) {
        if focusedState.showPageThumbnails {
            focusedState.setPageThumbnailsVisible(false)
        }
        if let tab {
            focusedState.sidebarTab = tab
        }
        showSidebar = visible
    }

    public func setContactSheetVisible(_ visible: Bool, for target: ReaderState? = nil) {
        let pane = target ?? focusedState
        guard pane.document != nil else { return }
        if visible {
            if !pane.showPageThumbnails {
                sidebarBeforeContactSheet = showSidebar
                showSidebar = false
                pane.setPageThumbnailsVisible(true)
            }
        } else {
            if pane.showPageThumbnails {
                pane.setPageThumbnailsVisible(false)
                if !isPureFullScreen {
                    showSidebar = sidebarBeforeContactSheet
                }
            }
        }
    }

    public func toggleContactSheet(for target: ReaderState? = nil) {
        let pane = target ?? focusedState
        setContactSheetVisible(!pane.showPageThumbnails, for: pane)
    }

    public func togglePureFullScreen() {
        if !isPureFullScreen {
            sidebarBeforePureFullScreen = showSidebar
            showSidebar = false
            focusedState.dismissAnnotationPopovers()
            isPureFullScreen = true
            showFullScreenHoverBar = false
        } else {
            isPureFullScreen = false
            showFullScreenHoverBar = false
            if !focusedState.showPageThumbnails {
                showSidebar = sidebarBeforePureFullScreen
            }
        }
    }

    public func syncExitedFullScreenFromSystem() {
        guard isPureFullScreen else { return }
        isPureFullScreen = false
        showFullScreenHoverBar = false
        if !focusedState.showPageThumbnails {
            showSidebar = sidebarBeforePureFullScreen
        }
    }

    // MARK: - Tabs & Tear-Off Window

    public func openURL(_ url: URL) {
        let canonical = url.standardizedFileURL.resolvingSymlinksInPath().path

        if let existing = tabs.first(where: { $0.canonicalFilePath == canonical }) {
            activeTabID = existing.windowID
            activePane = .left
            return
        }

        if activeLeftTab.document == nil {
            activeLeftTab.openFile(url)
            activePane = .left
            return
        }

        let newTab = ReaderState(initialURL: url)
        tabs.append(newTab)
        activeTabID = newTab.windowID
        activePane = .left
    }

    public func openNewEmptyTab() {
        let newTab = ReaderState()
        tabs.append(newTab)
        activeTabID = newTab.windowID
        activePane = .left
    }

    public func closeTab(_ id: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.windowID == id }) else { return }
        guard tabs[idx].confirmDiscardOrSaveIfDirty() else { return }
        tabs[idx].cleanup()

        if tabs.count == 1 {
            let fresh = ReaderState()
            tabs = [fresh]
            activeTabID = fresh.windowID
            activePane = .left
            return
        }

        tabs.remove(at: idx)
        if activeTabID == id {
            let nextIdx = max(0, min(tabs.count - 1, idx - 1))
            activeTabID = tabs[nextIdx].windowID
        }
    }

    public func moveTab(id: UUID, toIndex targetIndex: Int) {
        guard let fromIndex = tabs.firstIndex(where: { $0.windowID == id }) else { return }
        let clamped = max(0, min(tabs.count - 1, targetIndex))
        guard fromIndex != clamped else { return }
        let tab = tabs.remove(at: fromIndex)
        tabs.insert(tab, at: clamped)
    }

    /// Captures exact viewport snapshot BEFORE detaching so the new window restores the exact page & zoom.
    public func detachTabToNewWindow(_ id: UUID) {
        guard tabs.count > 1, let idx = tabs.firstIndex(where: { $0.windowID == id }) else { return }
        let detached = tabs[idx]
        if let snap = detached.captureViewportSnapshot() {
            detached.pendingRestorePosition = snap
            detached.saveCurrentPosition(immediate: true)
        }
        tabs.remove(at: idx)
        if activeTabID == id {
            let nextIdx = max(0, min(tabs.count - 1, idx - 1))
            activeTabID = tabs[nextIdx].windowID
        }
        WindowRouter.shared.openDetachedTab(detached)
    }

    // MARK: - Split View

    public func toggleSplitView(referenceTab: ReaderState? = nil) {
        if let existing = splitState {
            guard existing.confirmDiscardOrSaveIfDirty() else { return }
            existing.cleanup()
            splitState = nil
            activePane = .left
        } else {
            let source = referenceTab ?? activeLeftTab
            let right = ReaderState()
            if let url = source.fileURL {
                right.openFile(url)
            }
            splitState = right
            activePane = .right
        }
    }

    public func openURLInSplitPane(_ url: URL) {
        if let right = splitState {
            right.openFile(url)
        } else {
            splitState = ReaderState(initialURL: url)
        }
        activePane = .right
    }

    public func closeSplitView() {
        guard let right = splitState else { return }
        guard right.confirmDiscardOrSaveIfDirty() else { return }
        right.cleanup()
        splitState = nil
        activePane = .left
    }

    public func swapSplitPanes() {
        guard let right = splitState,
              let idx = tabs.firstIndex(where: { $0.windowID == activeTabID }) else { return }
        let left = tabs[idx]
        // Preserve both panes' viewports across swap
        if let leftSnap = left.captureViewportSnapshot() { left.pendingRestorePosition = leftSnap }
        if let rightSnap = right.captureViewportSnapshot() { right.pendingRestorePosition = rightSnap }
        tabs[idx] = right
        activeTabID = right.windowID
        splitState = left
    }

    public func showFileInFinder(_ url: URL?) {
        guard let url else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    public func promptOpenFileInSplitView() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            openURLInSplitPane(url)
        }
    }

    /// Saves inactive tabs/panes first and focused pane LAST so the most recently interacted pane wins
    /// when both Split View panes view the same canonical file.
    public func saveAllPositionsImmediately() {
        let focused = focusedState
        for tab in tabs where tab !== focused {
            tab.saveCurrentPosition(immediate: true)
        }
        if let right = splitState, right !== focused {
            right.saveCurrentPosition(immediate: true)
        }
        focused.saveCurrentPosition(immediate: true)
    }

    public func cleanupAll() {
        saveAllPositionsImmediately()
        for tab in tabs {
            tab.cleanup()
        }
        splitState?.cleanup()
    }
}
