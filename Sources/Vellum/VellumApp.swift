import AppKit
import SwiftUI
import VellumCore

@MainActor
final class VellumAppDelegate: NSObject, NSApplicationDelegate {
    @discardableResult
    private func routeValidatedExternalURL(_ url: URL) -> Bool {
        if url.scheme?.lowercased() == "vellum" {
            WindowRouter.shared.routeExternalURL(url)
            return true
        }
        guard let validated = try? VellumFileSafety.validateDocumentURL(url) else { return false }
        WindowRouter.shared.routeExternalURL(validated.url)
        return true
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        AppSettings.shared.applyAppTheme()
        for arg in CommandLine.arguments.dropFirst() {
            if arg.lowercased().hasPrefix("vellum://"), let deepURL = URL(string: arg) {
                routeValidatedExternalURL(deepURL)
            } else if FileManager.default.fileExists(atPath: arg) {
                routeValidatedExternalURL(URL(fileURLWithPath: arg))
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { routeValidatedExternalURL(url) }
    }

    @objc func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        routeValidatedExternalURL(URL(fileURLWithPath: filename))
    }

    @objc func application(_ sender: NSApplication, openFiles filenames: [String]) {
        let openedAny = filenames.reduce(false) { routeValidatedExternalURL(URL(fileURLWithPath: $1)) || $0 }
        sender.reply(toOpenOrPrint: openedAny ? .success : .failure)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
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
                WindowRouter.shared.openReaderScene = { [openWindow] id in openWindow(id: "reader", value: id) }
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
                TabSplitDropOverlay(workspace: workspace, splitDrag: splitDrag).zIndex(60)
            }

            if !workspace.isPureFullScreen {
                ZStack {
                    VellumTopBarSurface()
                    ReaderTopBar(tabs: tabs, workspace: workspace, splitDrag: splitDrag)
                }
                .frame(maxWidth: .infinity).frame(height: ReaderTopBar.height)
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
        .focusedSceneObject(tabs)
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
    @FocusedObject private var focusedTabs: ReaderWindowTabs?
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var clipboard = PDFPageClipboard.shared

    private var workspace: WorkspaceController? { focusedWorkspace ?? WindowRouter.shared.lastActiveWorkspace }
    private var active: ReaderState? { workspace?.focusedState }
    private var noDoc: Bool { active?.document == nil }

    private static let sidebarTabShortcuts: [(key: KeyEquivalent, tab: SidebarTab, zh: String, en: String, needsDoc: Bool)] = [
        ("2", .thumbnails, "缩略图", "Thumbnails", false),
        ("3", .outline, "目录", "Table of Contents", false),
        ("4", .annotations, "高亮标记和备注", "Highlights and Notes", false),
        ("5", .bookmarks, "书签", "Bookmarks", false),
        ("7", .research, "科研索引（图表 / 缩略语 / 引文反查）", "Research Index (Figs, Glossary & Backlinks)", true),
    ]

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            cmd("新建标签页", "New Tab", key: "t") { WindowRouter.shared.openNewTab(from: workspace) }
            cmd("新建窗口", "New Window", key: "n") { WindowRouter.shared.openNewWindow() }
            cmd("打开文件…", "Open File…", key: "o") { WindowRouter.shared.promptOpenFiles() }
            Divider()
            cmd("在访达中显示", "Show File in Finder", disabled: active?.fileURL == nil) { workspace?.showFileInFinder(active?.fileURL) }
            cmd("关闭当前标签页", "Close Tab", key: "w", disabled: workspace == nil) {
                guard WindowRouter.shared.isReaderWindow(NSApp.keyWindow), let workspace else {
                    NSApp.keyWindow?.performClose(nil)
                    return
                }
                WindowRouter.shared.closeTab(workspace)
            }
            Divider()
            cmd("保存标注至文件", "Save Annotations", key: "s", disabled: noDoc) { active?.saveAnnotationsToPDF(silent: false) }
            cmd("无感刷新（保持位置）", "Hot Reload (Keep Position)", key: "r", disabled: active?.hasLoadedContent != true) {
                active?.reloadCurrentDocumentPreservingPosition(fromExternalWatcher: false)
            }
            Divider()
            cmd("导出…", "Export…", disabled: noDoc) { active?.exportDocument() }
            cmd("压缩与归档打包…", "Compress & Package Archive…", key: "c", mods: [.command, .option], disabled: workspace == nil) {
                workspace?.showCompressionSheet = true
            }
            Divider()
            cmd("投稿前预检与匿名导出…", "Pre-Submission Preflight & Anonymize…", key: "i", mods: [.command, .shift], disabled: noDoc) {
                workspace?.showPreflightSheet = true
            }
        }

        CommandGroup(replacing: .printItem) {
            cmd("打印…", "Print…", key: "p", disabled: active?.canPrint != true) {
                if let workspace { WindowRouter.shared.printDocument(in: workspace) }
            }
        }

        CommandGroup(replacing: .undoRedo) {
            cmd("撤销", "Undo", key: "z") {
                if NSApp.keyWindow?.firstResponder is NSTextView {
                    NSApp.sendAction(Selector(("undo:")), to: nil, from: nil)
                } else {
                    active?.undoLastEdit()
                }
            }
            cmd("重做", "Redo", key: "z", mods: [.command, .shift]) {
                NSApp.sendAction(Selector(("redo:")), to: nil, from: nil)
            }
        }

        CommandGroup(replacing: .sidebar) {
            cmd("隐藏边栏", "Hide Sidebar", key: "1", mods: [.command, .option]) {
                withAnimation(.easeInOut(duration: 0.18)) { workspace?.setSidebarMode(visible: false) }
            }
            ForEach(0..<4, id: \.self) { idx in sidebarTabButton(Self.sidebarTabShortcuts[idx]) }
            cmd("缩图清单", "Contact Sheet", key: "6", mods: [.command, .option], disabled: noDoc) { workspace?.toggleContactSheet() }
            sidebarTabButton(Self.sidebarTabShortcuts[4])

            Divider()
            if workspace?.isSplitViewActive == true {
                cmd("退出分屏", "Exit Split View", key: "\\") { workspace?.toggleSplitView() }
            } else {
                cmd("并排打开同一份 PDF", "Open Same PDF Side by Side", key: "\\", disabled: noDoc) {
                    workspace?.toggleSplitView()
                }
                cmd("在右侧打开文件…", "Open File on Right…", disabled: workspace?.primaryState.hasLoadedContent != true) {
                    workspace?.promptOpenFileOnRight()
                }
            }
            cmd(
                (workspace?.isVisualDiffEnabled ?? false) ? "关闭像素差异" : "显示像素差异",
                (workspace?.isVisualDiffEnabled ?? false) ? "Hide Visual Diff" : "Show Visual Diff",
                key: "d", mods: [.command, .option], disabled: workspace?.canShowVisualDiff != true
            ) { workspace?.toggleVisualDiff() }

            Divider()
            cmd("返回跳转前位置", "Navigate Back", key: "[", disabled: !(active?.canGoBack ?? false)) { active?.navigateBack() }
            cmd("前进至下一位置", "Navigate Forward", key: "]", disabled: !(active?.canGoForward ?? false)) { active?.navigateForward() }
            cmd("快捷命令面板…", "Quick Command Palette…", key: "k", disabled: workspace == nil) { workspace?.showCommandPalette.toggle() }

            Divider()
            cmd("完全全屏", "Pure Full Screen", key: "f", mods: [.command, .control], disabled: noDoc) { workspace?.togglePureFullScreen() }

            Divider()
            cmd("连续滚动", "Continuous Scroll", key: "1") { active?.displayLayout = .continuous }
            cmd("单页模式", "Single Page", key: "2") { active?.displayLayout = .singlePage }
            cmd("双页对照", "Two-Page Spread", key: "3") { active?.displayLayout = .twoUp }

            Divider()
            cmd("循环切换护眼纸张", "Cycle Eye-Care Paper", key: "d", mods: [.command, .shift]) {
                guard let active else { return }
                let all = ReadingAppearance.allCases
                active.setAppearance(all[((all.firstIndex(of: active.appearance) ?? 0) + 1) % all.count])
            }
            Menu(settings.t("界面主题", "App Theme")) {
                ForEach(AppThemeMode.allCases) { mode in
                    Button { settings.appTheme = mode } label: {
                        if settings.appTheme == mode { Label(mode.label(english: settings.isEnglish), systemImage: "checkmark") }
                        else { Text(mode.label(english: settings.isEnglish)) }
                    }
                }
            }

            Divider()
            cmd("放大", "Zoom In", key: "+") { active?.zoomIn() }
            cmd("缩小", "Zoom Out", key: "-") { active?.zoomOut() }
            cmd("实际大小", "Actual Size", key: "0") { active?.zoomActualSize() }
            cmd("适应窗口", "Fit Window", key: "9") { active?.zoomToFit() }

            Divider()
            cmd("查找…", "Find…", key: "f") {
                active?.showSearchBar = true
                active?.searchFocusToken += 1
            }
            cmd("查找下一个", "Find Next", key: "g") { active?.nextSearchHit() }
            cmd("查找上一个", "Find Previous", key: "g", mods: [.command, .shift]) { active?.previousSearchHit() }
        }

        CommandGroup(after: .windowArrangement) {
            cmd("移到新窗口", "Move to New Window", disabled: (focusedTabs?.tabs.count ?? 0) < 2) {
                if let tab = focusedTabs?.active { WindowRouter.shared.detachTab(tab) }
            }
        }

        CommandMenu(settings.t("标注", "Annotations")) {
            cmd("区域框选标注（公式与图表）", "Area Box Annotation", key: "b", mods: [.command, .shift], disabled: noDoc) {
                active?.isAreaSelectionMode.toggle()
            }
            Divider()
            cmd("查看所有标注", "Show Annotations Sidebar", disabled: noDoc) { workspace?.setSidebarMode(visible: true, tab: .annotations) }
            cmd("复制标注摘录", "Copy Annotations", disabled: active?.annotations.isEmpty ?? true) { active?.copyAnnotationsAsMarkdown() }
            cmd("导出标注笔记…", "Export Annotations…", disabled: active?.annotations.isEmpty ?? true) { active?.exportAnnotationsToMarkdownFile() }
        }

        CommandMenu(settings.t("页面", "Pages")) {
            let noRotateTarget = noDoc || ((active?.showPageThumbnails ?? false) && (active?.selectedPageIndices.isEmpty ?? true))
            cmd("缩图清单", "Contact Sheet", disabled: noDoc) { workspace?.toggleContactSheet() }
            Divider()
            cmd("插入空白页", "Insert Blank Page", disabled: noDoc) { active?.insertBlankPage() }
            cmd("追加文件…", "Append File…", disabled: noDoc) { active?.promptAppendPDFFile() }
            Divider()
            cmd("顺时针旋转 90°", "Rotate Clockwise 90°", disabled: noRotateTarget) { active?.rotateSelectedPages(by: 90) }
            cmd("逆时针旋转 90°", "Rotate Counterclockwise 90°", disabled: noRotateTarget) { active?.rotateSelectedPages(by: -90) }
            Divider()
            cmd("复制选中页面", "Copy Selected Pages", disabled: noDoc) { active?.copySelectedPages() }
            cmd("粘贴页面", "Paste Pages", disabled: !clipboard.hasPages || noDoc) { active?.pasteCopiedPages() }
            cmd("提取选中页面…", "Extract Selected Pages…", disabled: noDoc) { active?.extractSelectedPages() }
            Divider()
            cmd("全选所有页面", "Select All Pages", disabled: !(active?.showPageThumbnails ?? false)) { active?.selectAllThumbnails() }
            cmd("删除选中页面", "Delete Selected Pages", disabled: noDoc || ((active?.pageCount ?? 0) <= 1)) { active?.deleteSelectedPages() }
        }
    }

    @ViewBuilder
    private func sidebarTabButton(_ spec: (key: KeyEquivalent, tab: SidebarTab, zh: String, en: String, needsDoc: Bool)) -> some View {
        cmd(spec.zh, spec.en, key: spec.key, mods: [.command, .option], disabled: spec.needsDoc && noDoc) {
            withAnimation(.easeInOut(duration: 0.18)) { workspace?.setSidebarMode(visible: true, tab: spec.tab) }
        }
    }

    @ViewBuilder
    private func cmd(
        _ zh: String,
        _ en: String,
        key: KeyEquivalent? = nil,
        mods: EventModifiers = .command,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        if let key {
            Button(settings.t(zh, en), action: action).keyboardShortcut(key, modifiers: mods).disabled(disabled)
        } else {
            Button(settings.t(zh, en), action: action).disabled(disabled)
        }
    }
}
