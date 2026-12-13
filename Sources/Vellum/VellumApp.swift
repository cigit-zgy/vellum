import AppKit
import SwiftUI
import VellumCore

/// Custom NSDocumentController installed before NSApplication finishes launching so macOS Dock
/// right-click Recent Documents and File → Open Recent route cleanly into WindowRouter instead of
/// failing with "no NSDocument class" on a SwiftUI WindowGroup app.
@MainActor
final class VellumDocumentController: NSDocumentController {
    private static var installedInstance: VellumDocumentController?

    @discardableResult
    static func installIfNeeded() -> VellumDocumentController {
        if let existing = installedInstance { return existing }
        let controller = VellumDocumentController()
        installedInstance = controller
        return controller
    }

    override func openDocument(
        withContentsOf url: URL,
        display displayDocument: Bool,
        completionHandler: @escaping (NSDocument?, Bool, (any Error)?) -> Void
    ) {
        if let resolved = ExternalPDFURL.normalize(url) {
            NSApp.activate(ignoringOtherApps: true)
            WindowRouter.shared.routeExternalURL(resolved)
            completionHandler(nil, false, nil)
            return
        }
        super.openDocument(withContentsOf: url, display: displayDocument, completionHandler: completionHandler)
    }

    override func reopenDocument(
        for urlOrNil: URL?,
        withContentsOf contentsURL: URL,
        display displayDocument: Bool,
        completionHandler: @escaping (NSDocument?, Bool, (any Error)?) -> Void
    ) {
        if let resolved = ExternalPDFURL.normalize(urlOrNil ?? contentsURL) {
            NSApp.activate(ignoringOtherApps: true)
            WindowRouter.shared.routeExternalURL(resolved)
            completionHandler(nil, false, nil)
            return
        }
        super.reopenDocument(
            for: urlOrNil,
            withContentsOf: contentsURL,
            display: displayDocument,
            completionHandler: completionHandler
        )
    }
}

@MainActor
final class VellumAppDelegate: NSObject, NSApplicationDelegate {
    @discardableResult
    private func routeExternalURLs(_ urls: [URL]) -> Bool {
        var routedAny = false
        for url in urls {
            if let resolved = ExternalPDFURL.normalize(url) {
                WindowRouter.shared.routeExternalURL(resolved)
                routedAny = true
            }
        }
        if routedAny {
            NSApp.activate(ignoringOtherApps: true)
        }
        return routedAny
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        _ = VellumDocumentController.installIfNeeded()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        AppSettings.shared.applyAppTheme()
        for arg in CommandLine.arguments.dropFirst() where arg.lowercased().hasSuffix(".pdf") {
            let url = URL(fileURLWithPath: arg)
            if FileManager.default.fileExists(atPath: url.path) {
                WindowRouter.shared.routeExternalURL(url)
            }
        }
        DispatchQueue.main.async {
            WindowRouter.shared.ensureWindowForPendingURLs()
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        routeExternalURLs(urls)
    }

    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        routeExternalURLs([URL(fileURLWithPath: filename)])
    }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        let ok = routeExternalURLs(filenames.map { URL(fileURLWithPath: $0) })
        sender.reply(toOpenOrPrint: ok ? .success : .failure)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { WindowRouter.shared.openNewWindow() }
        NSApp.activate(ignoringOtherApps: true)
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // windowShouldClose is not called on ⌘Q, so unsaved annotations must be resolved here.
        WindowRouter.shared.confirmCloseAll() ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        WindowRouter.shared.saveAllPositionsImmediately()
        BookmarkStore.shared.saveNow()
    }
}

struct ReaderWindowRoot: View {
    let requestID: UUID?
    @StateObject private var tabs = ReaderWindowTabs()
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ReaderWindowBody(tabs: tabs, workspace: tabs.active, requestID: requestID)
            .onAppear {
                WindowRouter.shared.openReaderScene = { [openWindow] id in
                    openWindow(id: "reader", value: id)
                }
            }
            .onOpenURL { url in
                if let resolved = ExternalPDFURL.normalize(url) {
                    NSApp.activate(ignoringOtherApps: true)
                    WindowRouter.shared.routeExternalURL(resolved)
                }
            }
    }
}

private struct ReaderWindowBody: View {
    @ObservedObject var tabs: ReaderWindowTabs
    @ObservedObject var workspace: WorkspaceController
    let requestID: UUID?
    @StateObject private var splitDrag = TabSplitDragController()

