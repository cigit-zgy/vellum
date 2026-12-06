import AppKit
import UniformTypeIdentifiers

@MainActor
final class WindowRouter {
    static let shared = WindowRouter()

    private struct Entry {
        weak var workspace: WorkspaceController?
        weak var window: NSWindow?
    }

    private struct WindowRequest {
        weak var tabAfter: NSWindow?
        let url: URL?
    }

    private var entries: [Entry] = []
    private var requests: [UUID: WindowRequest] = [:]
    private var pendingURLs: [URL] = []
    private(set) weak var lastActiveWorkspace: WorkspaceController?
    var openReaderScene: ((UUID) -> Void)?

    func register(_ workspace: WorkspaceController, window: NSWindow, requestID: UUID?) {
        entries.removeAll { $0.workspace == nil || $0.window == nil }
        guard !entries.contains(where: { $0.window === window }) else { return }
        entries.append(Entry(workspace: workspace, window: window))

        if let requestID, let request = requests.removeValue(forKey: requestID) {
            if let url = request.url {
                workspace.primaryState.openFile(url)
            }

            if let anchor = request.tabAfter, entries.contains(where: { $0.window === anchor }) {
                if anchor.tabGroup?.windows.contains(window) != true {
                    anchor.addTabbedWindow(window, ordered: .above)
                }
            } else if let group = window.tabGroup, group.windows.count > 1 {
                group.removeWindow(window)
            }
            select(window, workspace: workspace)
        } else if window.isKeyWindow || lastActiveWorkspace == nil {
            lastActiveWorkspace = workspace
        }

        routePendingURLs()
    }

    func unregister(_ workspace: WorkspaceController, window: NSWindow) {
        guard entries.contains(where: { $0.window === window }) else { return }
        workspace.cleanupAll()
        entries.removeAll { $0.workspace == nil || $0.window == nil || $0.window === window }
        if lastActiveWorkspace === workspace {
            lastActiveWorkspace = activeReader()?.workspace
        }
    }

    func markActive(_ workspace: WorkspaceController, window: NSWindow) {
        guard entries.contains(where: { $0.window === window }) else { return }
        lastActiveWorkspace = workspace
    }

    func openNewTab(from workspace: WorkspaceController?) {
        let window = workspace.flatMap { workspace in
            entries.first { $0.workspace === workspace }?.window
        }
        openNewTab(after: window ?? activeReader()?.window)
    }

    func openNewTab(after window: NSWindow?) {
        requestWindow(tabAfter: window, url: nil)
    }

    func openNewWindow() {
        requestWindow(tabAfter: nil, url: nil)
    }

    func closeWindow(for workspace: WorkspaceController) {
        entries.first { $0.workspace === workspace }?.window?.performClose(nil)
    }

    func promptOpenFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            routeExternalURL(url)
        }
    }

    func routeExternalURL(_ url: URL) {
        guard url.isFileURL, url.pathExtension.lowercased() == "pdf" else { return }
        pendingURLs.append(url)
        routePendingURLs()
    }

    func saveAllPositionsImmediately() {
        for entry in entries where entry.workspace !== lastActiveWorkspace {
            entry.workspace?.saveAllPositionsImmediately()
        }
        lastActiveWorkspace?.saveAllPositionsImmediately()
    }

    private func requestWindow(tabAfter window: NSWindow?, url: URL?) {
        guard let openReaderScene else { return }
        let id = UUID()
        requests[id] = WindowRequest(tabAfter: window, url: url)
        openReaderScene(id)
    }

    private func routePendingURLs() {
        // Let a pending window claim its document before handling the next open event.
        while requests.isEmpty, let url = pendingURLs.first {
            let path = url.standardizedFileURL.resolvingSymlinksInPath().path
            if let (window, workspace, pane) = reader(for: path) {
                pendingURLs.removeFirst()
                workspace.activePane = pane
                select(window, workspace: workspace)
            } else if let target = activeReader(), let window = target.window, let workspace = target.workspace {
                pendingURLs.removeFirst()
                if workspace.primaryState.document == nil {
                    workspace.primaryState.openFile(url)
                    workspace.activePane = .left
                    select(window, workspace: workspace)
                } else {
                    requestWindow(tabAfter: window, url: url)
                }
            } else if openReaderScene != nil {
                pendingURLs.removeFirst()
                requestWindow(tabAfter: nil, url: url)
            } else {
                // At launch, the initial SwiftUI window registers after the open event.
                break
            }
        }
    }

    private func reader(for path: String) -> (NSWindow, WorkspaceController, WorkspacePane)? {
        for pane in [WorkspacePane.left, .right] {
            for entry in entries {
                guard let window = entry.window, let workspace = entry.workspace else { continue }
                let state = pane == .left ? workspace.primaryState : workspace.splitState
                if state?.canonicalFilePath == path, state?.document != nil {
                    return (window, workspace, pane)
                }
            }
        }
        return nil
    }

    private func activeReader() -> Entry? {
        if let key = NSApp.keyWindow, let entry = entries.first(where: { $0.window === key }) {
            return entry
        }
        if let lastActiveWorkspace, let entry = entries.first(where: { $0.workspace === lastActiveWorkspace }) {
            if let selected = entry.window?.tabGroup?.selectedWindow,
               let selectedEntry = entries.first(where: { $0.window === selected }) {
                return selectedEntry
            }
            return entry
        }
        return entries.last { $0.window?.isVisible == true } ?? entries.last
    }

    private func select(_ window: NSWindow, workspace: WorkspaceController) {
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        if let group = window.tabGroup, group.windows.contains(window) {
            group.selectedWindow = window
        }
        window.makeKeyAndOrderFront(nil)
        lastActiveWorkspace = workspace
    }
}
