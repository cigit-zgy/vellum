import AppKit
import CoreImage
import PDFKit
import SwiftUI

/// Custom PDFView subclass implementing:
/// - Preview-style PDF drag-and-drop
/// - Cmd+Shift+Click SyncTeX inverse jump
/// - PDF Expert text-selection floating bubble trigger
/// - Existing annotation click-to-edit (with 4pt hit tolerance for thin underlines/strikethroughs)
/// - Live rubber-band Area Box / Rectangle selection for formulas & figures
public final class InteractivePDFView: PDFView {
    public var onDropPDF: ((URL) -> Void)?
    public var onSyncTeXClick: ((Int, NSPoint, CGFloat) -> Void)?
    public var onTextSelectionPopover: ((PDFSelection, CGPoint) -> Void)?
    public var onAnnotationClicked: ((PDFAnnotation, PDFPage, CGPoint) -> Void)?
    public var onAreaRectDrawn: ((PDFPage, CGRect, CGPoint) -> Void)?
    public var onDismissPopovers: (() -> Void)?

    public var isAreaSelectionMode: Bool = false {
        didSet {
            if !isAreaSelectionMode {
                clearRubberBand()
            }
            window?.invalidateCursorRects(for: self)
        }
    }
    public var areaStrokeColor: NSColor = AnnotationColor.amberGold.nsColor(alpha: 0.95)