    var body: some View {
        // Keep every tab in this window persistently mounted in stable creation order so switching
        // tabs never tears down or re-restores PDFView (100% stationary, zero jump / zero flicker).
        let mountedTabs = tabs.tabs.sorted { $0.mountOrder < $1.mountOrder }
        ZStack(alignment: .top) {
            ForEach(mountedTabs, id: \.tabID) { tab in
                let isActiveTab = (tab === tabs.active)
                ContentView(workspace: tab, isActiveTab: isActiveTab)
                    .opacity(isActiveTab ? 1 : 0)
                    .allowsHitTesting(isActiveTab)
                    .accessibilityHidden(!isActiveTab)
                    .zIndex(isActiveTab ? 1 : 0)
            }

            if splitDrag.isActive {
                TabSplitDropOverlay(workspace: workspace, splitDrag: splitDrag)
                    .zIndex(60)
            }

            if !workspace.isPureFullScreen {
                ZStack {
                    VellumTopBarSurface()
                    ReaderTopBar(tabs: tabs, workspace: workspace, splitDrag: splitDrag)
                }
                .frame(maxWidth: .infinity)
                .frame(height: ReaderTopBar.height)
                .offset(y: workspace.isTopChromeHidden ? -ReaderTopBar.height : 0)
                .opacity(workspace.isTopChromeHidden ? 0 : 1)
                .allowsHitTesting(!workspace.isTopChromeHidden)
                .animation(ContentView.topChromeSlideCurve, value: workspace.isTopChromeHidden)
                .zIndex(50)
            }
        }
        .coordinateSpace(name: ReaderWindowCoords.space)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { splitDrag.windowSize = $0 }
        .frame(minWidth: 780, minHeight: 540)
        .ignoresSafeArea(.container, edges: .top)
        .background(PureFullScreenBridge(tabs: tabs, workspace: workspace, windowRequestID: requestID))
        .focusedSceneObject(workspace)
    }
}

@main
struct VellumApp: App {
    @NSApplicationDelegateAdaptor(VellumAppDelegate.self) private var appDelegate
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.openWindow) private var openWindow

    init() {
        _ = VellumDocumentController.installIfNeeded()
    }

    var body: some Scene {
        // Bind openWindow at the App scene level so cold-launching Vellum via Dock Recent Documents
        // or Finder "Open With" can immediately open a reader window even before any view appears.
        let _ = WindowRouter.shared.bindOpenWindow(openWindow)

        WindowGroup(id: "reader", for: UUID.self) { $requestID in
            ReaderWindowRoot(requestID: requestID)
                .preferredColorScheme(settings.appTheme.colorScheme)
                .environment(\.locale, settings.effectiveLocale)
        }
        .handlesExternalEvents(matching: ["vellum-open"])
        .windowStyle(.hiddenTitleBar)
        .commands { VellumCommands() }

        Settings {
            PreferencesView()
                .preferredColorScheme(settings.appTheme.colorScheme)
                .environment(\.locale, settings.effectiveLocale)
        }
    }
}

struct VellumCommands: Commands {
    @FocusedObject private var focusedWorkspace: WorkspaceController?
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var clipboard = PDFPageClipboard.shared

    private var workspace: WorkspaceController? { focusedWorkspace ?? WindowRouter.shared.lastActiveWorkspace }
    private var active: ReaderState? { workspace?.focusedState }
    private var hasDocument: Bool { active?.document != nil }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button(settings.t("新建标签页", "New Tab")) { WindowRouter.shared.openNewTab(from: workspace) }
                .keyboardShortcut("t", modifiers: .command)
            Button(settings.t("新建窗口", "New Window")) { WindowRouter.shared.openNewWindow() }
                .keyboardShortcut("n", modifiers: .command)
            Button(settings.t("打开文件…", "Open File…")) { WindowRouter.shared.promptOpenFiles() }
                .keyboardShortcut("o", modifiers: .command)

            Menu(settings.t("打开最近使用的文件", "Open Recent")) {
                let recents = NSDocumentController.shared.recentDocumentURLs
                if recents.isEmpty {
                    Text(settings.t("暂无最近打开的文件", "No Recent Documents"))
                } else {
                    ForEach(recents, id: \.self) { recentURL in
                        Button(recentURL.lastPathComponent) {
                            NSApp.activate(ignoringOtherApps: true)
                            WindowRouter.shared.routeExternalURL(recentURL)
                        }
                    }
                    Divider()
                    Button(settings.t("清除菜单", "Clear Menu")) {
                        NSDocumentController.shared.clearRecentDocuments(nil)
                    }
                }
            }

