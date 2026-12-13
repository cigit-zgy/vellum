import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers
import VellumCore

/// Per-window ordered tab container owning independent `WorkspaceController` instances.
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

    func insert(_ tab: WorkspaceController, at index: Int? = nil) {
        let clamped = min(max(0, index ?? tabs.count), tabs.count)
        tabs.insert(tab, at: clamped)
        select(tab)
    }

    func landingIndex(of tab: WorkspaceController, forSlot slot: Int) -> Int? {
        guard let source = tabs.firstIndex(where: { $0 === tab }) else { return nil }
        return PageOrderMath.singleMoveLandingIndex(source: source, count: tabs.count, toSlot: slot)
    }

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
        if active === tab { select(tabs[index + 1 < tabs.count ? index + 1 : index - 1]) }
        tabs.remove(at: index)
    }

    @discardableResult
    func mergeTabsForSplitView(
        dragged: WorkspaceController,
        into partner: WorkspaceController,
        placingDraggedOn side: WorkspacePane
    ) -> Bool {
        guard dragged !== partner, !dragged.isSplitViewActive, !partner.isSplitViewActive,
              dragged.primaryState.document != nil, partner.primaryState.document != nil,
              let draggedIdx = tabs.firstIndex(where: { $0 === dragged }),
              tabs.contains(where: { $0 === partner }) else { return false }
        let otherState = dragged.primaryState
        tabs.remove(at: draggedIdx)
        partner.mergeSplitPane(with: otherState, placingOtherOn: side)
        active = partner
        return true
    }

    func separateSplitViewIntoTabs(_ tab: WorkspaceController) {
        guard tab.hasDistinctComparison,
              let idx = tabs.firstIndex(where: { $0 === tab }),
              let rightState = tab.detachSplitStatePreservingViewports() else { return }
        let detached = WorkspaceController(primaryState: rightState)
        detached.showSidebar = tab.showSidebar
        detached.sidebarWidth = tab.sidebarWidth
        tabs.insert(detached, at: idx + 1)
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
            guard tab.confirmClose() else { select(tab); return false }
        }
        return true
    }
}

/// Window lifecycle & external PDF routing coordinator backed by `WindowRoutePlanner` SSOT.
@MainActor
final class WindowRouter {
    static let shared = WindowRouter()

    private struct Entry { weak var tabs: ReaderWindowTabs?; weak var window: NSWindow? }
    private enum WindowRequest { case empty, document(URL), detached(WorkspaceController) }

    private var entries: [Entry] = []
    private var requests: [UUID: WindowRequest] = [:]
    private var pendingURLs: [URL] = []
    private weak var lastActiveTabs: ReaderWindowTabs?
    var draggingTabID: UUID?
    var lastActiveWorkspace: WorkspaceController? { lastActiveTabs?.active }
    var openReaderScene: ((UUID) -> Void)?

    func bindOpenWindow(_ action: OpenWindowAction) {
        let wasNil = (openReaderScene == nil)
        openReaderScene = { id in action(id: "reader", value: id) }
        if wasNil && !pendingURLs.isEmpty {
            DispatchQueue.main.async { [weak self] in self?.routePendingURLs() }
        }
    }

    func ensureWindowForPendingURLs() { if !pendingURLs.isEmpty { routePendingURLs() } }

    func register(_ tabs: ReaderWindowTabs, window: NSWindow, requestID: UUID?) {
        entries.removeAll { $0.tabs == nil || $0.window == nil }
        guard !entries.contains(where: { $0.window === window }) else { return }

        let hasOtherOrPendingDoc = !entries.isEmpty || requests.values.contains {
            if case .document = $0 { return true }; return false
        }
        if WindowRoutePlanner.shouldDismissStrayRestoredWindow(
            hasRequestID: requestID != nil,
            hasDocument: tabs.active.primaryState.document != nil,
            hasPendingURLs: !pendingURLs.isEmpty,
            hasOtherWindowOrPendingDocumentRequest: hasOtherOrPendingDoc
        ) {
            DispatchQueue.main.async { [weak window] in window?.close() }
            return
        }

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
        if let tabs = workspace.flatMap({ entry(containing: $0)?.tabs }) ?? activeReader()?.tabs {
            tabs.insert(WorkspaceController())
        } else {
            openNewWindow()
        }
    }

    func openNewWindow() { requestWindow(.empty) }

    func closeTab(_ workspace: WorkspaceController, pane: WorkspacePane? = nil) {
        guard let entry = entry(containing: workspace), let tabs = entry.tabs else { return }
        if workspace.isSplitViewActive { workspace.closePane(pane ?? workspace.activePane); return }
        if tabs.tabs.count == 1 {
            entry.window?.performClose(nil)
        } else if workspace.confirmClose() {
            tabs.remove(workspace)
            workspace.cleanupAll()
        }
    }

    func detachTab(_ workspace: WorkspaceController) {
        guard openReaderScene != nil, let tabs = entry(containing: workspace)?.tabs, tabs.tabs.count > 1 else { return }
        workspace.preserveViewports()
        tabs.remove(workspace)
        requestWindow(.detached(workspace))
    }

