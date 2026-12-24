import AppKit
import Combine
import UniformTypeIdentifiers
import VellumCore

enum VellumSupportedContentTypes {
    static let psdTypes: [UTType] = {
        let candidates: [UTType?] = [
            UTType("com.adobe.photoshop-image"),
            UTType(filenameExtension: "psd"),
            UTType(tag: "psd", tagClass: .filenameExtension, conformingTo: .compositeContent),
            UTType(tag: "psd", tagClass: .filenameExtension, conformingTo: .image),
            UTType(tag: "psd", tagClass: .filenameExtension, conformingTo: .data),
        ]
        var seen: Set<String> = []
        return candidates.compactMap { $0 }.filter { seen.insert($0.identifier).inserted }
    }()

    static let all: [UTType] = [.pdf] + psdTypes + [.svg, .tiff, .png, .jpeg, .webP]
}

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
        tabs.insert(tab, at: min(max(0, index ?? tabs.count), tabs.count))
        select(tab)
    }

    func landingIndex(of tab: WorkspaceController, forSlot slot: Int) -> Int? {
        guard let source = tabs.firstIndex(where: { $0 === tab }) else { return nil }
        let landing = source < slot ? slot - 1 : slot
        return landing == source ? nil : landing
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
    func mergeTabsForSplitView(dragged: WorkspaceController, into partner: WorkspaceController, placingDraggedOn side: WorkspacePane) -> Bool {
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

    func exitSplitView(_ tab: WorkspaceController) {
        guard tab.isSplitViewActive, let idx = tabs.firstIndex(where: { $0 === tab }) else { return }
        let wasFocusedOnRight = tab.activePane == .right
        guard tab.hasDistinctComparison else {
            tab.closePane(wasFocusedOnRight ? .left : .right)
            return
        }
        guard let rightState = tab.detachSplitStatePreservingViewports() else { return }
        let detachedTab = WorkspaceController(primaryState: rightState)
        detachedTab.showSidebar = tab.showSidebar
        detachedTab.sidebarWidth = tab.sidebarWidth
        tabs.insert(detachedTab, at: idx + 1)
        select(wasFocusedOnRight ? detachedTab : tab)
    }

    func adoptDetachedTab(_ tab: WorkspaceController) { active.cleanupAll(); tabs = [tab]; active = tab }

    func confirmClose() -> Bool {
        for tab in [active] + tabs.filter({ $0 !== active }) {
            guard tab.confirmClose() else { select(tab); return false }
        }
        return true
    }
}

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
        if entries.contains(where: { $0.window === window }) { lastActiveTabs = tabs }
    }

    func openNewTab(from workspace: WorkspaceController?) {
        if let tabs = workspace.flatMap({ entry(containing: $0)?.tabs }) ?? activeReader()?.tabs {
            tabs.insert(WorkspaceController())
        } else {
            openNewWindow()
        }
    }

    func openNewWindow() { requestWindow(.empty) }

    func exitSplitView(_ workspace: WorkspaceController) {
        entry(containing: workspace)?.tabs?.exitSplitView(workspace)
    }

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
        panel.allowedContentTypes = VellumSupportedContentTypes.all
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        if let workspace, let entry = entry(containing: workspace), let tabs = entry.tabs, let window = entry.window {
            tabs.select(workspace)
            select(window, tabs: tabs)
        }
        if panel.runModal() == .OK { for url in panel.urls { routeExternalURL(url) } }
    }

    func routeExternalURL(_ url: URL) {
        if url.scheme?.lowercased() == "vellum" { routeDeepLink(url); return }
        guard let validated = try? VellumFileSafety.validateDocumentURL(url) else { return }
        pendingURLs.append(validated.url)
        routePendingURLs()
    }

    private func dispatchToLoadedReader(for fileURL: URL, action: @escaping (ReaderState) -> Void) {
        routeExternalURL(fileURL)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self else { return }
            let path = fileURL.standardizedFileURL.resolvingSymlinksInPath().path
            if let (_, _, workspace, pane) = self.reader(for: path) {
                action(pane == .right ? (workspace.splitState ?? workspace.primaryState) : workspace.primaryState)
            }
        }
    }

    func routeDeepLink(_ url: URL) {
        guard let deepLink = try? ForwardSyncRouter.parse(url: url) else { return }
        switch deepLink {
        case let .sync(fileURL, page, line, _):
            dispatchToLoadedReader(for: fileURL) { $0.applyForwardSync(page: page, line: line) }
        case let .open(fileURL, _, page):
            if let page { dispatchToLoadedReader(for: fileURL) { $0.jumpToPage(page) } }
            else { routeExternalURL(fileURL) }
        }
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
        if let window = window(for: workspace) { workspace.focusedState.printDocument(in: window) }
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
        if let key = NSApp.keyWindow, let entry = entries.first(where: { $0.window === key }) { return entry }
        if let lastActiveTabs, let entry = entries.first(where: { $0.tabs === lastActiveTabs }) { return entry }
        return entries.last { $0.window?.isVisible == true } ?? entries.last
    }

    private func select(_ window: NSWindow, tabs: ReaderWindowTabs) {
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        lastActiveTabs = tabs
    }
}