            Divider()

            Button(settings.t("在访达中显示", "Show File in Finder")) { workspace?.showFileInFinder(active?.fileURL) }
                .disabled(active?.fileURL == nil)

            Button(settings.t("关闭当前标签页", "Close Tab")) {
                guard WindowRouter.shared.isReaderWindow(NSApp.keyWindow), let workspace else {
                    NSApp.keyWindow?.performClose(nil)
                    return
                }
                WindowRouter.shared.closeTab(workspace)
            }
            .keyboardShortcut("w", modifiers: .command)
            .disabled(workspace == nil)

            Divider()

            Button(settings.t("保存标注至文件", "Save Annotations")) { active?.saveAnnotationsToPDF(silent: false) }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(!hasDocument)
            Button(settings.t("无感刷新（保持位置）", "Hot Reload (Keep Position)")) {
                active?.reloadCurrentDocumentPreservingPosition(fromExternalWatcher: false)
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(!hasDocument)

            Divider()

            Button(settings.t("导出…", "Export…")) { active?.exportDocument() }.disabled(!hasDocument)
            Button(settings.t("导出为 PDF…", "Export as PDF…")) { active?.exportAsPDF() }.disabled(!hasDocument)
        }

        CommandGroup(replacing: .printItem) {
            Button(settings.t("打印…", "Print…")) {
                if let workspace { WindowRouter.shared.printDocument(in: workspace) }
            }
            .keyboardShortcut("p", modifiers: .command)
            .disabled(active?.canPrint != true)
        }

        CommandGroup(replacing: .undoRedo) {
            Button(settings.t("撤销", "Undo")) {
                if NSApp.keyWindow?.firstResponder is NSTextView {
                    NSApp.sendAction(Selector(("undo:")), to: nil, from: nil)
                } else {
                    active?.undoLastEdit()
                }
            }
            .keyboardShortcut("z", modifiers: .command)

            Button(settings.t("重做", "Redo")) {
                NSApp.sendAction(Selector(("redo:")), to: nil, from: nil)
            }
            .keyboardShortcut("z", modifiers: [.command, .shift])
        }

        CommandGroup(replacing: .sidebar) {
            Button(settings.t("隐藏边栏", "Hide Sidebar")) {
                withAnimation(.easeInOut(duration: 0.18)) { workspace?.setSidebarMode(visible: false) }
            }
            .keyboardShortcut("1", modifiers: [.command, .option])

            ForEach(Array([
                (SidebarTab.thumbnails, KeyEquivalent("2")),
                (.outline, KeyEquivalent("3")),
                (.annotations, KeyEquivalent("4")),
                (.bookmarks, KeyEquivalent("5"))
            ].enumerated()), id: \.offset) { _, entry in
                Button(entry.0.label(english: settings.isEnglish)) {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        workspace?.setSidebarMode(visible: true, tab: entry.0)
                    }
                }
                .keyboardShortcut(entry.1, modifiers: [.command, .option])
            }

            Button(settings.t("缩图清单", "Contact Sheet")) { workspace?.toggleContactSheet() }
                .keyboardShortcut("6", modifiers: [.command, .option])
                .disabled(!hasDocument)

            Divider()

            Button(
                (workspace?.isSplitViewActive ?? false)
                    ? settings.t("关闭分屏", "Close Split View")
                    : settings.t("在分屏视图中对比 PDF", "Compare PDF in Split View")
            ) { workspace?.toggleSplitView() }
                .keyboardShortcut("\\", modifiers: .command)
                .disabled(!hasDocument)

            Button(settings.t("在分屏视图中打开 PDF…", "Open PDF in Split View…")) {
                workspace?.promptOpenFileInSplitView()
            }

            Divider()

