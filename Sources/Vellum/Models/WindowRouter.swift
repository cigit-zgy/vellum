import AppKit
import Combine
import UniformTypeIdentifiers
import VellumCore

enum VellumSupportedContentTypes {
    static let psd = UTType(filenameExtension: "psd") ?? .data
    static let all: [UTType] = [.pdf, psd, .svg, .tiff, .png, .jpeg, .webP]
}

/// Tabs own their reading state independently of the SwiftUI view mounted in the window.
@MainActor
final class ReaderWindowTabs: ObservableObject {
    @Published private(set) var tabs: [WorkspaceController]
    @Published private(set) var active: WorkspaceController

    init() {
        let initial = WorkspaceController()
        tabs = [initial]
        active = initial
    }

    func select(_ tab: WorkspaceController) {
        guard active !== tab, tabs.contains(where: { $0 === tab }) else { return }
        // Persist reading progress to disk without re-queuing a viewport restore:
        // all tabs in the window stay mounted so switching is 100% stationary.
        active.saveAllPositionsImmediately()
        if active.isPureFullScreen {
            active.syncExitedFullScreenFromSystem()
            tab.togglePureFullScreen()
        }
        tab.isTopChromeHidden = false
        active = tab
    }

    func advance(by offset: Int) {
        guard let index = tabs.firstIndex(where: { $0 === active }), tabs.count > 1 else { return }
        select(tabs[(index + offset + tabs.count) % tabs.count])
    }

    /// Inserts `tab` at `index` (`0...count`; nil appends) and makes it the active tab.
    func insert(_ tab: WorkspaceController, at index: Int? = nil) {
        let index = min(max(0, index ?? tabs.count), tabs.count)
        tabs.insert(tab, at: index)
        select(tab)
    }

    /// Insertion slot (`0...count`) a tab dropped on `side` of `target` lands in; nil = the end of the tab bar.
    func dropSlot(relativeTo target: WorkspaceController?, side: DropInsertSide) -> Int {
        guard let target, let index = tabs.firstIndex(where: { $0 === target }) else { return tabs.count }
        return side == .before ? index : index + 1
    }

    /// Index `tab` ends up at when moved to insertion slot `slot`, or nil when the order would stay the same.
    func landingIndex(of tab: WorkspaceController, forSlot slot: Int) -> Int? {
        guard let source = tabs.firstIndex(where: { $0 === tab }) else { return nil }
        let landing = source < slot ? slot - 1 : slot
        return landing == source ? nil : landing
    }

    /// Moves `tab` to insertion slot `slot` (`0...count`), so any two tabs can be swapped.
    @discardableResult
    func move(_ tab: WorkspaceController, toSlot slot: Int) -> Bool {
        guard let source = tabs.firstIndex(where: { $0 === tab }),
              let landing = landingIndex(of: tab, forSlot: slot) else { return false }
        tabs.remove(at: source)
        tabs.insert(tab, at: landing)
        return true
    }

    func remove(_ tab: WorkspaceController) {
        guard tabs.count > 1, let index = tabs.firstIndex(where: { $0 === tab }) else { return }
        if active === tab {
            select(tabs[index + 1 < tabs.count ? index + 1 : index - 1])
        }
        tabs.remove(at: index)
    }

    /// Merges two open single-document tabs in this window into one paired Split View tab
    /// without reloading either PDF.
    @discardableResult
    func mergeTabsForSplitView(
        dragged: WorkspaceController,
        into partner: WorkspaceController,
        placingDraggedOn side: WorkspacePane
    ) -> Bool {
        guard dragged !== partner,
              !dragged.isSplitViewActive,
              !partner.isSplitViewActive,
              dragged.primaryState.document != nil,
              partner.primaryState.document != nil,
              let draggedIdx = tabs.firstIndex(where: { $0 === dragged }),
              tabs.contains(where: { $0 === partner }) else { return false }
        let otherState = dragged.primaryState
        tabs.remove(at: draggedIdx)
        partner.mergeSplitPane(with: otherState, placingOtherOn: side)
        active = partner
        return true
    }

    /// Unlinks a paired Split View tab back into two separate independent tabs without closing either PDF.
    func separateSplitViewIntoTabs(_ tab: WorkspaceController) {
        guard tab.hasDistinctComparison,
              let idx = tabs.firstIndex(where: { $0 === tab }),
              let rightState = tab.detachSplitStatePreservingViewports() else { return }
        let detachedTab = WorkspaceController(primaryState: rightState)
        detachedTab.showSidebar = tab.showSidebar
        detachedTab.sidebarWidth = tab.sidebarWidth
        tabs.insert(detachedTab, at: idx + 1)
    }

    func adoptDetachedTab(_ tab: WorkspaceController) {
        active.cleanupAll()
        tabs = [tab]
        active = tab
    }

    func relinquishOnlyTab() {
        let replacement = WorkspaceController()
        tabs = [replacement]
        active = replacement
    }

