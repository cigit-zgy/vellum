import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Window Focus, Multi-Tab Routing & Tab Tear-Off

private struct ActiveWorkspaceKey: FocusedValueKey {
    typealias Value = WorkspaceController
}

extension FocusedValues {
    var activeWorkspace: WorkspaceController? {
        get { self[ActiveWorkspaceKey.self] }
        set { self[ActiveWorkspaceKey.self] = newValue }
    }
}

@MainActor
final class WindowRouter: ObservableObject {
    static let shared = WindowRouter()

    private struct WeakEntry {
        weak var workspace: WorkspaceController?
        weak var window: NSWindow?
    }

    private var entries: [WeakEntry] = []
    private(set) weak var lastActiveWorkspace: WorkspaceController?
    var pendingExternalURLs: [URL] = []
    var pendingDetachedStates: [ReaderState] = []
    var openNewReaderWindow: (() -> Void)?

    func dequeueInitialDetachedState() -> ReaderState? {
        guard !pendingDetachedStates.isEmpty else { return nil }
        return pendingDetachedStates.removeFirst()
    }

    func openDetachedTab(_ state: ReaderState) {
        pendingDetachedStates.append(state)
        openNewReaderWindow?()
        NSApp.activate(ignoringOtherApps: true)
    }

    func register(_ workspace: WorkspaceController) {
        prune()
        if !entries.contains(where: { $0.workspace === workspace }) {
            entries.append(WeakEntry(workspace: workspace, window: nil))
        }
        lastActiveWorkspace = workspace
        while !pendingExternalURLs.isEmpty {
            let next = pendingExternalURLs.removeFirst()
            workspace.openURL(next)
        }
    }

    func unregister(_ workspace: WorkspaceController) {
        workspace.saveAllPositionsImmediately()
        entries.removeAll { $0.workspace == nil || $0.workspace === workspace }
    }

    func markActive(_ workspace: WorkspaceController, window: NSWindow) {
        prune()
        if let idx = entries.firstIndex(where: { $0.workspace === workspace }) {
            entries[idx].window = window
        } else {
            entries.append(WeakEntry(workspace: workspace, window: window))
        }
        lastActiveWorkspace = workspace
    }

