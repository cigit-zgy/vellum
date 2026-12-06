import AppKit
import SwiftUI

/// Bridges SwiftUI's Pure Full Screen & Page Thumbnails keyboard shortcuts with the hosting NSWindow.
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
            context.coordinator.syncPureFullScreen(desired: workspace.activeLeftTab.isPureFullScreen, on: window)
        }
    }

    @MainActor
    public final class Coordinator: NSObject {
        private let workspace: WorkspaceController
        private weak var window: NSWindow?
        private var appliedPureFullScreen: Bool = false
        private var savedTitleVisibility: NSWindow.TitleVisibility = .visible
        private var savedTitlebarTransparent: Bool = false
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

        func bind(window: NSWindow) {
            guard self.window !== window else { return }
            self.window = window
            window.collectionBehavior.insert(.fullScreenPrimary)
            window.tabbingMode = .automatic

            let center = NotificationCenter.default
            notifTokens.append(center.addObserver(forName: NSWindow.willExitFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    let mainTab = self.workspace.activeLeftTab
                    if mainTab.isPureFullScreen {
                        self.restoreChrome(on: window)
                        self.appliedPureFullScreen = false
                        mainTab.isPureFullScreen = false
                        mainTab.showFullScreenHoverBar = false
                        mainTab.showSidebar = mainTab.sidebarVisibleBeforeFullScreen
                    }
                }
            })

            notifTokens.append(center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    WindowRouter.shared.markActive(self.workspace, window: window)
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
                    guard let self, event.window === self.window else { return event }
                    let state = self.workspace.focusedState

                    // Page Thumbnails native keyboard shortcuts (only when not editing text)
                    if state.showPageThumbnails, !(self.window?.firstResponder is NSTextView) {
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
                                state.showPageThumbnails = false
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
                        let mainTab = self.workspace.activeLeftTab
                        if mainTab.isPureFullScreen {
                            mainTab.togglePureFullScreen()
                            return nil
                        }
                    }
                    return event
                }
            }

            if mouseMonitor == nil {
                mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
                    guard let self, let window = self.window else { return event }
                    let mainTab = self.workspace.activeLeftTab
                    guard mainTab.isPureFullScreen else { return event }
                    let loc = event.locationInWindow
                    let distFromTop = window.frame.height - loc.y
                    if distFromTop <= 22 && !mainTab.showFullScreenHoverBar {
                        withAnimation(.easeOut(duration: 0.18)) {
                            mainTab.showFullScreenHoverBar = true
                        }
                    } else if distFromTop > 96 && mainTab.showFullScreenHoverBar {
                        withAnimation(.easeIn(duration: 0.18)) {
                            mainTab.showFullScreenHoverBar = false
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
                    if self.workspace.activeLeftTab.isPureFullScreen {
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