    private var areaDragStart: NSPoint?
    private var areaDragCurrent: NSPoint?
    private var rubberBandLayer: CAShapeLayer?
    private var mouseDownPoint: NSPoint?

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        registerForDraggedTypes([.fileURL])
    }

    public override func resetCursorRects() {
        super.resetCursorRects()
        if isAreaSelectionMode {
            addCursorRect(bounds, cursor: .crosshair)
        }
    }

    // MARK: Drag & Drop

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

    // MARK: Mouse Interactions

    public override func mouseDown(with event: NSEvent) {
        let locInView = convert(event.locationInWindow, from: nil)
        mouseDownPoint = locInView

        // 1. Cmd+Shift+Click -> SyncTeX inverse search
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == [.command, .shift], let doc = document {
            if let page = page(for: locInView, nearest: true) {
                let pageIdx = doc.index(for: page)
                let pt = convert(locInView, to: page)
                let pageBounds = page.bounds(for: displayBox)
                onSyncTeXClick?(pageIdx, pt, pageBounds.height)
                return
            }
        }

        // 2. Area Rectangle / Box drag mode (for formulas & charts)
        if isAreaSelectionMode {
            onDismissPopovers?()
            areaDragStart = locInView
            areaDragCurrent = locInView
            updateRubberBand(from: locInView, to: locInView)
            return
        }

        super.mouseDown(with: event)
    }

    public override func mouseDragged(with event: NSEvent) {
        if isAreaSelectionMode, let start = areaDragStart {
            let cur = convert(event.locationInWindow, from: nil)
            areaDragCurrent = cur
            updateRubberBand(from: start, to: cur)
            return
        }
        super.mouseDragged(with: event)
    }

    public override func mouseUp(with event: NSEvent) {
        let locInView = convert(event.locationInWindow, from: nil)

        // Complete area box drag
        if isAreaSelectionMode, let start = areaDragStart {
            let end = locInView
            clearRubberBand()
            areaDragStart = nil
            areaDragCurrent = nil

            let rectInView = NSRect(
                x: min(start.x, end.x),
                y: min(start.y, end.y),
                width: abs(end.x - start.x),
                height: abs(end.y - start.y)
            )
            if rectInView.width >= 10, rectInView.height >= 10 {
                let center = NSPoint(x: rectInView.midX, y: rectInView.midY)
                if let page = page(for: center, nearest: true) {
                    let rectOnPage = convert(rectInView, to: page)
                    let anchor = toSwiftUIPoint(NSPoint(x: rectInView.midX, y: rectInView.maxY))
                    onAreaRectDrawn?(page, rectOnPage, anchor)
                }
            }
            return
        }

        super.mouseUp(with: event)

        // 1. Check if user selected text -> show PDF Expert floating color & style bubble
        if let sel = currentSelection,
           let str = sel.string?.trimmingCharacters(in: .whitespacesAndNewlines),
           !str.isEmpty,
           let firstPage = sel.pages.first {
            let pageRect = sel.bounds(for: firstPage)
            let viewRect = convert(pageRect, from: firstPage)
            let anchor = toSwiftUIPoint(NSPoint(x: viewRect.midX, y: viewRect.maxY))
            onTextSelectionPopover?(sel, anchor)
            return
        }

        // 2. Single click (no drag) -> check if clicking an existing annotation
        let movedDist: CGFloat = {
            guard let down = mouseDownPoint else { return 0 }
            return hypot(locInView.x - down.x, locInView.y - down.y)
        }()
        if movedDist < 6, let page = page(for: locInView, nearest: false) {
            let ptOnPage = convert(locInView, to: page)
            // Reverse order hits topmost annotation; 5pt inset makes underlines & strikethroughs easy to click
            if let hit = page.annotations.reversed().first(where: { annot in
                AnnotationKind.from(annotation: annot) != nil &&
                annot.bounds.insetBy(dx: -5, dy: -5).contains(ptOnPage)
            }) {
                let viewRect = convert(hit.bounds, from: page)
                let anchor = toSwiftUIPoint(NSPoint(x: viewRect.midX, y: viewRect.maxY))
                onAnnotationClicked?(hit, page, anchor)
                return
            }
        }

        onDismissPopovers?()
    }

    private func toSwiftUIPoint(_ appKitPoint: NSPoint) -> CGPoint {
        CGPoint(x: appKitPoint.x, y: max(0, bounds.height - appKitPoint.y))
    }

    private func updateRubberBand(from start: NSPoint, to end: NSPoint) {
        wantsLayer = true
        let rect = NSRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        )
        let shape = rubberBandLayer ?? {
            let l = CAShapeLayer()
            l.lineWidth = 2.0
            l.lineDashPattern = [5, 4]
            l.zPosition = 999
            layer?.addSublayer(l)
            rubberBandLayer = l
            return l
        }()
        shape.strokeColor = areaStrokeColor.cgColor
        shape.fillColor = areaStrokeColor.withAlphaComponent(0.14).cgColor
        shape.path = CGPath(roundedRect: rect, cornerWidth: 5, cornerHeight: 5, transform: nil)
    }

    private func clearRubberBand() {
        rubberBandLayer?.removeFromSuperlayer()
        rubberBandLayer = nil
    }
}

