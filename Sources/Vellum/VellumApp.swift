import VellumCore
import AppKit
import SwiftUI

@MainActor
final class VellumAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        AppSettings.shared.applyAppTheme()
        for arg in CommandLine.arguments.dropFirst() {
            if arg.lowercased().hasPrefix("vellum://"), let deepURL = URL(string: arg) {
                WindowRouter.shared.routeExternalURL(deepURL)
            } else {
                let url = URL(fileURLWithPath: arg)
                if FileManager.default.fileExists(atPath: url.path),
                   let validated = try? VellumFileSafety.validateDocumentURL(url) {
                    WindowRouter.shared.routeExternalURL(validated.url)
                }
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if url.scheme?.lowercased() == "vellum" {
                WindowRouter.shared.routeExternalURL(url)
            } else if let validated = try? VellumFileSafety.validateDocumentURL(url) {
                WindowRouter.shared.routeExternalURL(validated.url)
            }
        }
    }

    @objc func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        guard let validated = try? VellumFileSafety.validateDocumentURL(URL(fileURLWithPath: filename)) else {
            return false
        }
        WindowRouter.shared.routeExternalURL(validated.url)
        return true
    }

    @objc func application(_ sender: NSApplication, openFiles filenames: [String]) {
        var openedAny = false
        for filename in filenames {
            if let validated = try? VellumFileSafety.validateDocumentURL(URL(fileURLWithPath: filename)) {
                WindowRouter.shared.routeExternalURL(validated.url)
                openedAny = true
            }
        }
        sender.reply(toOpenOrPrint: openedAny ? .success : .failure)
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
                if url.scheme?.lowercased() == "vellum" || VellumDocumentKind.from(url: url) != nil {
                    WindowRouter.shared.routeExternalURL(url)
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
        // Unified full-width Liquid Glass top bar floats above both columns and smoothly glides away
        // when scrolling downward through a PDF (zero PDFView/Sidebar relayout jitter).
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

    var body: some Scene {
        WindowGroup(id: "reader", for: UUID.self) { $requestID in
            ReaderWindowRoot(requestID: requestID)
                .preferredColorScheme(settings.appTheme.colorScheme)
                .environment(\.locale, settings.effectiveLocale)
        }
        .handlesExternalEvents(matching: [])
        .windowStyle(.hiddenTitleBar)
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
    @FocusedObject private var focusedWorkspace: WorkspaceController?
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var clipboard = PDFPageClipboard.shared
    private var workspace: WorkspaceController? {
        focusedWorkspace ?? WindowRouter.shared.lastActiveWorkspace
    }

    private var active: ReaderState? {
        workspace?.focusedState
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button(settings.t("新建标签页", "New Tab")) {
                WindowRouter.shared.openNewTab(from: workspace)
            }
            .keyboardShortcut("t", modifiers: .command)

            Button(settings.t("新建窗口", "New Window")) {
                WindowRouter.shared.openNewWindow()
            }
            .keyboardShortcut("n", modifiers: .command)

            Button(settings.t("打开文件…", "Open File…")) {
                WindowRouter.shared.promptOpenFiles()
            }
            .keyboardShortcut("o", modifiers: .command)

            Divider()

            Button(settings.t("在访达中显示", "Show File in Finder")) {
                workspace?.showFileInFinder(active?.fileURL)
            }
            .disabled(active?.fileURL == nil)

            Button(settings.t("关闭当前标签页", "Close Tab")) {
                // Settings and other non-reader windows keep their native ⌘W behavior.
                guard WindowRouter.shared.isReaderWindow(NSApp.keyWindow), let workspace else {
                    NSApp.keyWindow?.performClose(nil)
                    return
                }
                WindowRouter.shared.closeTab(workspace)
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
                active?.reloadCurrentDocumentPreservingPosition(fromExternalWatcher: false)
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(active?.document == nil)

            Divider()

            Button(settings.t("导出…", "Export…")) {
                active?.exportDocument()
            }
            .disabled(active?.document == nil)

            Button(settings.t("导出为 PDF…", "Export as PDF…")) {
                active?.exportAsPDF()
            }
            .disabled(active?.document == nil)

            Divider()

            Button(settings.t("投稿前预检与匿名导出…", "Pre-Submission Preflight & Anonymize…")) {
                workspace?.showPreflightSheet = true
            }
            .keyboardShortcut("i", modifiers: [.command, .shift])
            .disabled(active?.document == nil)
        }

        CommandGroup(replacing: .printItem) {
            Button(settings.t("打印…", "Print…")) {
                if let workspace {
                    WindowRouter.shared.printDocument(in: workspace)
                }
            }
            .keyboardShortcut("p", modifiers: .command)
            .disabled(active?.canPrint != true)
        }

        CommandGroup(replacing: .undoRedo) {
            Button(settings.t("撤销", "Undo")) {
                // Text fields (find bar, note editor) keep their own text undo.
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
            // Same order and wording as the sidebar button menu.
            Button(settings.t("隐藏边栏", "Hide Sidebar")) {
                withAnimation(.easeInOut(duration: 0.18)) {
                    workspace?.setSidebarMode(visible: false)
                }
            }
            .keyboardShortcut("1", modifiers: [.command, .option])

            Button(settings.t("缩略图", "Thumbnails")) {
                withAnimation(.easeInOut(duration: 0.18)) {
                    workspace?.setSidebarMode(visible: true, tab: .thumbnails)
                }
            }
            .keyboardShortcut("2", modifiers: [.command, .option])

            Button(settings.t("目录", "Table of Contents")) {
                withAnimation(.easeInOut(duration: 0.18)) {
                    workspace?.setSidebarMode(visible: true, tab: .outline)
                }
            }
            .keyboardShortcut("3", modifiers: [.command, .option])

            Button(settings.t("高亮标记和备注", "Highlights and Notes")) {
                withAnimation(.easeInOut(duration: 0.18)) {
                    workspace?.setSidebarMode(visible: true, tab: .annotations)
                }
            }
            .keyboardShortcut("4", modifiers: [.command, .option])

            Button(settings.t("书签", "Bookmarks")) {
                withAnimation(.easeInOut(duration: 0.18)) {
                    workspace?.setSidebarMode(visible: true, tab: .bookmarks)
                }
            }
            .keyboardShortcut("5", modifiers: [.command, .option])

            Button(settings.t("缩图清单", "Contact Sheet")) {
                workspace?.toggleContactSheet()
            }
            .keyboardShortcut("6", modifiers: [.command, .option])
            .disabled(active?.document == nil)

            Button(settings.t("科研索引（图表 / 缩略语 / 引文反查）", "Research Index (Figs, Glossary & Backlinks)")) {
                withAnimation(.easeInOut(duration: 0.18)) {
                    workspace?.setSidebarMode(visible: true, tab: .research)
                }
            }
            .keyboardShortcut("7", modifiers: [.command, .option])
            .disabled(active?.document == nil)

            Divider()

            Button(
                (workspace?.isSplitViewActive ?? false)
                    ? settings.t("关闭分屏", "Close Split View")
                    : settings.t("在分屏视图中对比 PDF", "Compare PDF in Split View")
            ) {
                workspace?.toggleSplitView()
            }
            .keyboardShortcut("\\", modifiers: .command)
            .disabled(active?.document == nil)

            Button(settings.t("在分屏视图中打开 PDF…", "Open PDF in Split View…")) {
                workspace?.promptOpenFileInSplitView()
            }

            Button(
                (workspace?.isVisualDiffEnabled ?? false)
                    ? settings.t("关闭分屏视觉 Diff 对比", "Disable Split Visual Diff")
                    : settings.t("开启分屏视觉 Diff 对比", "Enable Split Visual Diff")
            ) {
                workspace?.toggleVisualDiff()
            }
            .keyboardShortcut("d", modifiers: [.command, .option])
            .disabled(active?.document == nil)

            Divider()

            Button(settings.t("返回跳转前位置", "Navigate Back")) {
                active?.navigateBack()
            }
            .keyboardShortcut("[", modifiers: .command)
            .disabled(!(active?.canGoBack ?? false))

            Button(settings.t("前进至下一位置", "Navigate Forward")) {
                active?.navigateForward()
            }
            .keyboardShortcut("]", modifiers: .command)
            .disabled(!(active?.canGoForward ?? false))

            Button(settings.t("快捷命令面板…", "Quick Command Palette…")) {
                workspace?.showCommandPalette.toggle()
            }
            .keyboardShortcut("k", modifiers: .command)
            .disabled(workspace == nil)

            Divider()

            Button(settings.t("完全全屏", "Pure Full Screen")) {
                workspace?.togglePureFullScreen()
            }
            .keyboardShortcut("f", modifiers: [.command, .control])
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
                active?.searchFocusToken += 1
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
                workspace?.setSidebarMode(visible: true, tab: .annotations)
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
            Button(settings.t("缩图清单", "Contact Sheet")) {
                workspace?.toggleContactSheet()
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
            .disabled(active?.document == nil || ((active?.showPageThumbnails ?? false) && (active?.selectedPageIndices.isEmpty ?? true)))

            Button(settings.t("逆时针旋转 90°", "Rotate Counterclockwise 90°")) {
                active?.rotateSelectedPages(by: -90)
            }
            .disabled(active?.document == nil || ((active?.showPageThumbnails ?? false) && (active?.selectedPageIndices.isEmpty ?? true)))

            Divider()

            Button(settings.t("复制选中页面", "Copy Selected Pages")) {
                active?.copySelectedPages()
            }
            .disabled(active?.document == nil)

            Button(settings.t("粘贴页面", "Paste Pages")) {
                active?.pasteCopiedPages()
            }
            .disabled(!clipboard.hasPages || active?.document == nil)

            Button(settings.t("提取选中页面…", "Extract Selected Pages…")) {
                active?.extractSelectedPages()
            }
            .disabled(active?.document == nil)

            Divider()

            Button(settings.t("全选所有页面", "Select All Pages")) {
                active?.selectAllThumbnails()
            }
            .disabled(!(active?.showPageThumbnails ?? false))

            Button(settings.t("删除选中页面", "Delete Selected Pages")) {
                active?.deleteSelectedPages()
            }
            .disabled((active?.document == nil) || ((active?.pageCount ?? 0) <= 1))
        }
    }
}
