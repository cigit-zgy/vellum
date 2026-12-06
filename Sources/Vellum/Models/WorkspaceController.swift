import AppKit
import Foundation
import SwiftUI

public enum WorkspacePane: Equatable {
    case left
    case right
}

/// Manages PDF Expert-style document tabs inside a window PLUS optional side-by-side Split View
/// so two PDFs (or two sections of the same PDF) can be compared simultaneously.
@MainActor
public final class WorkspaceController: ObservableObject {
    @Published public var tabs: [ReaderState]
    @Published public var activeTabID: UUID
    @Published public var splitState: ReaderState? = nil
    @Published public var activePane: WorkspacePane = .left

    public init() {
        let initial = ReaderState()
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

        // If already open in a left tab, focus it
        if let existing = tabs.first(where: {
            $0.fileURL?.standardizedFileURL.resolvingSymlinksInPath().path == canonical
        }) {
            activeTabID = existing.windowID
            activePane = .left
            return
        }

        // Reuse an empty active tab if present
        if activeLeftTab.document == nil {
            activeLeftTab.openFile(url)
            activePane = .left
            return
        }

        // Open as a new PDF Expert tab inside this window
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
            // Reset last tab to clean empty welcome screen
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
