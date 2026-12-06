import AppKit
import Foundation
import SwiftUI

public enum WorkspacePane: Equatable {
    case left
    case right
}

/// Manages PDF Expert-style document tabs inside a window (reorderable + detachable into new windows)
/// PLUS side-by-side Split View for comparing the same PDF or two different PDFs.
@MainActor
public final class WorkspaceController: ObservableObject {
    @Published public var tabs: [ReaderState]
    @Published public var activeTabID: UUID
    @Published public var splitState: ReaderState? = nil
    @Published public var activePane: WorkspacePane = .left

    public init(initialState: ReaderState? = nil) {
        let initial = initialState ?? ReaderState()
        self.tabs = [initial]
        self.activeTabID = initial.windowID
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

    public func openURL(_ url: URL) {
        let canonical = url.standardizedFileURL.resolvingSymlinksInPath().path

        if let existing = tabs.first(where: {
            $0.fileURL?.standardizedFileURL.resolvingSymlinksInPath().path == canonical
        }) {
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
        tabs[idx].saveCurrentPosition(immediate: true)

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

    /// Reorders tabs cleanly when dragging left/right across the Preview tab bar.
    public func moveTab(id: UUID, toIndex targetIndex: Int) {
        guard let fromIndex = tabs.firstIndex(where: { $0.windowID == id }) else { return }
        let clamped = max(0, min(tabs.count - 1, targetIndex))
        guard fromIndex != clamped else { return }
        let tab = tabs.remove(at: fromIndex)
        tabs.insert(tab, at: clamped)
    }

    /// Detaches a tab out of this window into its own brand-new independent Vellum window,
    /// preserving the exact ReaderState (page, zoom, annotations, scroll position) seamlessly.
    public func detachTabToNewWindow(_ id: UUID) {
        guard tabs.count > 1, let idx = tabs.firstIndex(where: { $0.windowID == id }) else { return }
        let detached = tabs.remove(at: idx)
        detached.saveCurrentPosition(immediate: true)
        if activeTabID == id {
            let nextIdx = max(0, min(tabs.count - 1, idx - 1))
            activeTabID = tabs[nextIdx].windowID
        }
        WindowRouter.shared.openDetachedTab(detached)
    }

    /// Toggles PDF Expert-style side-by-side Split View (defaults to opening the SAME PDF on both sides
    /// with independent scrolling/zooming/thumbnails for instant cross-section comparison).
    public func toggleSplitView(referenceTab: ReaderState? = nil) {
        if let existing = splitState {
            existing.saveCurrentPosition(immediate: true)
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
        splitState?.saveCurrentPosition(immediate: true)
        splitState = nil
        activePane = .left
    }

    public func swapSplitPanes() {
        guard let right = splitState,
              let idx = tabs.firstIndex(where: { $0.windowID == activeTabID }) else { return }
        let left = tabs[idx]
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

    public func saveAllPositionsImmediately() {
        for tab in tabs {
            tab.saveCurrentPosition(immediate: true)
        }
        splitState?.saveCurrentPosition(immediate: true)
    }
}
