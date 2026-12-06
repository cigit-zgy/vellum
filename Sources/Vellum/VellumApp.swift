import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Multi-Window / Multi-Tab Focus & Routing

private struct ActiveReaderStateKey: FocusedValueKey {
    typealias Value = ReaderState
}

extension FocusedValues {
    var activeReaderState: ReaderState? {
        get { self[ActiveReaderStateKey.self] }
        set { self[ActiveReaderStateKey.self] = newValue }
    }
}

/// Coordinates independent per-window ReaderState instances so multiple PDFs can be open
/// side-by-side in native macOS tabs/windows without ever colliding on state or hot reload.
@MainActor
final class WindowRouter: ObservableObject {
    static let shared = WindowRouter()

    private struct WeakEntry {
        weak var state: ReaderState?
        weak var window: NSWindow?
    }

    private var entries: [WeakEntry] = []
    private(set) weak var lastActiveState: ReaderState?
    var pendingExternalURLs: [URL] = []
    var openNewReaderWindow: (() -> Void)?

    func register(_ state: ReaderState) {
        prune()
        if !entries.contains(where: { $0.state === state }) {
            entries.append(WeakEntry(state: state, window: nil))
        }
        lastActiveState = state
        if state.document == nil, !pendingExternalURLs.isEmpty {
            let next = pendingExternalURLs.removeFirst()
            state.openFile(next)
        }
    }

    func unregister(_ state: ReaderState) {
        state.saveCurrentPosition(immediate: true)
        entries.removeAll { $0.state == nil || $0.state === state }
    }

    func markActive(_ state: ReaderState, window: NSWindow) {
        prune()
        if let idx = entries.firstIndex(where: { $0.state === state }) {
            entries[idx].window = window
        } else {
            entries.append(WeakEntry(state: state, window: window))
        }
        lastActiveState = state
    }

    func routeExternalURL(_ url: URL) {
        prune()
        let canonical = url.standardizedFileURL.resolvingSymlinksInPath().path

        // 1. If already open in a tab/window, bring that window to front
        if let existing = entries.first(where: {
            $0.state?.fileURL?.standardizedFileURL.resolvingSymlinksInPath().path == canonical
        }) {
            existing.window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        // 2. If there is an empty welcome window, open directly in it
        if let empty = entries.first(where: { $0.state?.document == nil }), let st = empty.state {
            st.openFile(url)
            empty.window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        // 3. Otherwise open a brand-new tab/window with its own independent ReaderState
        pendingExternalURLs.append(url)
        openNewReaderWindow?()
        NSApp.activate(ignoringOtherApps: true)
    }

    func saveAllPositionsImmediately() {
        prune()
        for entry in entries {
            entry.state?.saveCurrentPosition(immediate: true)
        }
    }

    private func prune() {
        entries.removeAll { $0.state == nil }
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

/// Host view giving every native macOS window / tab its own independent ReaderState.
struct ReaderWindowRoot: View {
    @StateObject private var state = ReaderState()
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ContentView(state: state)
            .focusedSceneValue(\.activeReaderState, state)
            .onAppear {
                WindowRouter.shared.openNewReaderWindow = { [openWindow] in
                    openWindow(id: "reader")
                }
                WindowRouter.shared.register(state)
            }
            .onDisappear {
                WindowRouter.shared.unregister(state)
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
        }
        .handlesExternalEvents(matching: ["vellum-open"])
        .windowToolbarStyle(.unified)
        .commands {
            VellumCommands()
        }

        Settings {
            PreferencesView()
                .preferredColorScheme(settings.appTheme.colorScheme)
        }
    }
}

struct VellumCommands: Commands {
    @FocusedValue(\.activeReaderState) private var focusedState
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.openWindow) private var openWindow

    private var active: ReaderState? {
        focusedState ?? WindowRouter.shared.lastActiveState
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button(settings.t("新建标签页 / 窗口", "New Tab / Window")) {
                openWindow(id: "reader")
            }
            .keyboardShortcut("t", modifiers: .command)

            Button(settings.t("打开 PDF…", "Open PDF…")) {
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

            Button(settings.t("保存标注至 PDF", "Save Annotations to PDF")) {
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
            Button(settings.t("撤销标注", "Undo Annotation")) {
                active?.undoLastAnnotation()
            }
            .keyboardShortcut("z", modifiers: .command)
            .disabled(!(active?.canUndoAnnotation ?? false))
        }

        CommandMenu(settings.t("视图与阅读", "View & Reading")) {
            Button(settings.t("完全全屏（无边纯净画布）", "Pure Full Screen (Zero Chrome)")) {
                active?.togglePureFullScreen()
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
            .disabled(active?.document == nil)

            Button(settings.t("显示 / 隐藏侧边栏", "Toggle Sidebar")) {
                active?.showSidebar.toggle()
            }
            .keyboardShortcut("s", modifiers: [.command, .control])

            Divider()

            Button(settings.t("连续滚动", "Continuous Scroll")) { active?.displayLayout = .continuous }
                .keyboardShortcut("1", modifiers: .command)
            Button(settings.t("单页模式", "Single Page")) { active?.displayLayout = .singlePage }
                .keyboardShortcut("2", modifiers: .command)
            Button(settings.t("双页对照", "Two-Page Spread")) { active?.displayLayout = .twoUp }
                .keyboardShortcut("3", modifiers: .command)

            Divider()

            Button(settings.t("循环切换护眼外观", "Cycle Eye-Care Appearance")) {
                guard let active else { return }
                let all = ReadingAppearance.allCases
                let idx = all.firstIndex(of: active.appearance) ?? 0
                active.setAppearance(all[(idx + 1) % all.count])
            }
            .keyboardShortcut("d", modifiers: [.command, .shift])

            Menu(settings.t("界面主题（白天 / 黑夜）", "App Theme (Light / Dark)")) {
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
            Button(settings.t("实际大小 (100%)", "Actual Size (100%)")) { active?.zoomActualSize() }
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
            Button(settings.t("区域框选标注（公式 / 图表）", "Area Box Annotation (Equations / Figures)")) {
                active?.isAreaSelectionMode.toggle()
            }
            .keyboardShortcut("b", modifiers: [.command, .shift])
            .disabled(active?.document == nil)

            Divider()

            Button(settings.t("查看所有标注（侧边栏）", "Show Annotations Sidebar")) {
                active?.showSidebar = true
                active?.sidebarTab = .annotations
            }
            .disabled(active?.document == nil)

            Button(settings.t("复制标注为 Markdown", "Copy Annotations as Markdown")) {
                active?.copyAnnotationsAsMarkdown()
            }
            .disabled(active?.annotations.isEmpty ?? true)

            Button(settings.t("导出标注为 .md 文件…", "Export Annotations to .md…")) {
                active?.exportAnnotationsToMarkdownFile()
            }
            .disabled(active?.annotations.isEmpty ?? true)
        }
    }
}
