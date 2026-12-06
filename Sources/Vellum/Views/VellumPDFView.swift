import AppKit
import CoreImage
import PDFKit
import SwiftUI

/// Custom PDFView subclass adding Preview-like drag-and-drop and Cmd+Shift+Click SyncTeX.
public final class InteractivePDFView: PDFView {
    public var onDropPDF: ((URL) -> Void)?
    public var onSyncTeXClick: ((Int, NSPoint, CGFloat) -> Void)?

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        registerForDraggedTypes([.fileURL])
    }

    public override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        extractPDFURL(from: sender) != nil ? .copy : []
    }

    public override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let url = extractPDFURL(from: sender) else { return false }
        onDropPDF?(url)
        return true
    }

    private func extractPDFURL(from info: any NSDraggingInfo) -> URL? {
        guard let items = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [
            .urlReadingFileURLsOnly: true
        ]) as? [URL] else { return nil }
        return items.first { $0.pathExtension.lowercased() == "pdf" }
    }

    public override func mouseDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == [.command, .shift], let doc = document {
            let locInView = convert(event.locationInWindow, from: nil)
            if let page = page(for: locInView, nearest: true) {
                let pageIdx = doc.index(for: page)
                let pt = convert(locInView, to: page)
                let bounds = page.bounds(for: displayBox)
                onSyncTeXClick?(pageIdx, pt, bounds.height)
                return
            }
        }
        super.mouseDown(with: event)
    }
}

public struct VellumPDFView: NSViewRepresentable {
    @ObservedObject public var state: ReaderState

    public init(state: ReaderState) {
        self.state = state
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(state: state)
    }

    public func makeNSView(context: Context) -> InteractivePDFView {
        let view = InteractivePDFView()
        view.autoScales = true
        view.displaysPageBreaks = true
        view.pageBreakMargins = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        view.displayMode = state.displayLayout.pdfDisplayMode
        view.interpolationQuality = .high
        view.wantsLayer = true
        view.layerUsesCoreImageFilters = true

        view.onDropPDF = { [weak state] url in
            Task { @MainActor in
                state?.openFile(url)
            }
        }
        view.onSyncTeXClick = { [weak state] pageIdx, pt, height in
            Task { @MainActor in
                guard let state, let url = state.fileURL else { return }
                if let loc = SyncTeXService.inverseSearch(pdfURL: url, pageIndex: pageIdx, pagePoint: pt, pageHeight: height) {
                    let msg = SyncTeXService.openInEditor(loc)
                    state.showToast(msg)
                } else {
                    state.showToast("未找到对应的 .synctex(.gz) 文件或 synctex 命令")
                }
            }
        }

        state.pdfView = view
        context.coordinator.attach(to: view)
        applyAppearance(state.appearance, to: view)
        DispatchQueue.main.async { [weak state] in
            state?.pdfViewAttachToken += 1
        }
        return view
    }