    func confirmClose() -> Bool {
        for tab in [active] + tabs.filter({ $0 !== active }) {
            guard tab.confirmClose() else {
                select(tab)
                return false
            }
        }
        return true
    }
}

@MainActor
final class WindowRouter {
    static let shared = WindowRouter()

    private struct Entry {
        weak var tabs: ReaderWindowTabs?
        weak var window: NSWindow?
    }

    private enum WindowRequest {
        case empty
        case document(URL)
        case detached(WorkspaceController)
    }

    private var entries: [Entry] = []
    private var requests: [UUID: WindowRequest] = [:]
    private var pendingURLs: [URL] = []
    private weak var lastActiveTabs: ReaderWindowTabs?
    /// The tab whose drag is in progress, or nil. Set when the drag starts so drop targets can
    /// tell a real move from a no-op (dropping a tab beside itself).
    var draggingTabID: UUID?
    var lastActiveWorkspace: WorkspaceController? { lastActiveTabs?.active }
    var openReaderScene: ((UUID) -> Void)?

    func register(_ tabs: ReaderWindowTabs, window: NSWindow, requestID: UUID?) {
        entries.removeAll { $0.tabs == nil || $0.window == nil }
        guard !entries.contains(where: { $0.window === window }) else { return }
        entries.append(Entry(tabs: tabs, window: window))

        if let requestID, let request = requests.removeValue(forKey: requestID) {
            switch request {
            case .empty: break
            case let .document(url): tabs.active.primaryState.openFile(url)
            case let .detached(tab): tabs.adoptDetachedTab(tab)
            }
            select(window, tabs: tabs)
        } else if window.isKeyWindow || lastActiveTabs == nil {
            lastActiveTabs = tabs
        }
        routePendingURLs()
    }

    func unregister(_ tabs: ReaderWindowTabs, window: NSWindow) {
        guard entries.contains(where: { $0.window === window }) else { return }
        for tab in tabs.tabs where tab !== tabs.active { tab.cleanupAll() }
        tabs.active.cleanupAll()
        entries.removeAll { $0.tabs == nil || $0.window == nil || $0.window === window }
        if lastActiveTabs === tabs { lastActiveTabs = activeReader()?.tabs }
    }

    func markActive(_ tabs: ReaderWindowTabs, window: NSWindow) {
        guard entries.contains(where: { $0.window === window }) else { return }
        lastActiveTabs = tabs
    }

    func openNewTab(from workspace: WorkspaceController?) {
        let tabs = workspace.flatMap { entry(containing: $0)?.tabs } ?? activeReader()?.tabs
        if let tabs {
            tabs.insert(WorkspaceController())
        } else {
            openNewWindow()
        }
    }

    func openNewWindow() {
        requestWindow(.empty)
    }

    func closeTab(_ workspace: WorkspaceController, pane: WorkspacePane? = nil) {
        guard let entry = entry(containing: workspace), let tabs = entry.tabs else { return }
        if workspace.isSplitViewActive {
            workspace.closePane(pane ?? workspace.activePane)
            return
        }
        if tabs.tabs.count == 1 {
            entry.window?.performClose(nil)
        } else if workspace.confirmClose() {
            tabs.remove(workspace)
            workspace.cleanupAll()
        }
    }

    func detachTab(_ workspace: WorkspaceController) {
        guard openReaderScene != nil, let tabs = entry(containing: workspace)?.tabs,
              tabs.tabs.count > 1 else { return }
        workspace.preserveViewports()
        tabs.remove(workspace)
        requestWindow(.detached(workspace))
    }

    /// Whether a drop into `slot` (`0...count`) would change the tab order; drives the insertion indicator.
    func dropChangesOrder(in tabs: ReaderWindowTabs, slot: Int) -> Bool {
        guard let id = draggingTabID, let tab = tabs.tabs.first(where: { $0.tabID == id }) else { return true }
        return tabs.landingIndex(of: tab, forSlot: slot) != nil
    }

    /// Moves the tab with `id` into insertion slot `slot` (`0...count`) of `destination`,
    /// across windows if needed.
    @discardableResult
    func moveTab(id: UUID, to destination: ReaderWindowTabs, slot: Int) -> Bool {
        for entry in entries {
            guard let source = entry.tabs, let tab = source.tabs.first(where: { $0.tabID == id }) else { continue }
            if source === destination {
                return source.move(tab, toSlot: slot)
            }
            guard let sourceWindow = entry.window else { return false }
            if source.tabs.count == 1 {
                tab.preserveViewports()
                tab.syncExitedFullScreenFromSystem()
                // Replace the source's ownership before closing its now-empty window.
                source.relinquishOnlyTab()
                sourceWindow.close()
            } else {
                source.remove(tab)
            }
            destination.insert(tab, at: slot)
            return true
        }
        return false
    }

