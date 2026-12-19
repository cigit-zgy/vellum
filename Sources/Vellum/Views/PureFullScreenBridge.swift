import AppKit
import SwiftUI

/// Connects the SwiftUI reader to AppKit's window lifecycle.
struct PureFullScreenBridge: NSViewRepresentable {
    let tabs: ReaderWindowTabs
    @ObservedObject var workspace: WorkspaceController
    let windowRequestID: UUID?

    public func makeCoordinator() -> Coordinator {
        Coordinator(tabs: tabs, windowRequestID: windowRequestID)
    }

    public func makeNSView(context: Context) -> NSView {
        let view = WindowAttachmentView(frame: .zero)
        view.onAttach = { [weak coordinator = context.coordinator] window in
            coordinator?.bind(window: window)
        }
        return view
    }

    public func updateNSView(_ nsView: NSView, context: Context) {
        guard let window = nsView.window else { return }
        context.coordinator.bind(window: window)
        context.coordinator.scheduleChromeRefresh()
    }

    public static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    private final class WindowAttachmentView: NSView {
        var onAttach: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window {
                onAttach?(window)
            }
        }
    }

    @MainActor
    public final class Coordinator: NSObject, NSWindowDelegate {
        private let tabs: ReaderWindowTabs
        private var workspace: WorkspaceController { tabs.active }
        private let windowRequestID: UUID?
        private weak var window: NSWindow?
        // AppKit delegates and Objective-C forwarding are used on the UI thread.
        nonisolated(unsafe) private weak var originalDelegate: (any NSWindowDelegate)?
        private var chromeRefreshScheduled = false
        private var isClosing = false
        private var lastActiveTabID: UUID?
        private var appliedPureFullScreen: Bool = false
        private var savedTitleVisibility: NSWindow.TitleVisibility = .visible
        private var savedTitlebarTransparent: Bool = false
        private var savedPresentationOptions: NSApplication.PresentationOptions = []
        /// Native full screen the user entered before Pure Full Screen; kept on exit.
        private var wasNativeFullScreenBeforePure = false
        nonisolated(unsafe) private var keyMonitor: Any?
        nonisolated(unsafe) private var mouseMonitor: Any?
        nonisolated(unsafe) private var notifTokens: [NSObjectProtocol] = []

        init(tabs: ReaderWindowTabs, windowRequestID: UUID?) {
            self.tabs = tabs
            self.windowRequestID = windowRequestID
        }

        public override nonisolated func responds(to selector: Selector!) -> Bool {
            if super.responds(to: selector) { return true }
            return originalDelegate?.responds(to: selector) ?? false
        }

        public override nonisolated func forwardingTarget(for selector: Selector!) -> Any? {
            originalDelegate
        }

        public func windowShouldClose(_ sender: NSWindow) -> Bool {
            guard originalDelegate?.windowShouldClose?(sender) != false else { return false }
            return tabs.confirmClose()
        }

        deinit {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
            for token in notifTokens {
                NotificationCenter.default.removeObserver(token)
            }
        }

        func teardown() {
            if let window {
                if appliedPureFullScreen {
                    restoreChrome(on: window)
                    appliedPureFullScreen = false
                }
                if window.delegate === self {
                    window.delegate = originalDelegate
                }
                WindowRouter.shared.unregister(tabs, window: window)
            }
            originalDelegate = nil
            if let km = keyMonitor { NSEvent.removeMonitor(km); keyMonitor = nil }
            if let mm = mouseMonitor { NSEvent.removeMonitor(mm); mouseMonitor = nil }
            for token in notifTokens {
                NotificationCenter.default.removeObserver(token)
            }
            notifTokens.removeAll()
            window = nil
        }

        func bind(window: NSWindow) {
            guard !isClosing, self.window !== window else { return }
            teardown()
            self.window = window
            window.collectionBehavior.insert(.fullScreenPrimary)
            window.tabbingMode = .disallowed
            window.titleVisibility = .hidden
            // Let the title strip and the sidebar blur what is behind the window, like Preview.
            window.isOpaque = false
            window.backgroundColor = .clear
            installWindowDelegate(on: window)

            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window else { return }
                self.installWindowDelegate(on: window)
                WindowRouter.shared.register(self.tabs, window: window, requestID: self.windowRequestID)
                self.syncWindowChrome()
            }

            let center = NotificationCenter.default
            notifTokens.append(center.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let win = self.window else { return }
                    if self.workspace.isPureFullScreen {
                        win.toolbar?.isVisible = false
                        NSApp.presentationOptions = [.fullScreen, .autoHideMenuBar, .autoHideDock, .autoHideToolbar]
                    }
                }
            })

            notifTokens.append(center.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let win = self.window else { return }
                    if self.workspace.isPureFullScreen {
                        self.restoreChrome(on: win)
                        self.appliedPureFullScreen = false
                        self.workspace.syncExitedFullScreenFromSystem()
                    }
                }
            })

            notifTokens.append(center.addObserver(forName: NSWindow.willExitFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let win = self.window else { return }
                    if self.workspace.isPureFullScreen {
                        self.restoreChrome(on: win)
                        self.appliedPureFullScreen = false
                        self.workspace.syncExitedFullScreenFromSystem()
                    }
                }
            })

            notifTokens.append(center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let win = self.window else { return }
                    WindowRouter.shared.markActive(self.tabs, window: win)
                    self.scheduleChromeRefresh()
                }
            })

            notifTokens.append(center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isClosing = true
                    self?.teardown()
                }
            })

            // Default: snap newly opened reader windows to fill the left half of the screen
            // (unless the user explicitly enabled "Remember window size & position" and already has a saved frame).
            let hasSavedFrame = AppSettings.shared.rememberWindowSize
                && UserDefaults.standard.string(forKey: "NSWindow Frame VellumReaderWindow") != nil
            if AppSettings.shared.rememberWindowSize,
               !NSApp.windows.contains(where: { $0 !== window && $0.frameAutosaveName == "VellumReaderWindow" }) {
                window.setFrameAutosaveName("VellumReaderWindow")
            }
            if !hasSavedFrame {
                DispatchQueue.main.async { [weak self, weak window] in
                    guard let self, let window, self.window === window else { return }
                    self.applyDefaultLeftHalfFrame(to: window)
                }
            }

            installMonitorsIfNeeded()
        }

        private func applyDefaultLeftHalfFrame(to window: NSWindow) {
            guard !window.styleMask.contains(.fullScreen),
                  let screenFrame = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
            let leftHalf = NSRect(
                x: screenFrame.minX,
                y: screenFrame.minY,
                width: floor(screenFrame.width * 0.5),
                height: screenFrame.height
            )
            window.setFrame(leftHalf, display: true)
        }

        private func installWindowDelegate(on window: NSWindow) {
            guard window.delegate !== self else { return }
            originalDelegate = window.delegate
            window.delegate = self
        }

        func scheduleChromeRefresh() {
            guard !chromeRefreshScheduled else { return }
            chromeRefreshScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.chromeRefreshScheduled = false
                self.syncWindowChrome()
            }
        }

        func syncWindowChrome() {
            guard let window else { return }
            // Title and proxy icon follow the focused pane in Split View.
            let title = workspace.tabTitle(for: workspace.activePane)
            if window.title != title { window.title = title }
            let url = workspace.focusedState.fileURL
            if window.representedURL != url { window.representedURL = url }
            syncPureFullScreen(desired: workspace.isPureFullScreen, on: window)
            if !appliedPureFullScreen {
                // Keep traffic lights synced smoothly with auto-hiding top chrome on downward scroll.
                setStandardButtonsHidden(false, on: window)
                setStandardButtonsAlpha(workspace.isTopChromeHidden ? 0.0 : 1.0, animated: true, on: window)
            }
            if lastActiveTabID != workspace.tabID {
                lastActiveTabID = workspace.tabID
                if !workspace.focusedState.showSearchBar, let pdfView = workspace.focusedState.pdfView {
                    window.makeFirstResponder(pdfView)
                }
            }
        }

        private func installMonitorsIfNeeded() {
            if keyMonitor == nil {
                keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                    guard let self, let window = self.window, event.window === window else { return event }
                    let state = self.workspace.focusedState
                    let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
                    let chars = event.characters(byApplyingModifiers: [])?.lowercased() ?? ""

                    if self.tabs.tabs.count > 1 {
                        if (event.keyCode == 48 && flags == .control) || (flags == [.command, .shift] && chars == "]") {
                            self.tabs.advance(by: 1)
                            return nil
                        }
                        if (event.keyCode == 48 && flags == [.control, .shift]) || (flags == [.command, .shift] && chars == "[") {
                            self.tabs.advance(by: -1)
                            return nil
                        }
                    }

                    if state.document != nil, flags == .command, chars == "=" {
                        // ⌘= zooms in on US layouts, matching Preview.
                        state.zoomIn()
                        return nil
                    }

                    if state.document != nil, chars == "f",
                       flags == [.command, .control] || flags == [.command, .shift] {
                        self.workspace.togglePureFullScreen()
                        return nil
                    }

                    if state.showPageThumbnails, !(window.firstResponder is NSTextView) {
                        if flags == .command && chars == "a" {
                            state.selectAllThumbnails()
                            return nil
                        }
                        if flags == .command && chars == "c" && !state.selectedPageIndices.isEmpty {
                            state.copySelectedPages()
                            return nil
                        }
                        if flags == .command && chars == "v" && PDFPageClipboard.shared.hasPages {
                            state.pasteCopiedPages()
                            return nil
                        }
                        if (event.keyCode == 51 || event.keyCode == 117) && !state.selectedPageIndices.isEmpty {
                            state.deleteSelectedPages()
                            return nil
                        }
                    }

                    // Sidebar thumbnail multi-selection (⌘/⇧-click): Delete or ⌘⌫ removes pages, Esc clears.
                    if !state.showPageThumbnails, self.workspace.showSidebar, state.sidebarTab == .thumbnails,
                       !(window.firstResponder is NSTextView) {
                        let isDeleteKey = event.keyCode == 51 || event.keyCode == 117
                        if isDeleteKey && (state.selectedPageIndices.count > 1 || flags == .command) {
                            state.deleteSelectedPages()
                            return nil
                        }
                        if event.keyCode == 53 && state.selectedPageIndices.count > 1 {
                            state.syncSidebarSelectionToCurrentPageForcing()
                            return nil
                        }
                    }

                    // Bookmarks sidebar: Delete or ⌘⌫ removes the selected bookmark.
                    if !state.showPageThumbnails, self.workspace.showSidebar, state.sidebarTab == .bookmarks,
                       !(window.firstResponder is NSTextView), event.keyCode == 51 || event.keyCode == 117,
                       let id = state.selectedBookmarkID {
                        state.removeBookmark(id: id)
                        return nil
                    }

                    // Escape key (53)
                    if event.keyCode == 53 {
                        if state.showPageThumbnails {
                            if !state.selectedPageIndices.isEmpty {
                                state.clearThumbnailSelection()
                            } else {
                                self.workspace.setContactSheetVisible(false, for: state)
                            }
                            return nil
                        }
                        if state.selectionPopover != nil || state.editingAnnotation != nil {
                            state.dismissAnnotationPopovers()
                            return nil
                        }
                        if state.isAreaSelectionMode {
                            state.isAreaSelectionMode = false
                            return nil
                        }
                        if state.showSearchBar {
                            state.showSearchBar = false
                            state.pdfView?.highlightedSelections = nil
                            return nil
                        }
                        if self.workspace.isPureFullScreen {
                            self.workspace.togglePureFullScreen()
                            return nil
                        }
                    }
                    return event
                }
            }

            if mouseMonitor == nil {
                mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
                    // Strictly filter to events belonging to THIS window only
                    guard let self, let window = self.window, event.window === window else {
                        return event
                    }
                    let loc = event.locationInWindow
                    let distFromTop = window.frame.height - loc.y
                    if self.workspace.isPureFullScreen {
                        if distFromTop <= 22 && !self.workspace.showFullScreenHoverBar {
                            withAnimation(.easeOut(duration: 0.18)) {
                                self.workspace.showFullScreenHoverBar = true
                            }
                        } else if distFromTop > 96 && self.workspace.showFullScreenHoverBar {
                            withAnimation(.easeIn(duration: 0.18)) {
                                self.workspace.showFullScreenHoverBar = false
                            }
                        }
                    } else if self.workspace.isTopChromeHidden && distFromTop <= 24 {
                        self.workspace.setTopChromeHidden(false)
                    }
                    return event
                }
            }
        }

        func syncPureFullScreen(desired: Bool, on window: NSWindow) {
            guard desired != appliedPureFullScreen else { return }
            appliedPureFullScreen = desired

            let isNativeFullScreen = window.styleMask.contains(.fullScreen)
            if desired {
                wasNativeFullScreenBeforePure = isNativeFullScreen
                savedTitleVisibility = window.titleVisibility
                savedTitlebarTransparent = window.titlebarAppearsTransparent
                savedPresentationOptions = NSApp.presentationOptions

                window.titleVisibility = .hidden
                window.titlebarAppearsTransparent = true
                window.toolbar?.isVisible = false
                setStandardButtonsHidden(true, on: window)

                if isNativeFullScreen {
                    NSApp.presentationOptions = [.fullScreen, .autoHideMenuBar, .autoHideDock, .autoHideToolbar]
                } else {
                    window.toggleFullScreen(nil)
                }
            } else {
                restoreChrome(on: window)
                if isNativeFullScreen && !wasNativeFullScreenBeforePure {
                    window.toggleFullScreen(nil)
                }
                wasNativeFullScreenBeforePure = false
            }
        }

        private func restoreChrome(on window: NSWindow) {
            NSApp.presentationOptions = savedPresentationOptions
            window.titleVisibility = savedTitleVisibility
            window.titlebarAppearsTransparent = savedTitlebarTransparent
            window.toolbar?.isVisible = true
            setStandardButtonsHidden(false, on: window)
            setStandardButtonsAlpha(1.0, animated: false, on: window)
        }

        private func setStandardButtonsHidden(_ hidden: Bool, on window: NSWindow) {
            for type: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
                window.standardWindowButton(type)?.isHidden = hidden
            }
        }

        private func setStandardButtonsAlpha(_ alpha: CGFloat, animated: Bool, on window: NSWindow) {
            let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
                .compactMap { window.standardWindowButton($0) }
            guard buttons.contains(where: { abs($0.alphaValue - alpha) > 0.01 }) else { return }
            if animated {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.24
                    ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                    for btn in buttons {
                        btn.animator().alphaValue = alpha
                    }
                }
            } else {
                for btn in buttons {
                    btn.alphaValue = alpha
                }
            }
        }
    }
}
