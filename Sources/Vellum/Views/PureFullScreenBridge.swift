import AppKit
import SwiftUI
import VellumCore

/// Connects the SwiftUI reader to AppKit's window lifecycle, Pure Full Screen chrome, and local key/mouse monitors.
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
            if let window { onAttach?(window) }
        }
    }

    @MainActor
    public final class Coordinator: NSObject, NSWindowDelegate {
        private let tabs: ReaderWindowTabs
        private var workspace: WorkspaceController { tabs.active }
        private let windowRequestID: UUID?
        private weak var window: NSWindow?
        nonisolated(unsafe) private weak var originalDelegate: (any NSWindowDelegate)?
        private var chromeRefreshScheduled = false
        private var isClosing = false
        private var lastActiveTabID: UUID?
        private var appliedPureFullScreen: Bool = false
        private var savedTitleVisibility: NSWindow.TitleVisibility = .visible
        private var savedTitlebarTransparent: Bool = false
        private var savedPresentationOptions: NSApplication.PresentationOptions = []
        private var wasNativeFullScreenBeforePure = false
        nonisolated(unsafe) private var keyMonitor: Any?
        nonisolated(unsafe) private var mouseMonitor: Any?
        nonisolated(unsafe) private var notifTokens: [NSObjectProtocol] = []

        init(tabs: ReaderWindowTabs, windowRequestID: UUID?) {
            self.tabs = tabs
            self.windowRequestID = windowRequestID
        }

        public override nonisolated func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || (originalDelegate?.responds(to: selector) ?? false)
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
            for token in notifTokens { NotificationCenter.default.removeObserver(token) }
        }

        func teardown() {
            if let window {
                if appliedPureFullScreen {
                    restoreChrome(on: window)
                    appliedPureFullScreen = false
                }
                if window.delegate === self { window.delegate = originalDelegate }
                WindowRouter.shared.unregister(tabs, window: window)
            }
            originalDelegate = nil
            if let km = keyMonitor { NSEvent.removeMonitor(km); keyMonitor = nil }
            if let mm = mouseMonitor { NSEvent.removeMonitor(mm); mouseMonitor = nil }
            for token in notifTokens { NotificationCenter.default.removeObserver(token) }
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
                    guard let self, let win = self.window, self.workspace.isPureFullScreen else { return }
                    win.toolbar?.isVisible = false
                    NSApp.presentationOptions = [.fullScreen, .autoHideMenuBar, .autoHideDock, .autoHideToolbar]
                }
            })
            for exitNotif in [NSWindow.willExitFullScreenNotification, NSWindow.didExitFullScreenNotification] {
                notifTokens.append(center.addObserver(forName: exitNotif, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.handleSystemExitFullScreen() }
                })
            }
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

            if AppSettings.shared.rememberWindowSize,
               !NSApp.windows.contains(where: { $0 !== window && $0.frameAutosaveName == "VellumReaderWindow" }) {
                window.setFrameAutosaveName("VellumReaderWindow")
            }

            installMonitorsIfNeeded()
        }

        private func handleSystemExitFullScreen() {
            guard let win = window, workspace.isPureFullScreen else { return }
            restoreChrome(on: win)
            appliedPureFullScreen = false
            workspace.syncExitedFullScreenFromSystem()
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
            let title = workspace.tabTitle(for: workspace.activePane)
            if window.title != title { window.title = title }
            let url = workspace.focusedState.fileURL
            if window.representedURL != url { window.representedURL = url }
            syncPureFullScreen(desired: workspace.isPureFullScreen, on: window)
            if !appliedPureFullScreen {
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
                    return self.handleKeyDown(event, in: window) ? nil : event
                }
            }
            if mouseMonitor == nil {
                mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
                    guard let self, let window = self.window, event.window === window else { return event }
                    let distFromTop = window.frame.height - event.locationInWindow.y
                    if self.workspace.isPureFullScreen {
                        if distFromTop <= 22 && !self.workspace.showFullScreenHoverBar {
                            withAnimation(.easeOut(duration: 0.18)) { self.workspace.showFullScreenHoverBar = true }
                        } else if distFromTop > 96 && self.workspace.showFullScreenHoverBar {
                            withAnimation(.easeIn(duration: 0.18)) { self.workspace.showFullScreenHoverBar = false }
                        }
                    } else if self.workspace.isTopChromeHidden && distFromTop <= 24 {
                        self.workspace.setTopChromeHidden(false)
                    }
                    return event
                }
            }
        }

        private func handleKeyDown(_ event: NSEvent, in window: NSWindow) -> Bool {
            let state = workspace.focusedState
            let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
            let chars = event.characters(byApplyingModifiers: [])?.lowercased() ?? ""
            let isDeleteKey = event.keyCode == 51 || event.keyCode == 117
            let inTextEditor = window.firstResponder is NSTextView

            if tabs.tabs.count > 1 {
                if (event.keyCode == 48 && flags == .control) || (flags == [.command, .shift] && chars == "]") {
                    tabs.advance(by: 1); return true
                }
                if (event.keyCode == 48 && flags == [.control, .shift]) || (flags == [.command, .shift] && chars == "[") {
                    tabs.advance(by: -1); return true
                }
            }

            if state.document != nil, flags == .command, chars == "=" { state.zoomIn(); return true }
            if state.document != nil, chars == "f", flags == [.command, .control] || flags == [.command, .shift] {
                workspace.togglePureFullScreen(); return true
            }

            if state.showPageThumbnails, !inTextEditor {
                if flags == .command && chars == "a" { state.selectAllThumbnails(); return true }
                if flags == .command && chars == "c" && !state.selectedPageIndices.isEmpty { state.copySelectedPages(); return true }
                if flags == .command && chars == "v" && PDFPageClipboard.shared.hasPages { state.pasteCopiedPages(); return true }
                if isDeleteKey && !state.selectedPageIndices.isEmpty { state.deleteSelectedPages(); return true }
            }

            if !state.showPageThumbnails, workspace.showSidebar, state.sidebarTab == .thumbnails, !inTextEditor {
                if isDeleteKey && (state.selectedPageIndices.count > 1 || flags == .command) { state.deleteSelectedPages(); return true }
                if event.keyCode == 53 && state.selectedPageIndices.count > 1 { state.syncSidebarSelectionToCurrentPageForcing(); return true }
            }

            if !state.showPageThumbnails, !inTextEditor, flags.isEmpty {
                let palette = AppSettings.shared.annotationPalette
                if state.selectionPopover != nil {
                    if let digit = Int(chars), digit >= 1, digit <= palette.count {
                        state.applyTextAnnotation(kind: .highlight, color: palette[digit - 1]); return true
                    }
                    let defColor = AppSettings.shared.defaultAnnotationColor
                    switch chars {
                    case "h": state.applyTextAnnotation(kind: .highlight, color: defColor); return true
                    case "u": state.applyTextAnnotation(kind: .underline, color: defColor); return true
                    case "s": state.applyTextAnnotation(kind: .strikeOut, color: defColor); return true
                    case "n": state.applyTextAnnotation(kind: .highlight, color: defColor, openNoteEditorAfter: true); return true
                    default: break
                    }
                } else if state.continuousMarkupKind != nil, let digit = Int(chars), digit >= 1, digit <= palette.count {
                    AppSettings.shared.defaultAnnotationColorID = palette[digit - 1].id; return true
                }
            }

            if !state.showPageThumbnails, !inTextEditor, let selectedAnnot = state.selectedAnnotation {
                if isDeleteKey { state.deleteSelectedAnnotation(); return true }
                if flags == .command && chars == "c" { state.copyAnnotationText(selectedAnnot.annotation, on: selectedAnnot.page); return true }
            }

            if !state.showPageThumbnails, workspace.showSidebar, state.sidebarTab == .bookmarks,
               !inTextEditor, isDeleteKey, let id = state.selectedBookmarkID {
                state.removeBookmark(id: id); return true
            }

            if event.keyCode == 53 {
                return handleEscape(state: state)
            }
            return false
        }

        private func handleEscape(state: ReaderState) -> Bool {
            if state.showPageThumbnails {
                if !state.selectedPageIndices.isEmpty { state.clearThumbnailSelection() }
                else { workspace.setContactSheetVisible(false, for: state) }
                return true
            }
            if state.selectionPopover != nil || state.editingAnnotation != nil || state.selectedAnnotation != nil {
                state.dismissAnnotationPopovers()
                state.clearSelectedAnnotation()
                return true
            }
            if state.isAreaSelectionMode { state.isAreaSelectionMode = false; return true }
            if state.continuousMarkupKind != nil { state.continuousMarkupKind = nil; return true }
            if state.showSearchBar {
                state.showSearchBar = false
                state.pdfView?.highlightedSelections = nil
                return true
            }
            if workspace.isPureFullScreen { workspace.togglePureFullScreen(); return true }
            return false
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
                    buttons.forEach { $0.animator().alphaValue = alpha }
                }
            } else {
                buttons.forEach { $0.alphaValue = alpha }
            }
        }
    }
}
