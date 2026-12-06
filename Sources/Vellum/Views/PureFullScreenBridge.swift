import AppKit
import Combine
import SwiftUI

/// Connects the SwiftUI reader to AppKit's window lifecycle and native tab group.
public struct PureFullScreenBridge: NSViewRepresentable {
    @ObservedObject var workspace: WorkspaceController
    let windowRequestID: UUID?

    public func makeCoordinator() -> Coordinator {
        Coordinator(workspace: workspace, windowRequestID: windowRequestID)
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
        context.coordinator.scheduleTabRefresh()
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
        private let workspace: WorkspaceController
        private let windowRequestID: UUID?
        private weak var window: NSWindow?
        // AppKit delegates and Objective-C forwarding are used on the UI thread.
        nonisolated(unsafe) private weak var originalDelegate: (any NSWindowDelegate)?
        private var workspaceObservation: AnyCancellable?
        private var visibilityObservation: NSKeyValueObservation?
        private var tabGroupObservation: NSKeyValueObservation?
        private var groupWindowsObservation: NSKeyValueObservation?
        private weak var observedGroup: NSWindowTabGroup?
        private var tabRefreshScheduled = false
        private var isClosing = false
        private var appliedPureFullScreen: Bool = false
        private var savedTitleVisibility: NSWindow.TitleVisibility = .visible
        private var savedTitlebarTransparent: Bool = false
        private var savedPresentationOptions: NSApplication.PresentationOptions = []
        nonisolated(unsafe) private var keyMonitor: Any?
        nonisolated(unsafe) private var mouseMonitor: Any?
        nonisolated(unsafe) private var notifTokens: [NSObjectProtocol] = []

        init(workspace: WorkspaceController, windowRequestID: UUID?) {
            self.workspace = workspace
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
            return workspace.confirmClose()
        }

        @objc func newWindowForTab(_ sender: Any?) {
            WindowRouter.shared.openNewTab(after: window)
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
                WindowRouter.shared.unregister(workspace, window: window)
            }
            originalDelegate = nil
            workspaceObservation = nil
            visibilityObservation = nil
            groupWindowsObservation = nil
            tabGroupObservation = nil
            observedGroup = nil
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
            window.tabbingIdentifier = "local.vellum.reader.tab"
            // SwiftUI orders the new window before the router places it.
            window.tabbingMode = windowRequestID == nil ? .preferred : .disallowed
            installWindowDelegate(on: window)
            workspaceObservation = workspace.objectWillChange.sink { [weak self] _ in
                self?.scheduleTabRefresh()
            }
            visibilityObservation = window.observe(\.titleVisibility, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.scheduleTabRefresh() }
            }
            tabGroupObservation = window.observe(\.tabGroup, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.scheduleTabRefresh() }
            }

            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window else { return }
                self.installWindowDelegate(on: window)
                window.tabbingMode = .preferred
                WindowRouter.shared.register(self.workspace, window: window, requestID: self.windowRequestID)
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
                    WindowRouter.shared.markActive(self.workspace, window: win)
                    self.scheduleTabRefresh()
                }
            })

            for name in [NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification,
                         NSWindow.didResignKeyNotification, NSWindow.didResizeNotification] {
                notifTokens.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.scheduleTabRefresh() }
                })
            }

            notifTokens.append(center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isClosing = true
                    self?.teardown()
                }
            })

            if AppSettings.shared.rememberWindowSize {
                window.setFrameAutosaveName("VellumReaderWindow")
            }

            installMonitorsIfNeeded()
        }

        private func installWindowDelegate(on window: NSWindow) {
            guard window.delegate !== self else { return }
            originalDelegate = window.delegate
            window.delegate = self
        }

        func scheduleTabRefresh() {
            guard !tabRefreshScheduled else { return }
            tabRefreshScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.tabRefreshScheduled = false
                self.syncWindowChrome()
            }
        }

        func syncWindowChrome() {
            guard let window else { return }
            let group = window.tabGroup
            if observedGroup !== group {
                observedGroup = group
                groupWindowsObservation = group?.observe(\.windows, options: [.new]) { [weak self] _, _ in
                    MainActor.assumeIsolated { self?.scheduleTabRefresh() }
                }
            }

            let title = workspace.windowTitle
            if window.title != title { window.title = title }
            if window.tab.title != title { window.tab.title = title }
            let url = workspace.primaryState.fileURL
            if window.representedURL != url { window.representedURL = url }
            let toolTip = url?.path ?? title
            if window.tab.toolTip != toolTip { window.tab.toolTip = toolTip }

            if !appliedPureFullScreen {
                let hasMultipleTabs = (group?.windows.count ?? 1) > 1
                let visibility: NSWindow.TitleVisibility = hasMultipleTabs ? .hidden : .visible
                if window.titleVisibility != visibility {
                    window.titleVisibility = visibility
                }
                if !hasMultipleTabs, group?.isTabBarVisible == true {
                    window.toggleTabBar(nil)
                }
            }
            syncPureFullScreen(desired: workspace.isPureFullScreen, on: window)
        }

        private func installMonitorsIfNeeded() {
            if keyMonitor == nil {
                keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                    guard let self, let window = self.window, event.window === window else { return event }
                    let state = self.workspace.focusedState
                    let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
                    let chars = event.characters(byApplyingModifiers: [])?.lowercased() ?? ""

                    if (window.tabGroup?.windows.count ?? 1) > 1 {
                        if (event.keyCode == 48 && flags == .control) || (flags == [.command, .shift] && chars == "]") {
                            window.selectNextTab(nil)
                            return nil
                        }
                        if (event.keyCode == 48 && flags == [.control, .shift]) || (flags == [.command, .shift] && chars == "[") {
                            window.selectPreviousTab(nil)
                            return nil
                        }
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

                    // Escape key (53)
                    if event.keyCode == 53 {
                        if state.showPageThumbnails {
                            if !state.selectedPageIndices.isEmpty {
                                state.clearThumbnailSelection()
                            } else {
                                withAnimation(.spring(response: 0.34, dampingFraction: 0.88)) {
                                    self.workspace.setContactSheetVisible(false, for: state)
                                }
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
                    guard let self, let window = self.window, event.window === window, self.workspace.isPureFullScreen else {
                        return event
                    }
                    let loc = event.locationInWindow
                    let distFromTop = window.frame.height - loc.y
                    if distFromTop <= 22 && !self.workspace.showFullScreenHoverBar {
                        withAnimation(.easeOut(duration: 0.18)) {
                            self.workspace.showFullScreenHoverBar = true
                        }
                    } else if distFromTop > 96 && self.workspace.showFullScreenHoverBar {
                        withAnimation(.easeIn(duration: 0.18)) {
                            self.workspace.showFullScreenHoverBar = false
                        }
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
                if isNativeFullScreen {
                    window.toggleFullScreen(nil)
                }
            }
        }

        private func restoreChrome(on window: NSWindow) {
            NSApp.presentationOptions = savedPresentationOptions
            window.titleVisibility = savedTitleVisibility
            window.titlebarAppearsTransparent = savedTitlebarTransparent
            window.toolbar?.isVisible = true
            setStandardButtonsHidden(false, on: window)
        }

        private func setStandardButtonsHidden(_ hidden: Bool, on window: NSWindow) {
            for type: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
                window.standardWindowButton(type)?.isHidden = hidden
            }
        }
    }
}