public struct VellumPDFView: NSViewRepresentable {
    @ObservedObject public var state: ReaderState
    @ObservedObject private var settings = AppSettings.shared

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
                let s = AppSettings.shared
                if let loc = SyncTeXService.inverseSearch(pdfURL: url, pageIndex: pageIdx, pagePoint: pt, pageHeight: height) {
                    let msg = SyncTeXService.openInEditor(loc, preferred: s.syncTeXEditor, english: s.isEnglish)
                    state.showToast(msg)
                } else {
                    state.showToast(s.t("未找到对应的 .synctex(.gz) 文件或 synctex 命令", "No matching .synctex(.gz) file or synctex binary found"))
                }
            }
        }
        view.onTextSelectionPopover = { [weak state] selection, anchor in
            Task { @MainActor in
                guard let state else { return }
                state.editingAnnotation = nil
                state.selectionPopover = SelectionPopoverContext(selection: selection, anchorPoint: anchor)
            }
        }
        view.onAnnotationClicked = { [weak state] annot, page, anchor in
            Task { @MainActor in
                guard let state, let kind = AnnotationKind.from(annotation: annot) else { return }
                state.selectionPopover = nil
                state.editingAnnotation = ExistingAnnotationContext(
                    annotation: annot,
                    page: page,
                    kind: kind,
                    color: AnnotationColor.nearest(to: annot.color),
                    anchorPoint: anchor
                )
            }
        }
        view.onAreaRectDrawn = { [weak state] page, rect, anchor in
            Task { @MainActor in
                state?.addRectangleAnnotation(page: page, rect: rect, anchorPoint: anchor)
            }
        }
        view.onDismissPopovers = { [weak state] in
            Task { @MainActor in
                state?.dismissAnnotationPopovers()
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

        view.isAreaSelectionMode = state.isAreaSelectionMode
        view.areaStrokeColor = settings.defaultAnnotationColor.nsColor(alpha: 0.95)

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
        let warmth = max(0.3, min(1.3, settings.warmthIntensity))
        let contrast = max(0.75, min(1.05, settings.darkContrast))

        switch mode {
        case .original:
            view.contentFilters = []
            // Match T3 Code Claude warm charcoal canvas (#262624)
            view.backgroundColor = canvasBackground(defaultColor: NSColor(srgbRed: 0.149, green: 0.149, blue: 0.141, alpha: 1.0), inverted: false)
        case .vellum:
            // Scalable warm parchment tint tuned for 5K glossy screens (default #F6EEDB at 1.0)
            let rGain = 1.0 - (0.035 * warmth)
            let gGain = 1.0 - (0.067 * warmth)
            let bGain = 1.0 - (0.141 * warmth)
            let warm = CIFilter(name: "CIColorMatrix")
            warm?.setValue(CIVector(x: rGain, y: 0, z: 0, w: 0), forKey: "inputRVector")
            warm?.setValue(CIVector(x: 0, y: gGain, z: 0, w: 0), forKey: "inputGVector")
            warm?.setValue(CIVector(x: 0, y: 0, z: bGain, w: 0), forKey: "inputBVector")
            warm?.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputAVector")
            view.contentFilters = warm.map { [$0] } ?? []
            view.backgroundColor = canvasBackground(defaultColor: NSColor(srgbRed: 0.17, green: 0.16, blue: 0.14, alpha: 1.0), inverted: false)
        case .dark:
            // Smart Invert: turns white paper into low-glare charcoal while preserving figure/chart hues
            let invert = CIFilter(name: "CIColorInvert")
            let hue = CIFilter(name: "CIHueAdjust")
            hue?.setValue(Double.pi, forKey: kCIInputAngleKey)
            let soften = CIFilter(name: "CIColorControls")
            soften?.setValue(0.06, forKey: kCIInputBrightnessKey)
            soften?.setValue(contrast, forKey: kCIInputContrastKey)
            soften?.setValue(0.92, forKey: kCIInputSaturationKey)
            view.contentFilters = [invert, hue, soften].compactMap { $0 }
            view.backgroundColor = canvasBackground(defaultColor: NSColor(srgbRed: 0.90, green: 0.90, blue: 0.89, alpha: 1.0), inverted: true)
        }
    }

    private func canvasBackground(defaultColor: NSColor, inverted: Bool) -> NSColor {
        guard state.isPureFullScreen else { return defaultColor }
        switch settings.fullScreenBackground {
        case .pureInk:
            return inverted ? NSColor(srgbRed: 0.97, green: 0.97, blue: 0.97, alpha: 1.0)
                            : NSColor(srgbRed: 0.04, green: 0.04, blue: 0.05, alpha: 1.0)
        case .warmCharcoal:
            return inverted ? NSColor(srgbRed: 0.91, green: 0.92, blue: 0.94, alpha: 1.0)
                            : NSColor(srgbRed: 0.11, green: 0.10, blue: 0.09, alpha: 1.0)
        case .matchAppearance:
            return defaultColor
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
                        if self.state.selectionPopover != nil || self.state.editingAnnotation != nil {
                            self.state.dismissAnnotationPopovers()
                        }
                        self.state.flashScrollPageHUD()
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
                    state.flashScrollPageHUD()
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
