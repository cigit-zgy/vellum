import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class VellumAppDelegate: NSObject, NSApplicationDelegate {
    let sharedState = ReaderState()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = true
        // Support launching from terminal: `open -a Vellum /path/to/file.pdf`
        for arg in CommandLine.arguments.dropFirst() {
            if arg.lowercased().hasSuffix(".pdf") {
                let url = URL(fileURLWithPath: arg)
                if FileManager.default.fileExists(atPath: url.path) {
                    sharedState.openFile(url)
                    break
                }
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let pdf = urls.first(where: { $0.pathExtension.lowercased() == "pdf" }) {
            sharedState.openFile(pdf)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        sharedState.saveCurrentPosition(immediate: true)
    }
}

@main
struct VellumApp: App {
    @NSApplicationDelegateAdaptor(VellumAppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("Vellum", id: "main") {
            ContentView(state: appDelegate.sharedState)
                .onOpenURL { url in
                    if url.isFileURL && url.pathExtension.lowercased() == "pdf" {
                        appDelegate.sharedState.openFile(url)
                    }
                }
        }
        .handlesExternalEvents(matching: ["*"])
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("打开 PDF…") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.pdf]
                    panel.allowsMultipleSelection = false
                    if panel.runModal() == .OK, let url = panel.url {
                        appDelegate.sharedState.openFile(url)
                    }
                }
                .keyboardShortcut("o", modifiers: .command)

                Button("无感刷新（保持位置）") {
                    appDelegate.sharedState.reloadCurrentDocumentPreservingPosition()
                }
                .keyboardShortcut("r", modifiers: .command)
            }

            CommandMenu("视图与阅读") {
                Button("显示 / 隐藏侧边栏") {
                    appDelegate.sharedState.showSidebar.toggle()
                }
                .keyboardShortcut("s", modifiers: [.command, .control])

                Divider()

                Button("连续滚动") { appDelegate.sharedState.displayLayout = .continuous }
                    .keyboardShortcut("1", modifiers: .command)
                Button("单页模式") { appDelegate.sharedState.displayLayout = .singlePage }
                    .keyboardShortcut("2", modifiers: .command)
                Button("双页对照") { appDelegate.sharedState.displayLayout = .twoUp }
                    .keyboardShortcut("3", modifiers: .command)

                Divider()

                Button("循环切换护眼外观") {
                    let all = ReadingAppearance.allCases
                    let idx = all.firstIndex(of: appDelegate.sharedState.appearance) ?? 0
                    appDelegate.sharedState.setAppearance(all[(idx + 1) % all.count])
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])

                Divider()

                Button("放大") { appDelegate.sharedState.zoomIn() }
                    .keyboardShortcut("+", modifiers: .command)
                Button("缩小") { appDelegate.sharedState.zoomOut() }
                    .keyboardShortcut("-", modifiers: .command)
                Button("实际大小 (100%)") { appDelegate.sharedState.zoomActualSize() }
                    .keyboardShortcut("0", modifiers: .command)
                Button("适应窗口") { appDelegate.sharedState.zoomToFit() }
                    .keyboardShortcut("9", modifiers: .command)

                Divider()

                Button("查找…") {
                    appDelegate.sharedState.showSearchBar = true
                }
                .keyboardShortcut("f", modifiers: .command)
                Button("查找下一个") { appDelegate.sharedState.nextSearchHit() }
                    .keyboardShortcut("g", modifiers: .command)
                Button("查找上一个") { appDelegate.sharedState.previousSearchHit() }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
            }
        }
    }
}