    func promptOpenFiles(from workspace: WorkspaceController? = nil) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        if let workspace, let entry = entry(containing: workspace), let tabs = entry.tabs, let window = entry.window {
            tabs.select(workspace)
            select(window, tabs: tabs)
        }
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { routeExternalURL(url) }
    }

    @discardableResult
    func routeExternalURL(_ url: URL) -> Bool {
        guard let resolved = ExternalPDFURL.normalize(url) else { return false }
        pendingURLs.append(resolved)
        routePendingURLs()
        return true
    }

    func confirmCloseAll() -> Bool {
        entries.allSatisfy { $0.tabs?.confirmClose() ?? true }
    }

    func isReaderWindow(_ window: NSWindow?) -> Bool {
        guard let window else { return false }
        return entries.contains { $0.window === window }
    }

    func saveAllPositionsImmediately() {
        let active = lastActiveWorkspace
        for entry in entries {
            for tab in entry.tabs?.tabs ?? [] where tab !== active { tab.saveAllPositionsImmediately() }
        }
        active?.saveAllPositionsImmediately()
    }

    func window(for workspace: WorkspaceController) -> NSWindow? { entry(containing: workspace)?.window }

    func printDocument(in workspace: WorkspaceController) {
        guard let window = window(for: workspace) else { return }
        workspace.focusedState.printDocument(in: window)
    }

    private func requestWindow(_ request: WindowRequest) {
        guard let openReaderScene else { return }
        let id = UUID()
        requests[id] = request
        NSApp.activate(ignoringOtherApps: true)
        openReaderScene(id)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
            guard let self, self.requests.removeValue(forKey: id) != nil else { return }
            self.routePendingURLs()
        }
    }

    private func routePendingURLs() {
        while requests.isEmpty, let url = pendingURLs.first {
            let path = ExternalPDFURL.canonicalPath(of: url)
            let existing = reader(for: path)
            let active = activeReader()
            let decision = WindowRoutePlanner.decideOpen(
                fileExists: FileManager.default.fileExists(atPath: path),
                alreadyOpen: existing != nil,
                hasActiveWindow: active?.window != nil && active?.tabs != nil,
                canSpawnWindow: openReaderScene != nil
            )
            switch decision {
            case .missingFile:
                pendingURLs.removeFirst()
                presentUnopenableFileFeedback(for: url)
            case .focusExisting:
                pendingURLs.removeFirst()
                if let (window, tabs, workspace, pane) = existing {
                    workspace.activePane = pane
                    tabs.select(workspace)
                    select(window, tabs: tabs)
                }
            case .openInCurrentWindow:
                pendingURLs.removeFirst()
                guard let window = active?.window, let tabs = active?.tabs else { continue }
                let tab = tabs.active.primaryState.document == nil ? tabs.active : WorkspaceController()
                tab.primaryState.openFile(url)
                guard tab.primaryState.document != nil else { presentUnopenableFileFeedback(for: url); continue }
                tab.activePane = .left
                if tab !== tabs.active { tabs.insert(tab) }
                select(window, tabs: tabs)
            case .openNewWindow:
                pendingURLs.removeFirst()
                requestWindow(.document(url))
            case .deferUntilReady:
                return
            }
        }
    }

    private func presentUnopenableFileFeedback(for url: URL) {
        let s = AppSettings.shared
        let name = url.lastPathComponent
        if let entry = activeReader(), let window = entry.window, let tabs = entry.tabs {
            select(window, tabs: tabs)
            tabs.active.focusedState.showToast(
                s.t("文件不存在或无法打开：\(name)", "File not found or unreadable: \(name)"), isError: true
            )
        } else {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = s.t("无法打开文件", "Unable to Open File")
            alert.informativeText = s.t("「\(name)」可能已被移动、重命名或删除。", "\"\(name)\" may have been moved, renamed, or deleted.")
            alert.addButton(withTitle: s.t("好", "OK"))
            alert.runModal()
        }
    }

    private func reader(for path: String) -> (NSWindow, ReaderWindowTabs, WorkspaceController, WorkspacePane)? {
        for pane in [WorkspacePane.left, .right] {
            for entry in entries {
                guard let window = entry.window, let tabs = entry.tabs else { continue }
                for tab in tabs.tabs {
                    let state = pane == .left ? tab.primaryState : tab.splitState
                    if state?.canonicalFilePath == path, state?.document != nil { return (window, tabs, tab, pane) }
                }
            }
        }
        return nil
    }

    private func entry(containing workspace: WorkspaceController) -> Entry? {
        entries.first { $0.tabs?.tabs.contains(where: { $0 === workspace }) == true }
    }

    private func activeReader() -> Entry? {
        if let key = NSApp.keyWindow, let entry = entries.first(where: { $0.window === key }) { return entry }
        if let lastActiveTabs, let entry = entries.first(where: { $0.tabs === lastActiveTabs }) { return entry }
        return entries.last { $0.window?.isVisible == true } ?? entries.last
    }

    private func select(_ window: NSWindow, tabs: ReaderWindowTabs) {
        NSApp.activate(ignoringOtherApps: true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        lastActiveTabs = tabs
    }
}