    public func updateNSView(_ view: InteractivePDFView, context: Context) {
        if state.pdfView !== view {
            state.pdfView = view
        }

        if view.displayMode != state.displayLayout.pdfDisplayMode {
            let snap = state.captureViewportSnapshot()
            view.displayMode = state.displayLayout.pdfDisplayMode
            if let snap {
                restoreViewport(snap, in: view)
            }
        }

        applyAppearance(state.appearance, to: view)

        // Swap PDFDocument only when the underlying PDFDocument instance changed (initial load or hot reload)
        if view.document !== state.document {
            let restore = state.pendingRestorePosition
            state.pendingRestorePosition = nil
            context.coordinator.beginRestore()

            NSAnimationContext.beginGrouping()
            NSAnimationContext.current.duration = 0
            view.document = state.document
            view.layoutDocumentView()
            if let restore {
                restoreViewport(restore, in: view)
            } else {
                view.autoScales = true
            }
            NSAnimationContext.endGrouping()

            // Re-apply after initial SwiftUI/AppKit layout pass settles so PDFKit never snaps back to page 1
            let coordinator = context.coordinator
            let generation = coordinator.restoreGeneration
            if let restore {
                DispatchQueue.main.async {
                    guard coordinator.restoreGeneration == generation else { return }
                    self.restoreViewport(restore, in: view)
                    self.syncMetrics(from: view)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                    guard coordinator.restoreGeneration == generation else { return }
                    self.restoreViewport(restore, in: view)
                    self.syncMetrics(from: view)
                    coordinator.endRestore(generation: generation)
                }
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                    guard coordinator.restoreGeneration == generation else { return }
                    self.syncMetrics(from: view)
                    coordinator.endRestore(generation: generation)
                }
            }
        }
    }

    private func restoreViewport(_ pos: SavedPosition, in view: PDFView) {
        guard let doc = view.document, doc.pageCount > 0 else { return }
        view.autoScales = pos.autoScales
        if !pos.autoScales, pos.scaleFactor > 0.05 {
            view.scaleFactor = CGFloat(pos.scaleFactor)
        }
        view.layoutDocumentView()
        let safeIdx = max(0, min(doc.pageCount - 1, pos.pageIndex))
        guard let targetPage = doc.page(at: safeIdx) else { return }
        let pageBounds = targetPage.bounds(for: view.displayBox)
        let clampedX = min(max(CGFloat(pos.pointX), pageBounds.minX), pageBounds.maxX)
        let clampedY = min(max(CGFloat(pos.pointY), pageBounds.minY), pageBounds.maxY)
        let dest = PDFDestination(page: targetPage, at: NSPoint(x: clampedX, y: clampedY))
        view.go(to: dest)
    }

    private func syncMetrics(from view: PDFView) {
        guard let doc = view.document else { return }
        if let page = view.currentPage {
            let idx = doc.index(for: page)
            if state.currentPageIndex != idx {
                state.currentPageIndex = idx
            }
        }
        let pct = Int((view.scaleFactor * 100).rounded())
        if pct > 0 && state.scalePercent != pct {
            state.scalePercent = pct
        }
    }

    private func applyAppearance(_ mode: ReadingAppearance, to view: PDFView) {
        switch mode {
        case .original:
            view.contentFilters = []
            view.backgroundColor = NSColor(srgbRed: 0.14, green: 0.15, blue: 0.16, alpha: 1.0)
        case .vellum:
            // Warm parchment tint tuned for 5K glossy screens (pure white -> #F6EEDB)
            let warm = CIFilter(name: "CIColorMatrix")
            warm?.setValue(CIVector(x: 0.965, y: 0, z: 0, w: 0), forKey: "inputRVector")
            warm?.setValue(CIVector(x: 0, y: 0.933, z: 0, w: 0), forKey: "inputGVector")
            warm?.setValue(CIVector(x: 0, y: 0, z: 0.859, w: 0), forKey: "inputBVector")
            warm?.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputAVector")
            view.contentFilters = warm.map { [$0] } ?? []
            view.backgroundColor = NSColor(srgbRed: 0.17, green: 0.16, blue: 0.14, alpha: 1.0)
        case .dark:
            // Smart Invert: turns white paper into low-glare charcoal while preserving figure/chart hues
            let invert = CIFilter(name: "CIColorInvert")
            let hue = CIFilter(name: "CIHueAdjust")
            hue?.setValue(Double.pi, forKey: kCIInputAngleKey)
            let soften = CIFilter(name: "CIColorControls")
            soften?.setValue(0.06, forKey: kCIInputBrightnessKey)
            soften?.setValue(0.88, forKey: kCIInputContrastKey)
            soften?.setValue(0.92, forKey: kCIInputSaturationKey)
            view.contentFilters = [invert, hue, soften].compactMap { $0 }
            view.backgroundColor = NSColor(srgbRed: 0.90, green: 0.90, blue: 0.89, alpha: 1.0)
        }
    }

    @MainActor
    public final class Coordinator: NSObject {
        private let state: ReaderState
        private weak var pdfView: PDFView?
        nonisolated(unsafe) private var tokens: [NSObjectProtocol] = []
        var isRestoring: Bool = false
        var restoreGeneration: Int = 0

        func beginRestore() {
            restoreGeneration += 1
            isRestoring = true
        }

        func endRestore(generation: Int) {
            if restoreGeneration == generation {
                isRestoring = false
            }
        }

        init(state: ReaderState) {
            self.state = state
        }

        deinit {
            let center = NotificationCenter.default
            for token in tokens {
                center.removeObserver(token)
            }
        }

        func attach(to view: PDFView) {
            self.pdfView = view
            let center = NotificationCenter.default

            tokens.append(center.addObserver(forName: .PDFViewPageChanged, object: view, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.handleViewportChange() }
            })
            tokens.append(center.addObserver(forName: .PDFViewScaleChanged, object: view, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.handleViewportChange() }
            })
            tokens.append(center.addObserver(forName: .PDFViewVisiblePagesChanged, object: view, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.handleViewportChange() }
            })
            if let scrollView = view.enclosingScrollView ?? view.subviews.compactMap({ $0 as? NSScrollView }).first {
                scrollView.contentView.postsBoundsChangedNotifications = true
                tokens.append(center.addObserver(forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: .main) { [weak self] _ in
                    Task { @MainActor in
                        guard let self, !self.isRestoring else { return }
                        self.state.saveCurrentPosition(immediate: false)
                    }
                })
            }
        }

        private func handleViewportChange() {
            guard !isRestoring, let view = pdfView, let doc = view.document else { return }
            if let page = view.currentPage {
                let idx = doc.index(for: page)
                if state.currentPageIndex != idx {
                    state.currentPageIndex = idx
                }
            }
            let pct = Int((view.scaleFactor * 100).rounded())
            if pct > 0 && state.scalePercent != pct {
                state.scalePercent = pct
            }
            state.saveCurrentPosition(immediate: false)
        }
    }
}
