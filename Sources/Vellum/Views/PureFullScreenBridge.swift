import AppKit
import SwiftUI

/// Bridges window-level Pure Full Screen, native proxy icon (`representedURL`),
/// per-window mouse hover bar, and Contact Sheet keyboard shortcuts with proper lifecycle cleanup.
public struct PureFullScreenBridge: NSViewRepresentable {
    @ObservedObject var workspace: WorkspaceController

    public func makeCoordinator() -> Coordinator {
        Coordinator(workspace: workspace)
    }

    public func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async {
            if let window = view.window {
                context.coordinator.bind(window: window)
            }
        }
        return view
    }

    public func updateNSView(_ nsView: NSView, context: Context) {
        if let window = nsView.window {
            context.coordinator.bind(window: window)
            context.coordinator.syncPureFullScreen(desired: workspace.isPureFullScreen, on: window)
            let url = workspace.focusedState.fileURL
            if window.representedURL != url {
                window.representedURL = url
            }
            if !workspace.isPureFullScreen {
                let desiredVis: NSWindow.TitleVisibility = workspace.tabs.count > 1 ? .hidden : .visible
                if window.titleVisibility != desiredVis {
                    window.titleVisibility = desiredVis
                }
            }
        }
    }

    public static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    @MainActor
    public final class Coordinator: NSObject {
        private let workspace: WorkspaceController
        private weak var window: NSWindow?
        private var appliedPureFullScreen: Bool = false
        private var savedTitleVisibility: NSWindow.TitleVisibility = .visible
        private var savedTitlebarTransparent: Bool = false
        private var savedPresentationOptions: NSApplication.PresentationOptions = []
        nonisolated(unsafe) private var keyMonitor: Any?
        nonisolated(unsafe) private var mouseMonitor: Any?
        nonisolated(unsafe) private var notifTokens: [NSObjectProtocol] = []

        init(workspace: WorkspaceController) {
            self.workspace = workspace
        }

        deinit {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
            for token in notifTokens {
                NotificationCenter.default.removeObserver(token)
            }
        }

        func teardown() {
            if let window, appliedPureFullScreen {
                restoreChrome(on: window)
                appliedPureFullScreen = false
            }
            if let km = keyMonitor { NSEvent.removeMonitor(km); keyMonitor = nil }
            if let mm = mouseMonitor { NSEvent.removeMonitor(mm); mouseMonitor = nil }
            for token in notifTokens {
                NotificationCenter.default.removeObserver(token)
            }
            notifTokens.removeAll()
            window = nil
        }

        func bind(window: NSWindow) {
            guard self.window !== window else { return }
            // Tear down any previous window's observers before binding to a new window
            for token in notifTokens {
                NotificationCenter.default.removeObserver(token)
            }
            notifTokens.removeAll()

            self.window = window
            window.collectionBehavior.insert(.fullScreenPrimary)
            window.tabbingMode = .automatic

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
                }
            })

            notifTokens.append(center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.teardown()
                }
            })

            if AppSettings.shared.rememberWindowSize {
                window.setFrameAutosaveName("VellumReaderWindow")
            }

            installMonitorsIfNeeded()
        }

        private func installMonitorsIfNeeded() {
            if keyMonitor == nil {
                keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                    guard let self, let window = self.window, event.window === window else { return event }
                    let state = self.workspace.focusedState

                    if state.showPageThumbnails, !(window.firstResponder is NSTextView) {
                        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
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