    func routeExternalURL(_ url: URL) {
        prune()
        if let target = lastActiveWorkspace ?? entries.first?.workspace {
            target.openURL(url)
            if let win = entries.first(where: { $0.workspace === target })?.window {
                win.makeKeyAndOrderFront(nil)
            }
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        pendingExternalURLs.append(url)
        openNewReaderWindow?()
        NSApp.activate(ignoringOtherApps: true)
    }

    func saveAllPositionsImmediately() {
        prune()
        for entry in entries {
            entry.workspace?.saveAllPositionsImmediately()
        }
    }

    private func prune() {
        entries.removeAll { $0.workspace == nil }
    }
}

@MainActor
final class VellumAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = true
        AppSettings.shared.applyAppTheme()
        for arg in CommandLine.arguments.dropFirst() {
            if arg.lowercased().hasSuffix(".pdf") {
                let url = URL(fileURLWithPath: arg)
                if FileManager.default.fileExists(atPath: url.path) {
                    WindowRouter.shared.routeExternalURL(url)
                }
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.pathExtension.lowercased() == "pdf" {
            WindowRouter.shared.routeExternalURL(url)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        WindowRouter.shared.saveAllPositionsImmediately()
    }
}

struct ReaderWindowRoot: View {
    @StateObject private var workspace: WorkspaceController
    @Environment(\.openWindow) private var openWindow

    init() {
        let detached = WindowRouter.shared.dequeueInitialDetachedState()
        _workspace = StateObject(wrappedValue: WorkspaceController(initialState: detached))
    }

    var body: some View {
        ContentView(workspace: workspace)
            .focusedSceneValue(\.activeWorkspace, workspace)
            .onAppear {
                WindowRouter.shared.openNewReaderWindow = { [openWindow] in
                    openWindow(id: "reader")
                }
                WindowRouter.shared.register(workspace)
            }
            .onDisappear {
                WindowRouter.shared.unregister(workspace)
            }
            .onOpenURL { url in
                if url.isFileURL && url.pathExtension.lowercased() == "pdf" {
                    WindowRouter.shared.routeExternalURL(url)
                }
            }
    }
}

@main
struct VellumApp: App {
    @NSApplicationDelegateAdaptor(VellumAppDelegate.self) private var appDelegate
    @ObservedObject private var settings = AppSettings.shared

    var body: some Scene {
        WindowGroup(id: "reader") {
            ReaderWindowRoot()
                .preferredColorScheme(settings.appTheme.colorScheme)
                .environment(\.locale, settings.effectiveLocale)
        }
        .handlesExternalEvents(matching: ["vellum-open"])
        .windowToolbarStyle(.unified)
        .commands {
            VellumCommands()
        }

        Settings {
            PreferencesView()
                .preferredColorScheme(settings.appTheme.colorScheme)
                .environment(\.locale, settings.effectiveLocale)
        }
    }
}

struct VellumCommands: Commands {
    @FocusedValue(\.activeWorkspace) private var focusedWorkspace
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.openWindow) private var openWindow

    private var workspace: WorkspaceController? {
        focusedWorkspace ?? WindowRouter.shared.lastActiveWorkspace
    }

    private var active: ReaderState? {
        workspace?.focusedState
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button(settings.t("新建标签页", "New Tab")) {
                workspace?.openNewEmptyTab()
            }
            .keyboardShortcut("t", modifiers: .command)

            Button(settings.t("新建窗口", "New Window")) {
                openWindow(id: "reader")
            }
            .keyboardShortcut("n", modifiers: .command)

            Button(settings.t("打开文件…", "Open File…")) {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [.pdf]
                panel.allowsMultipleSelection = true
                if panel.runModal() == .OK {
                    for url in panel.urls where url.pathExtension.lowercased() == "pdf" {
                        WindowRouter.shared.routeExternalURL(url)
                    }
                }
            }
            .keyboardShortcut("o", modifiers: .command)

            Divider()

            Button(settings.t("在访达中显示", "Show File in Finder")) {
                workspace?.showFileInFinder(active?.fileURL)
            }
            .disabled(active?.fileURL == nil)

            Button(settings.t("关闭当前标签页", "Close Tab")) {
                if let ws = workspace {
                    ws.closeTab(ws.activeTabID)
                }
            }
            .keyboardShortcut("w", modifiers: .command)
            .disabled(workspace == nil)

            Divider()

            Button(settings.t("保存标注至文件", "Save Annotations")) {
                active?.saveAnnotationsToPDF(silent: false)
            }
            .keyboardShortcut("s", modifiers: .command)
            .disabled(active?.document == nil)

            Button(settings.t("无感刷新（保持位置）", "Hot Reload (Keep Position)")) {
                active?.reloadCurrentDocumentPreservingPosition()
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(active?.document == nil)
        }

        CommandGroup(replacing: .undoRedo) {
            Button(settings.t("撤销", "Undo")) {
                guard let active else { return }
                if active.showPageThumbnails && active.canUndoPageEdit {
                    active.undoLastPageEdit()
                } else if active.canUndoAnnotation {
                    active.undoLastAnnotation()
                } else if active.canUndoPageEdit {
                    active.undoLastPageEdit()
                }
            }
            .keyboardShortcut("z", modifiers: .command)
            .disabled(!((active?.canUndoAnnotation ?? false) || (active?.canUndoPageEdit ?? false)))
        }

        CommandGroup(replacing: .sidebar) {
            // 1:1 Apple Preview View / Sidebar menu shortcuts (⌥⌘1 / ⌥⌘2 / ⌥⌘3 / ⌥⌘4 / ⌥⌘6)
            Button(settings.t("隐藏边栏", "Hide Sidebar")) {
                withAnimation(.easeInOut(duration: 0.18)) {
                    workspace?.activeLeftTab.showSidebar = false
                    active?.showPageThumbnails = false
                }
            }
            .keyboardShortcut("1", modifiers: [.command, .option])

            Button(settings.t("缩略图", "Thumbnails")) {
                withAnimation(.easeInOut(duration: 0.18)) {
                    active?.showPageThumbnails = false
                    workspace?.activeLeftTab.showSidebar = true
                    active?.sidebarTab = .thumbnails
                }
            }
            .keyboardShortcut("2", modifiers: [.command, .option])

            Button(settings.t("目录", "Table of Contents")) {
                withAnimation(.easeInOut(duration: 0.18)) {
                    active?.showPageThumbnails = false
                    workspace?.activeLeftTab.showSidebar = true
                    active?.sidebarTab = .outline
                }
            }
            .keyboardShortcut("3", modifiers: [.command, .option])

            Button(settings.t("高亮与笔记", "Highlights and Notes")) {
                withAnimation(.easeInOut(duration: 0.18)) {
                    active?.showPageThumbnails = false
                    workspace?.activeLeftTab.showSidebar = true
                    active?.sidebarTab = .annotations
                }
            }
            .keyboardShortcut("4", modifiers: [.command, .option])

            Button(settings.t("缩略图网格", "Contact Sheet")) {
                withAnimation(.spring(response: 0.34, dampingFraction: 0.87)) {
                    active?.togglePageThumbnails()
                }
            }
            .keyboardShortcut("6", modifiers: [.command, .option])
            .disabled(active?.document == nil)

            Divider()

            Button(
                (workspace?.isSplitViewActive ?? false)
                    ? settings.t("关闭左右分屏对比", "Close Split View")
                    : settings.t("左右分屏对比当前文档", "Split View (Compare Same PDF)")
            ) {
                workspace?.toggleSplitView()
            }
            .keyboardShortcut("\\", modifiers: .command)
            .disabled(active?.document == nil)

            Button(settings.t("在右侧分屏打开其他文档…", "Open Another PDF in Split View…")) {
                workspace?.promptOpenFileInSplitView()
            }

            Divider()

            Button(settings.t("完全全屏", "Pure Full Screen")) {
                workspace?.activeLeftTab.togglePureFullScreen()
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
            .disabled(active?.document == nil)

            Divider()

            Button(settings.t("连续滚动", "Continuous Scroll")) { active?.displayLayout = .continuous }
                .keyboardShortcut("1", modifiers: .command)
            Button(settings.t("单页模式", "Single Page")) { active?.displayLayout = .singlePage }
                .keyboardShortcut("2", modifiers: .command)
            Button(settings.t("双页对照", "Two-Page Spread")) { active?.displayLayout = .twoUp }
                .keyboardShortcut("3", modifiers: .command)

            Divider()

            Button(settings.t("循环切换护眼纸张", "Cycle Eye-Care Paper")) {
                guard let active else { return }
                let all = ReadingAppearance.allCases
                let idx = all.firstIndex(of: active.appearance) ?? 0
                active.setAppearance(all[(idx + 1) % all.count])
            }
            .keyboardShortcut("d", modifiers: [.command, .shift])

            Menu(settings.t("界面主题", "App Theme")) {
                ForEach(AppThemeMode.allCases) { mode in
                    Button {
                        settings.appTheme = mode
                    } label: {
                        if settings.appTheme == mode {
                            Label(mode.label(english: settings.isEnglish), systemImage: "checkmark")
                        } else {
                            Text(mode.label(english: settings.isEnglish))
                        }
                    }
                }
            }

            Divider()

            Button(settings.t("放大", "Zoom In")) { active?.zoomIn() }
                .keyboardShortcut("+", modifiers: .command)
            Button(settings.t("缩小", "Zoom Out")) { active?.zoomOut() }
                .keyboardShortcut("-", modifiers: .command)
            Button(settings.t("实际大小", "Actual Size")) { active?.zoomActualSize() }
                .keyboardShortcut("0", modifiers: .command)
            Button(settings.t("适应窗口", "Fit Window")) { active?.zoomToFit() }
                .keyboardShortcut("9", modifiers: .command)

            Divider()

            Button(settings.t("查找…", "Find…")) {
                active?.showSearchBar = true
            }
            .keyboardShortcut("f", modifiers: .command)
            Button(settings.t("查找下一个", "Find Next")) { active?.nextSearchHit() }
                .keyboardShortcut("g", modifiers: .command)
            Button(settings.t("查找上一个", "Find Previous")) { active?.previousSearchHit() }
                .keyboardShortcut("g", modifiers: [.command, .shift])
        }

        CommandMenu(settings.t("标注", "Annotations")) {
            Button(settings.t("区域框选标注（公式与图表）", "Area Box Annotation")) {
                active?.isAreaSelectionMode.toggle()
            }
            .keyboardShortcut("b", modifiers: [.command, .shift])
            .disabled(active?.document == nil)

            Divider()

            Button(settings.t("查看所有标注", "Show Annotations Sidebar")) {
                workspace?.activeLeftTab.showSidebar = true
                active?.sidebarTab = .annotations
            }
            .disabled(active?.document == nil)

            Button(settings.t("复制标注摘录", "Copy Annotations")) {
                active?.copyAnnotationsAsMarkdown()
            }
            .disabled(active?.annotations.isEmpty ?? true)

            Button(settings.t("导出标注笔记…", "Export Annotations…")) {
                active?.exportAnnotationsToMarkdownFile()
            }
            .disabled(active?.annotations.isEmpty ?? true)
        }

        CommandMenu(settings.t("页面", "Pages")) {
            Button(settings.t("打开或关闭页面缩略图", "Toggle Page Thumbnails")) {
                withAnimation(.spring(response: 0.34, dampingFraction: 0.87)) {
                    active?.togglePageThumbnails()
                }
            }
            .disabled(active?.document == nil)

            Divider()

            Button(settings.t("插入空白页", "Insert Blank Page")) {
                active?.insertBlankPage()
            }
            .disabled(active?.document == nil)

            Button(settings.t("追加文件…", "Append File…")) {
                active?.promptAppendPDFFile()
            }
            .disabled(active?.document == nil)

            Divider()

            Button(settings.t("顺时针旋转 90°", "Rotate Clockwise 90°")) {
                active?.rotateSelectedPages(by: 90)
            }
            .disabled(active?.document == nil)

            Button(settings.t("逆时针旋转 90°", "Rotate Counter-Clockwise 90°")) {
                active?.rotateSelectedPages(by: -90)
            }
            .disabled(active?.document == nil)

            Divider()

            Button(settings.t("复制选中页面", "Copy Selected Pages")) {
                active?.copySelectedPages()
            }
            .disabled(active?.selectedPageIndices.isEmpty ?? true)

            Button(settings.t("粘贴页面", "Paste Pages")) {
                active?.pasteCopiedPages()
            }
            .disabled(!PDFPageClipboard.shared.hasPages || active?.document == nil)

            Button(settings.t("提取选中页面…", "Extract Selected Pages…")) {
                active?.extractSelectedPages()
            }
            .disabled(active?.selectedPageIndices.isEmpty ?? true)

            Divider()

            Button(settings.t("全选所有页面", "Select All Pages")) {
                active?.selectAllThumbnails()
            }
            .disabled(!(active?.showPageThumbnails ?? false))

            Button(settings.t("删除选中页面", "Delete Selected Pages")) {
                active?.deleteSelectedPages()
            }
            .disabled((active?.selectedPageIndices.isEmpty ?? true) || ((active?.selectedPageIndices.count ?? 0) >= (active?.pageCount ?? 0)))
        }
    }
}