    func promptOpenFiles(from workspace: WorkspaceController? = nil) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = VellumSupportedContentTypes.all
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        if let workspace, let entry = entry(containing: workspace), let tabs = entry.tabs, let window = entry.window {
            tabs.select(workspace)
            select(window, tabs: tabs)
        }
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { routeExternalURL(url) }
    }

    func routeExternalURL(_ url: URL) {
        if url.scheme?.lowercased() == "vellum" {
            routeDeepLink(url)
            return
        }
        guard let validated = try? VellumFileSafety.validateDocumentURL(url) else { return }
        pendingURLs.append(validated.url)
        routePendingURLs()
    }

    func routeDeepLink(_ url: URL) {
        guard let deepLink = try? ForwardSyncRouter.parse(url: url) else { return }
        switch deepLink {
        case let .sync(fileURL, page, line, _):
            routeExternalURL(fileURL)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                guard let self else { return }
                let path = fileURL.standardizedFileURL.resolvingSymlinksInPath().path
                if let (_, _, workspace, pane) = self.reader(for: path) {
                    let state = pane == .right ? (workspace.splitState ?? workspace.primaryState) : workspace.primaryState
                    state.applyForwardSync(page: page, line: line)
                }
            }
        case let .open(fileURL, _, page):
            routeExternalURL(fileURL)
            if let page {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                    guard let self else { return }
                    let path = fileURL.standardizedFileURL.resolvingSymlinksInPath().path
                    if let (_, _, workspace, pane) = self.reader(for: path) {
                        let state = pane == .right ? (workspace.splitState ?? workspace.primaryState) : workspace.primaryState
                        state.jumpToPage(page)
                    }
                }
            }
        }
    }

    /// Asks every reader window to resolve unsaved edits; used by ⌘Q.
    func confirmCloseAll() -> Bool {
        for entry in entries {
            guard let tabs = entry.tabs else { continue }
            if !tabs.confirmClose() { return false }
        }
        return true
    }

    /// True when the key window is a registered reader window (not Settings or a panel).
    func isReaderWindow(_ window: NSWindow?) -> Bool {
        guard let window else { return false }
        return entries.contains { $0.window === window }
    }

    func saveAllPositionsImmediately() {
        let active = lastActiveWorkspace
        for entry in entries {
            for tab in entry.tabs?.tabs ?? [] where tab !== active {
                tab.saveAllPositionsImmediately()
            }
        }
        active?.saveAllPositionsImmediately()
    }

    func window(for workspace: WorkspaceController) -> NSWindow? {
        entry(containing: workspace)?.window
    }

    func printDocument(in workspace: WorkspaceController) {
        guard let window = window(for: workspace) else { return }
        workspace.focusedState.printDocument(in: window)
    }

    private func requestWindow(_ request: WindowRequest) {
        guard let openReaderScene else { return }
        let id = UUID()
        requests[id] = request
        openReaderScene(id)
    }

    private func routePendingURLs() {
        while requests.isEmpty, let url = pendingURLs.first {
            let path = url.standardizedFileURL.resolvingSymlinksInPath().path
            if let (window, tabs, workspace, pane) = reader(for: path) {
                pendingURLs.removeFirst()
                workspace.activePane = pane
                tabs.select(workspace)
                select(window, tabs: tabs)
            } else if let entry = activeReader(), let window = entry.window, let tabs = entry.tabs {
                pendingURLs.removeFirst()
                let tab = !tabs.active.primaryState.hasLoadedContent ? tabs.active : WorkspaceController()
                tab.primaryState.openFile(url)
                guard tab.primaryState.hasLoadedContent else { continue }
                tab.activePane = .left
                if tab !== tabs.active { tabs.insert(tab) }
                select(window, tabs: tabs)
            } else if openReaderScene != nil {
                pendingURLs.removeFirst()
                requestWindow(.document(url))
            } else {
                break
            }
        }
    }

    private func reader(for path: String) -> (NSWindow, ReaderWindowTabs, WorkspaceController, WorkspacePane)? {
        for pane in [WorkspacePane.left, .right] {
            for entry in entries {
                guard let window = entry.window, let tabs = entry.tabs else { continue }
                for tab in tabs.tabs {
                    let state = pane == .left ? tab.primaryState : tab.splitState
                    if state?.canonicalFilePath == path, state?.hasLoadedContent == true {
                        return (window, tabs, tab, pane)
                    }
                }
            }
        }
        return nil
    }

    private func entry(containing workspace: WorkspaceController) -> Entry? {
        entries.first { $0.tabs?.tabs.contains(where: { $0 === workspace }) == true }
    }

    private func activeReader() -> Entry? {
        if let key = NSApp.keyWindow, let entry = entries.first(where: { $0.window === key }) {
            return entry
        }
        if let lastActiveTabs, let entry = entries.first(where: { $0.tabs === lastActiveTabs }) {
            return entry
        }
        return entries.last { $0.window?.isVisible == true } ?? entries.last
    }

    private func select(_ window: NSWindow, tabs: ReaderWindowTabs) {
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        lastActiveTabs = tabs
    }
}