            Button(settings.t("完全全屏", "Pure Full Screen")) { workspace?.togglePureFullScreen() }
                .keyboardShortcut("f", modifiers: [.command, .control])
                .disabled(!hasDocument)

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
                    Button { settings.appTheme = mode } label: {
                        if settings.appTheme == mode {
                            Label(mode.label(english: settings.isEnglish), systemImage: "checkmark")
                        } else {
                            Text(mode.label(english: settings.isEnglish))
                        }
                    }
                }
            }

            Divider()

            Button(settings.t("放大", "Zoom In")) { active?.zoomIn() }.keyboardShortcut("+", modifiers: .command)
            Button(settings.t("缩小", "Zoom Out")) { active?.zoomOut() }.keyboardShortcut("-", modifiers: .command)
            Button(settings.t("实际大小", "Actual Size")) { active?.zoomActualSize() }.keyboardShortcut("0", modifiers: .command)
            Button(settings.t("适应窗口", "Fit Window")) { active?.zoomToFit() }.keyboardShortcut("9", modifiers: .command)

            Divider()

            Button(settings.t("查找…", "Find…")) {
                active?.showSearchBar = true
                active?.searchFocusToken += 1
            }
            .keyboardShortcut("f", modifiers: .command)
            Button(settings.t("查找下一个", "Find Next")) { active?.nextSearchHit() }.keyboardShortcut("g", modifiers: .command)
            Button(settings.t("查找上一个", "Find Previous")) { active?.previousSearchHit() }
                .keyboardShortcut("g", modifiers: [.command, .shift])
        }

        CommandMenu(settings.t("标注", "Annotations")) {
            Button(settings.t("连续高亮模式", "Continuous Highlight Mode")) { active?.toggleContinuousMarkup(.highlight) }
                .keyboardShortcut("h", modifiers: [.command, .shift]).disabled(!hasDocument)
            Button(settings.t("连续下划线模式", "Continuous Underline Mode")) { active?.toggleContinuousMarkup(.underline) }
                .keyboardShortcut("u", modifiers: [.command, .shift]).disabled(!hasDocument)
            Button(settings.t("连续删除线模式", "Continuous Strikethrough Mode")) { active?.toggleContinuousMarkup(.strikeOut) }
                .keyboardShortcut("k", modifiers: [.command, .shift]).disabled(!hasDocument)
            Button(settings.t("区域框选标注（公式与图表）", "Area Box Annotation")) { active?.toggleAreaSelectionMode() }
                .keyboardShortcut("b", modifiers: [.command, .shift]).disabled(!hasDocument)

            Divider()

            Button(settings.t("查看所有标注", "Show Annotations Sidebar")) {
                workspace?.setSidebarMode(visible: true, tab: .annotations)
            }
            .disabled(!hasDocument)
            Button(settings.t("复制标注摘录", "Copy Annotations")) { active?.copyAnnotationsAsMarkdown() }
                .disabled(active?.annotations.isEmpty ?? true)
            Button(settings.t("导出标注笔记…", "Export Annotations…")) { active?.exportAnnotationsToMarkdownFile() }
                .disabled(active?.annotations.isEmpty ?? true)
        }

        CommandMenu(settings.t("页面", "Pages")) {
            let rotateDisabled = !hasDocument || ((active?.showPageThumbnails ?? false) && (active?.selectedPageIndices.isEmpty ?? true))

            Button(settings.t("缩图清单", "Contact Sheet")) { workspace?.toggleContactSheet() }.disabled(!hasDocument)
            Divider()
            Button(settings.t("插入空白页", "Insert Blank Page")) { active?.insertBlankPage() }.disabled(!hasDocument)
            Button(settings.t("追加文件…", "Append File…")) { active?.promptAppendPDFFile() }.disabled(!hasDocument)
            Divider()
            Button(settings.t("顺时针旋转 90°", "Rotate Clockwise 90°")) { active?.rotateSelectedPages(by: 90) }
                .disabled(rotateDisabled)
            Button(settings.t("逆时针旋转 90°", "Rotate Counterclockwise 90°")) { active?.rotateSelectedPages(by: -90) }
                .disabled(rotateDisabled)
            Divider()
            Button(settings.t("复制选中页面", "Copy Selected Pages")) { active?.copySelectedPages() }.disabled(!hasDocument)
            Button(settings.t("粘贴页面", "Paste Pages")) { active?.pasteCopiedPages() }
                .disabled(!clipboard.hasPages || !hasDocument)
            Button(settings.t("提取选中页面…", "Extract Selected Pages…")) { active?.extractSelectedPages() }.disabled(!hasDocument)
            Divider()
            Button(settings.t("全选所有页面", "Select All Pages")) { active?.selectAllThumbnails() }
                .disabled(!(active?.showPageThumbnails ?? false))
            Button(settings.t("删除选中页面", "Delete Selected Pages")) { active?.deleteSelectedPages() }
                .disabled(!hasDocument || ((active?.pageCount ?? 0) <= 1))
        }
    }
}
