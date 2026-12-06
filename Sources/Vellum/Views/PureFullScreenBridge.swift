import AppKit
import SwiftUI

/// Bridges SwiftUI's `state.isPureFullScreen` with native macOS NSWindow full-screen chrome,
/// zero-toolbar presentation, Esc-to-exit key handling, and top-edge hover bar reveal.
public struct PureFullScreenBridge: NSViewRepresentable {
    @ObservedObject var state: ReaderState

    public func makeCoordinator() -> Coordinator {
        Coordinator(state: state)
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
            context.coordinator.syncPureFullScreen(desired: state.isPureFullScreen, on: window)
        }
    }

    @MainActor
    public final class Coordinator: NSObject {
        private let state: ReaderState
        private weak var window: NSWindow?
        private var appliedPureFullScreen: Bool = false
        private var savedTitleVisibility: NSWindow.TitleVisibility = .visible
        private var savedTitlebarTransparent: Bool = false
        nonisolated(unsafe) private var keyMonitor: Any?
        nonisolated(unsafe) private var mouseMonitor: Any?
        nonisolated(unsafe) private var notifTokens: [NSObjectProtocol] = []

        init(state: ReaderState) {
            self.state = state
        }

        deinit {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
            for token in notifTokens {
                NotificationCenter.default.removeObserver(token)
            }
        }

        func bind(window: NSWindow) {
            guard self.window !== window else { return }
            self.window = window
            window.collectionBehavior.insert(.fullScreenPrimary)
            window.tabbingMode = .automatic

            let center = NotificationCenter.default
            notifTokens.append(center.addObserver(forName: NSWindow.willExitFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    if self.state.isPureFullScreen {
                        self.restoreChrome(on: window)
                        self.appliedPureFullScreen = false
                        self.state.isPureFullScreen = false
                        self.state.showFullScreenHoverBar = false
                        self.state.showSidebar = self.state.sidebarVisibleBeforeFullScreen
                    }
                }
            })

            notifTokens.append(center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    WindowRouter.shared.markActive(self.state, window: window)
                }
            })

            // Remember window frame size when user resizes if preference enabled
            if AppSettings.shared.rememberWindowSize {
                window.setFrameAutosaveName("VellumReaderWindow")
            }

            installMonitorsIfNeeded()
        }

        private func installMonitorsIfNeeded() {
            if keyMonitor == nil {
                keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                    guard let self, event.window === self.window else { return event }
                    // Page Thumbnails native keyboard shortcuts (when not typing in a text field)
                    if self.state.showPageThumbnails, !(self.window?.firstResponder is NSTextView) {
                        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
                        if flags == .command && chars == "a" {
                            self.state.selectAllThumbnails()
                            return nil
                        }
                        if flags == .command && chars == "c" && !self.state.selectedPageIndices.isEmpty {
                            self.state.copySelectedPages()
                            return nil
                        }
                        if flags == .command && chars == "v" && PDFPageClipboard.shared.hasPages {
                            self.state.pasteCopiedPages()
                            return nil
                        }
                        if (event.keyCode == 51 || event.keyCode == 117) && !self.state.selectedPageIndices.isEmpty {
                            self.state.deleteSelectedPages()
                            return nil
                        }
                    }

                    // Escape key (53)
                    if event.keyCode == 53 {
                        if self.state.showPageThumbnails {
                            if !self.state.selectedPageIndices.isEmpty {
                                self.state.clearThumbnailSelection()
                            } else {
                                self.state.showPageThumbnails = false
                            }
                            return nil
                        }
                        if self.state.selectionPopover != nil || self.state.editingAnnotation != nil {
                            self.state.dismissAnnotationPopovers()
                            return nil
                        }
                        if self.state.isAreaSelectionMode {
                            self.state.isAreaSelectionMode = false
                            return nil
                        }
                        if self.state.showSearchBar {
                            self.state.showSearchBar = false
                            self.state.pdfView?.highlightedSelections = nil
                            return nil
                        }
                        if self.state.isPureFullScreen {
                            self.state.togglePureFullScreen()
                            return nil
                        }
                    }
                    return event
                }
            }

            if mouseMonitor == nil {
                mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
                    guard let self, self.state.isPureFullScreen, let window = self.window else { return event }
                    let loc = event.locationInWindow
                    let distFromTop = window.frame.height - loc.y
                    if distFromTop <= 22 && !self.state.showFullScreenHoverBar {
                        withAnimation(.easeOut(duration: 0.18)) {
                            self.state.showFullScreenHoverBar = true
                        }
                    } else if distFromTop > 96 && self.state.showFullScreenHoverBar {
                        withAnimation(.easeIn(duration: 0.18)) {
                            self.state.showFullScreenHoverBar = false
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

                window.titleVisibility = .hidden
                window.titlebarAppearsTransparent = true
                window.toolbar?.isVisible = false
                setStandardButtonsHidden(true, on: window)

                if !isNativeFullScreen {
                    window.toggleFullScreen(nil)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    if self.state.isPureFullScreen {
                        window.toolbar?.isVisible = false
                        NSApp.presentationOptions = [.fullScreen, .autoHideMenuBar, .autoHideDock, .autoHideToolbar]
                    }
                }
            } else {
                restoreChrome(on: window)
                if isNativeFullScreen {
                    window.toggleFullScreen(nil)
                }
            }
        }

        private func restoreChrome(on window: NSWindow) {
            NSApp.presentationOptions = []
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
