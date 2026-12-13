import AppKit
import CoreImage
import PDFKit
import SwiftUI
import VellumCore

/// Native AppKit bottom-right page indicator (`3 / 22`) updated synchronously at 120Hz
/// directly on scroll frames with ZERO SwiftUI redraw overhead, using macOS 26 `NSGlassEffectView`
/// when Liquid Glass is enabled (borderless, live-reactive to Preferences).
final class NativeScrollPageHUD: NSView {
    private let fallbackBackdrop = NSVisualEffectView()
    private let tintOverlay = NSView()
    private let label = NSTextField(labelWithString: "")
    private var glassHost: NSView?
    private var fadeWorkItem: DispatchWorkItem?
    private var lastShownText: String = ""

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 0
        alphaValue = 0

        fallbackBackdrop.translatesAutoresizingMaskIntoConstraints = false
        fallbackBackdrop.material = .hudWindow
        fallbackBackdrop.blendingMode = .withinWindow
        fallbackBackdrop.state = .active
        fallbackBackdrop.wantsLayer = true
        fallbackBackdrop.layer?.cornerRadius = 12
        fallbackBackdrop.layer?.cornerCurve = .continuous
        fallbackBackdrop.layer?.masksToBounds = true
        addSubview(fallbackBackdrop)

        tintOverlay.translatesAutoresizingMaskIntoConstraints = false
        tintOverlay.wantsLayer = true
        fallbackBackdrop.addSubview(tintOverlay)

        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = NSFont.monospacedDigitSystemFont(ofSize: 14 * sqrt(2), weight: .medium)
        label.alignment = .center
        label.lineBreakMode = .byClipping
        label.setContentCompressionResistancePriority(.required, for: .horizontal)

        let padX: CGFloat = 13 * sqrt(2)
        let padY: CGFloat = 7 * sqrt(2)
        let labelParent: NSView
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.translatesAutoresizingMaskIntoConstraints = false
            glass.cornerRadius = 12
            glass.style = .regular
            let content = NSView()
            content.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(label)
            glass.contentView = content
            addSubview(glass)
            glassHost = glass
            labelParent = content
            NSLayoutConstraint.activate([
                glass.leadingAnchor.constraint(equalTo: leadingAnchor),
                glass.trailingAnchor.constraint(equalTo: trailingAnchor),
                glass.topAnchor.constraint(equalTo: topAnchor),
                glass.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
        } else {
            addSubview(label)
            labelParent = self
        }

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: labelParent.leadingAnchor, constant: padX),
            label.trailingAnchor.constraint(equalTo: labelParent.trailingAnchor, constant: -padX),
            label.topAnchor.constraint(equalTo: labelParent.topAnchor, constant: padY),
            label.bottomAnchor.constraint(equalTo: labelParent.bottomAnchor, constant: -padY),
            fallbackBackdrop.leadingAnchor.constraint(equalTo: leadingAnchor),
            fallbackBackdrop.trailingAnchor.constraint(equalTo: trailingAnchor),
            fallbackBackdrop.topAnchor.constraint(equalTo: topAnchor),
            fallbackBackdrop.bottomAnchor.constraint(equalTo: bottomAnchor),
            tintOverlay.leadingAnchor.constraint(equalTo: fallbackBackdrop.leadingAnchor),
            tintOverlay.trailingAnchor.constraint(equalTo: fallbackBackdrop.trailingAnchor),
            tintOverlay.topAnchor.constraint(equalTo: fallbackBackdrop.topAnchor),
            tintOverlay.bottomAnchor.constraint(equalTo: fallbackBackdrop.bottomAnchor)
        ])

        applyStyle(enableGlass: true, tintOpacity: 0.82, isDark: true)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func applyStyle(enableGlass: Bool, tintOpacity: Double, isDark: Bool) {
        let clamped = max(0.15, min(0.95, tintOpacity))
        let normalized = (clamped - 0.15) / 0.80

        if #available(macOS 26.0, *), let glass = glassHost as? NSGlassEffectView {
            if enableGlass {
                fallbackBackdrop.isHidden = true
                glass.style = clamped < 0.40 ? .clear : .regular
                let tintAlpha = normalized * 0.50
                glass.tintColor = tintAlpha > 0.03
                    ? NSColor.windowBackgroundColor.withAlphaComponent(tintAlpha)
                    : nil
            } else {
                fallbackBackdrop.isHidden = false
                fallbackBackdrop.state = .inactive
                fallbackBackdrop.material = .windowBackground
                tintOverlay.layer?.backgroundColor = VellumPalette.floatingSurfaceLayerColor(isDark: isDark, alpha: 0.96)
                glass.style = .regular
                glass.tintColor = NSColor.windowBackgroundColor.withAlphaComponent(0.96)
            }
        } else {
            fallbackBackdrop.isHidden = false
            fallbackBackdrop.state = enableGlass ? .active : .inactive
            fallbackBackdrop.material = enableGlass ? (clamped < 0.45 ? .popover : .hudWindow) : .windowBackground
            let effectiveAlpha = enableGlass ? clamped * 0.68 : 0.96
            tintOverlay.layer?.backgroundColor = VellumPalette.floatingSurfaceLayerColor(isDark: isDark, alpha: effectiveAlpha)
        }

        layer?.borderWidth = 0
        layer?.borderColor = nil
        label.textColor = NSColor.labelColor.withAlphaComponent(isDark ? 0.92 : 0.88)
    }

    func show(page: Int, total: Int) {
        guard total > 0 else { return }
        let text = "\(page) / \(total)"
        if text != lastShownText {
            lastShownText = text
            label.stringValue = text
            invalidateIntrinsicContentSize()
        }
        if alphaValue < 0.99 {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.10
                animator().alphaValue = 1.0
            }
        }
        fadeWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.28
                self.animator().alphaValue = 0.0
            }
        }
        fadeWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: work)
    }

    func cancelTimers() {
        fadeWorkItem?.cancel()
        fadeWorkItem = nil
    }
}

/// Custom PDFView subclass implementing Preview drag-and-drop, async SyncTeX inverse search,
/// 1:1 PDF Expert per-line dashed selection borders, edge-handle resize, right-click annotation menus,
/// zero-allocation pooled 120Hz inline note badges, area-box drawing, and native scroll HUD.
public final class InteractivePDFView: PDFView {
    weak var actionState: ReaderState?
    var onExplicitNavigation: (() -> Void)?
    /// Focuses this pane in Split View; mouse events bypass SwiftUI tap gestures.
    var onActivate: (() -> Void)?

    public var isAreaSelectionMode: Bool = false {
        didSet {
            if !isAreaSelectionMode { clearRubberBand() }
            window?.invalidateCursorRects(for: self)
        }
    }
    public var continuousMarkupKind: AnnotationKind? = nil
    public var areaStrokeColor: NSColor = AnnotationColor.defaultFirst.nsColor(alpha: 0.95)

    let scrollHUD = NativeScrollPageHUD(frame: .zero)

    private var areaDragStart: NSPoint?
    private var rubberBandLayer: CAShapeLayer?
    private var mouseDownPoint: NSPoint?

    private weak var selectedAnnotation: PDFAnnotation?
    private weak var selectedAnnotationPage: PDFPage?
    private var selectionOverlayContainer: CALayer?
    private var selectionFrameLayer: CAShapeLayer?

    // Cached per-page note annotations + pooled CAShapeLayers for zero-allocation 120Hz scrolling
    private struct CachedNoteBadge {
        let annotation: PDFAnnotation
        let frameOnPage: CGRect
        let fill: NSColor
    }
    private struct PooledBadgeLayer {
        let pill: CAShapeLayer
        let lines: CAShapeLayer
    }
    private var noteBadgesContainer: CALayer?
    private var noteBadgeCache: [ObjectIdentifier: [CachedNoteBadge]] = [:]
    private weak var noteBadgeCacheDocument: PDFDocument?
    private var noteBadgePool: [PooledBadgeLayer] = []
    private var noteBadgeHits: [(rectInView: CGRect, annotation: PDFAnnotation, page: PDFPage)] = []

    private enum SelectionHandleKind {
        case textStart, textEnd, rectTopLeft, rectTopRight, rectBottomLeft, rectBottomRight
    }
    private struct ActiveHandleDrag {
        let annotation: PDFAnnotation
        let page: PDFPage
        let handle: SelectionHandleKind
        let fixedTextAnchor: NSPoint?
        let initialRectOnPage: CGRect
        var latestSelection: PDFSelection?
        var latestRectOnPage: CGRect
    }
    private var activeHandleDrag: ActiveHandleDrag?

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        commonSetup()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonSetup()
    }

    private func commonSetup() {
        registerForDraggedTypes([.fileURL])
        addSubview(scrollHUD)
        NSLayoutConstraint.activate([
            scrollHUD.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            scrollHUD.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -18)
        ])
    }

    private var clipRectInSelf: CGRect {
        if let scrollView = enclosingScrollView ?? subviews.compactMap({ $0 as? NSScrollView }).first {
            return convert(scrollView.contentView.bounds, from: scrollView.contentView)
        }
        return bounds
    }

    public override func layout() {
        super.layout()
        updateSelectionBoxLayer()
        updateNoteBadgesLayer()
    }

    public func invalidateNoteBadgeCache() {
        noteBadgeCache.removeAll(keepingCapacity: true)
        noteBadgeCacheDocument = document
        updateNoteBadgesLayer()
    }

    private func cachedNoteBadges(for page: PDFPage) -> [CachedNoteBadge] {
        if noteBadgeCacheDocument !== document {
            noteBadgeCache.removeAll(keepingCapacity: true)
            noteBadgeCacheDocument = document
        }
        let key = ObjectIdentifier(page)
        if let cached = noteBadgeCache[key] { return cached }
        let palette = AppSettings.shared.annotationPalette
        var entries: [CachedNoteBadge] = []
        for annot in page.annotations {
            guard AnnotationKind.from(annotation: annot) != nil else { continue }
            let note = (annot.contents ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !note.isEmpty else { continue }
            let framePage = AnnotationEngine.selectionFrameRect(for: annot)
            let color = AnnotationColor.match(annot.color, in: palette)
            entries.append(CachedNoteBadge(annotation: annot, frameOnPage: framePage, fill: color.nsColor(alpha: 0.96)))
        }
        noteBadgeCache[key] = entries
        return entries
    }

    /// Renders compact PDF Expert-style sticky-note badges at the top-right corner of visible annotations
    /// that contain user notes using a cached per-page index and pooled CAShapeLayers (zero allocs on scroll).
    public func updateNoteBadgesLayer() {
        noteBadgeHits.removeAll(keepingCapacity: true)
        guard document != nil else {
            noteBadgesContainer?.isHidden = true
            return
        }
        let pages = visiblePages
        guard !pages.isEmpty else {
            noteBadgesContainer?.isHidden = true
            return
        }

        let clipRect = clipRectInSelf
        let badgeSize: CGFloat = 13
        var badgeSpecs: [(rectInSelf: CGRect, fill: NSColor, annotation: PDFAnnotation, page: PDFPage)] = []

        for page in pages {
            let entries = cachedNoteBadges(for: page)
            guard !entries.isEmpty else { continue }
            for entry in entries {
                let viewRect = convert(entry.frameOnPage, from: page)
                guard !viewRect.isNull, !viewRect.isEmpty else { continue }
                let badgeRect = CGRect(
                    x: viewRect.maxX - 3,
                    y: viewRect.maxY - badgeSize + 3,
                    width: badgeSize,
                    height: badgeSize
                )
                guard badgeRect.intersects(clipRect) else { continue }
                badgeSpecs.append((badgeRect, entry.fill, entry.annotation, page))
            }
        }

        if badgeSpecs.isEmpty {
            noteBadgesContainer?.isHidden = true
            return
        }

        wantsLayer = true
        guard let rootLayer = layer else { return }
        let container: CALayer = noteBadgesContainer ?? {
            let c = CALayer()
            c.masksToBounds = true
            c.zPosition = 45
            rootLayer.addSublayer(c)
            noteBadgesContainer = c
            return c
        }()

        // Grow layer pool only when visible badge count exceeds previous high-water mark.
        while noteBadgePool.count < badgeSpecs.count {
            let pill = CAShapeLayer()
            pill.strokeColor = NSColor(srgbRed: 0.14, green: 0.14, blue: 0.16, alpha: 0.45).cgColor
            pill.lineWidth = 0.85
            let lines = CAShapeLayer()
            lines.strokeColor = NSColor(srgbRed: 0.12, green: 0.12, blue: 0.15, alpha: 0.72).cgColor
            lines.lineWidth = 1.05
            lines.lineCap = .round
            pill.addSublayer(lines)
            container.addSublayer(pill)
            noteBadgePool.append(PooledBadgeLayer(pill: pill, lines: lines))
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        container.isHidden = false
        container.frame = clipRect

        for (idx, spec) in badgeSpecs.enumerated() {
            noteBadgeHits.append((spec.rectInSelf, spec.annotation, spec.page))
            let localRect = spec.rectInSelf.offsetBy(dx: -clipRect.minX, dy: -clipRect.minY)
            let pooled = noteBadgePool[idx]
            pooled.pill.isHidden = false
            pooled.pill.path = CGPath(roundedRect: localRect, cornerWidth: 3.2, cornerHeight: 3.2, transform: nil)
            pooled.pill.fillColor = spec.fill.cgColor

            let lines = CGMutablePath()
            let lx0 = localRect.minX + 3.0
            let lx1 = localRect.maxX - 3.0
            let ly1 = localRect.midY + 2.0
            let ly2 = localRect.midY - 1.6
            lines.move(to: CGPoint(x: lx0, y: ly1))
            lines.addLine(to: CGPoint(x: lx1, y: ly1))
            lines.move(to: CGPoint(x: lx0, y: ly2))
            lines.addLine(to: CGPoint(x: lx1 - 2.2, y: ly2))
            pooled.lines.path = lines
        }
        for idx in badgeSpecs.count..<noteBadgePool.count {
            noteBadgePool[idx].pill.isHidden = true
        }
        CATransaction.commit()
    }

    public func setSelectedAnnotation(_ annotation: PDFAnnotation?, on page: PDFPage?) {
        selectedAnnotation = annotation
        selectedAnnotationPage = page
        updateSelectionBoxLayer()
    }

    /// Draws 1:1 PDF Expert per-line blue dashed selection rectangles tightly hugging every line
    /// of the selected text markup (or the exact rectangle for an Area Box).
    public func updateSelectionBoxLayer() {
        guard let annot = selectedAnnotation,
              let page = selectedAnnotationPage,
              let doc = document,
              page.document === doc,
              page.annotations.contains(where: { $0 === annot }) else {
            clearSelectionBoxLayer()
            return
        }

        wantsLayer = true
        guard let rootLayer = layer else { return }

        let clipRect = clipRectInSelf
        let visibleViewRects = AnnotationEngine.dashedSelectionRectsInPageSpace(for: annot)
            .map { convert($0, from: page) }
            .filter { !$0.isNull && !$0.isEmpty && $0.intersects(clipRect) }

        guard !visibleViewRects.isEmpty else {
            selectionOverlayContainer?.isHidden = true
            return
        }

        let container: CALayer = selectionOverlayContainer ?? {
            let c = CALayer()
            c.masksToBounds = true
            c.zPosition = 50
            rootLayer.addSublayer(c)
            selectionOverlayContainer = c
            return c
        }()

        let frameLayer: CAShapeLayer = selectionFrameLayer ?? {
            let l = CAShapeLayer()
            l.fillColor = nil
            l.lineWidth = 1.25
            l.lineDashPattern = [6, 3.5]
            l.lineCap = .butt
            container.addSublayer(l)
            selectionFrameLayer = l
            return l
        }()

        let dashedPath = CGMutablePath()
        for viewRect in visibleViewRects {
            let localRect = viewRect.offsetBy(dx: -clipRect.minX, dy: -clipRect.minY)
            dashedPath.addPath(CGPath(roundedRect: localRect, cornerWidth: 1.5, cornerHeight: 1.5, transform: nil))
        }

        let pdfExpertBlue = NSColor(srgbRed: 0.16, green: 0.56, blue: 0.96, alpha: 0.95)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        container.isHidden = false
        container.frame = clipRect
        frameLayer.strokeColor = pdfExpertBlue.cgColor
        frameLayer.path = dashedPath
        CATransaction.commit()
    }

    private func clearSelectionBoxLayer() {
        selectionOverlayContainer?.removeFromSuperlayer()
        selectionOverlayContainer = nil
        selectionFrameLayer = nil
    }

    private func hitTestSelectionHandle(atViewPoint locInView: NSPoint) -> ActiveHandleDrag? {
        guard let annot = selectedAnnotation,
              let page = selectedAnnotationPage,
              let kind = AnnotationKind.from(annotation: annot),
              page.annotations.contains(where: { $0 === annot }) else { return nil }
        let hitRadius: CGFloat = 9.0

        if kind.isTextMarkup, let pts = AnnotationEngine.textMarkupHandlePoints(for: annot) {
            let frameRect = AnnotationEngine.selectionFrameRect(for: annot)
            let handles: [(SelectionHandleKind, NSPoint, NSPoint)] = [
                (.textStart, convert(pts.start, from: page), pts.end),
                (.textEnd, convert(pts.end, from: page), pts.start)
            ]
            for (kindCase, viewPt, anchor) in handles where hypot(locInView.x - viewPt.x, locInView.y - viewPt.y) <= hitRadius {
                return ActiveHandleDrag(
                    annotation: annot, page: page, handle: kindCase,
                    fixedTextAnchor: anchor, initialRectOnPage: frameRect,
                    latestSelection: nil, latestRectOnPage: frameRect
                )
            }
            return nil
        }

        if kind == .rectangle {
            let r = annot.bounds.standardized
            let corners: [(SelectionHandleKind, NSPoint)] = [
                (.rectBottomLeft, convert(NSPoint(x: r.minX, y: r.minY), from: page)),
                (.rectBottomRight, convert(NSPoint(x: r.maxX, y: r.minY), from: page)),
                (.rectTopLeft, convert(NSPoint(x: r.minX, y: r.maxY), from: page)),
                (.rectTopRight, convert(NSPoint(x: r.maxX, y: r.maxY), from: page))
            ]
            for (handleKind, viewPt) in corners where hypot(locInView.x - viewPt.x, locInView.y - viewPt.y) <= hitRadius {
                return ActiveHandleDrag(
                    annotation: annot, page: page, handle: handleKind,
                    fixedTextAnchor: nil, initialRectOnPage: r,
                    latestSelection: nil, latestRectOnPage: r
                )
            }
        }
        return nil
    }

    private func hitTestAnnotation(atViewPoint locInView: NSPoint, tolerance: CGFloat = 4.5) -> (PDFAnnotation, PDFPage)? {
        guard let page = page(for: locInView, nearest: false) else { return nil }
        let ptOnPage = convert(locInView, to: page)

        if let selAnnot = selectedAnnotation,
           let selPage = selectedAnnotationPage,
           selPage === page,
           page.annotations.contains(where: { $0 === selAnnot }),
           AnnotationEngine.hitTest(annotation: selAnnot, atPagePoint: ptOnPage, tolerance: tolerance + 2.0) {
            return (selAnnot, page)
        }

        if let hit = page.annotations.reversed().first(where: {
            AnnotationEngine.hitTest(annotation: $0, atPagePoint: ptOnPage, tolerance: tolerance)
        }) {
            return (hit, page)
        }
        return nil
    }

    public override func resetCursorRects() {
        super.resetCursorRects()
        if isAreaSelectionMode { addCursorRect(bounds, cursor: .crosshair) }
    }

    public func updateScrollHUDImmediate() {
        guard let doc = document, doc.pageCount > 0 else { return }
        let centerPt = NSPoint(x: bounds.midX, y: bounds.midY)
        guard let page = page(for: centerPt, nearest: true) ?? currentPage else { return }
        let idx = doc.index(for: page)
        if idx >= 0 && idx < doc.pageCount {
            scrollHUD.show(page: idx + 1, total: doc.pageCount)
        }
    }

    // MARK: Drag & Drop

    public override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        extractPDFURL(from: sender) != nil ? .copy : []
    }

    public override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let url = extractPDFURL(from: sender) else { return false }
        actionState?.openFile(url)
        return true
    }

    private func extractPDFURL(from info: any NSDraggingInfo) -> URL? {
        guard let items = info.draggingPasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] else { return nil }
        return items.first { $0.pathExtension.lowercased() == "pdf" }
    }

    // MARK: Mouse Interactions

    public override func mouseDown(with event: NSEvent) {
        onActivate?()
        let locInView = convert(event.locationInWindow, from: nil)
        mouseDownPoint = locInView

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == [.command, .shift], let doc = document,
           let page = page(for: locInView, nearest: true) {
            let pageIdx = doc.index(for: page)
            let pt = convert(locInView, to: page)
            let pageBounds = page.bounds(for: displayBox)
            let local = NSPoint(x: pt.x - pageBounds.minX, y: pt.y - pageBounds.minY)
            performSyncTeXClick(pageIndex: pageIdx, point: local, pageHeight: pageBounds.height)
            return
        }

        if isAreaSelectionMode {
            dismissPopoversAndSelection()
            areaDragStart = locInView
            updateRubberBand(from: locInView, to: locInView)
            return
        }

        if let drag = hitTestSelectionHandle(atViewPoint: locInView) {
            activeHandleDrag = drag
            return
        }

        super.mouseDown(with: event)
    }

    public override func mouseDragged(with event: NSEvent) {
        if isAreaSelectionMode, let start = areaDragStart {
            updateRubberBand(from: start, to: convert(event.locationInWindow, from: nil))
            return
        }
        if var drag = activeHandleDrag {
            let curOnPage = convert(convert(event.locationInWindow, from: nil), to: drag.page)
            switch drag.handle {
            case .textStart, .textEnd:
                if let fixed = drag.fixedTextAnchor,
                   let sel = drag.page.selection(
                       from: drag.handle == .textStart ? curOnPage : fixed,
                       to: drag.handle == .textStart ? fixed : curOnPage
                   ),
                   let str = sel.string?.trimmingCharacters(in: .whitespacesAndNewlines), !str.isEmpty {
                    drag.latestSelection = sel
                    activeHandleDrag = drag
                    setCurrentSelection(sel, animate: false)
                }
            case .rectTopLeft, .rectTopRight, .rectBottomLeft, .rectBottomRight:
                let r = drag.initialRectOnPage
                let anchor: NSPoint = switch drag.handle {
                case .rectTopLeft:     NSPoint(x: r.maxX, y: r.minY)
                case .rectTopRight:    NSPoint(x: r.minX, y: r.minY)
                case .rectBottomLeft:  NSPoint(x: r.maxX, y: r.maxY)
                case .rectBottomRight: NSPoint(x: r.minX, y: r.maxY)
                default:               r.origin
                }
                let nextRect = CGRect(
                    x: min(anchor.x, curOnPage.x),
                    y: min(anchor.y, curOnPage.y),
                    width: abs(curOnPage.x - anchor.x),
                    height: abs(curOnPage.y - anchor.y)
                )
                drag.latestRectOnPage = nextRect
                activeHandleDrag = drag
                updateRubberBand(
                    from: convert(NSPoint(x: nextRect.minX, y: nextRect.minY), from: drag.page),
                    to: convert(NSPoint(x: nextRect.maxX, y: nextRect.maxY), from: drag.page)
                )
            }
            return
        }
        super.mouseDragged(with: event)
    }

    public override func mouseUp(with event: NSEvent) {
        let locInView = convert(event.locationInWindow, from: nil)

        if let drag = activeHandleDrag {
            activeHandleDrag = nil
            clearRubberBand()
            switch drag.handle {
            case .textStart, .textEnd:
                if let sel = drag.latestSelection {
                    actionState?.resizeTextAnnotation(drag.annotation, on: drag.page, to: sel)
                } else {
                    clearSelection()
                }
            case .rectTopLeft, .rectTopRight, .rectBottomLeft, .rectBottomRight:
                if drag.latestRectOnPage.width >= 8, drag.latestRectOnPage.height >= 8 {
                    actionState?.resizeRectangleAnnotation(drag.annotation, on: drag.page, to: drag.latestRectOnPage)
                }
            }
            return
        }

        if isAreaSelectionMode, let start = areaDragStart {
            clearRubberBand()
            areaDragStart = nil
            let rectInView = NSRect(
                x: min(start.x, locInView.x),
                y: min(start.y, locInView.y),
                width: abs(locInView.x - start.x),
                height: abs(locInView.y - start.y)
            )
            if rectInView.width >= 10, rectInView.height >= 10,
               let page = page(for: NSPoint(x: rectInView.midX, y: rectInView.midY), nearest: true) {
                let rectOnPage = convert(rectInView, to: page)
                let anchor = toSwiftUIPoint(NSPoint(x: rectInView.midX, y: rectInView.maxY))
                actionState?.addRectangleAnnotation(page: page, rect: rectOnPage, anchorPoint: anchor)
            }
            return
        }

        super.mouseUp(with: event)

        let movedDist = mouseDownPoint.map { hypot(locInView.x - $0.x, locInView.y - $0.y) } ?? 0

        if movedDist < 6,
           let hitBadge = noteBadgeHits.reversed().first(where: { $0.rectInView.insetBy(dx: -4, dy: -4).contains(locInView) }) {
            clearSelection()
            setSelectedAnnotation(hitBadge.annotation, on: hitBadge.page)
            actionState?.selectAnnotation(hitBadge.annotation, on: hitBadge.page)
            let anchor = toSwiftUIPoint(NSPoint(x: hitBadge.rectInView.midX, y: hitBadge.rectInView.maxY))
            actionState?.openAnnotationNoteEditor(hitBadge.annotation, on: hitBadge.page, anchorPoint: anchor)
            return
        }

        if movedDist < 4, event.clickCount >= 2,
           let (hit, page) = hitTestAnnotation(atViewPoint: locInView) {
            clearSelection()
            setSelectedAnnotation(hit, on: page)
            actionState?.selectAnnotation(hit, on: page)
            let viewRect = convert(AnnotationEngine.selectionFrameRect(for: hit), from: page)
            actionState?.openAnnotationNoteEditor(hit, on: page, anchorPoint: toSwiftUIPoint(NSPoint(x: viewRect.midX, y: viewRect.maxY)))
            return
        }

        if let sel = currentSelection,
           let str = sel.string?.trimmingCharacters(in: .whitespacesAndNewlines), !str.isEmpty,
           let firstPage = sel.pages.first {
            setSelectedAnnotation(nil, on: nil)
            let viewRect = convert(sel.bounds(for: firstPage), from: firstPage)
            let anchor = toSwiftUIPoint(NSPoint(x: viewRect.midX, y: viewRect.maxY))
            if let continuousKind = continuousMarkupKind, continuousKind.isTextMarkup {
                actionState?.applyTextAnnotation(
                    selection: sel,
                    kind: continuousKind,
                    color: AppSettings.shared.defaultAnnotationColor,
                    anchorPoint: anchor
                )
            } else if let state = actionState {
                state.clearSelectedAnnotation()
                state.editingAnnotation = nil
                state.selectionPopover = SelectionPopoverContext(selection: sel, anchorPoint: anchor)
            }
            return
        }

        if movedDist < 6, let (hit, page) = hitTestAnnotation(atViewPoint: locInView) {
            clearSelection()
            setSelectedAnnotation(hit, on: page)
            actionState?.selectAnnotation(hit, on: page)
            return
        }

        dismissPopoversAndSelection()
    }

    // MARK: Right-Click Context Menu (1:1 PDF Expert)

    public override func menu(for event: NSEvent) -> NSMenu? {
        onActivate?()
        let locInView = convert(event.locationInWindow, from: nil)

        if let (hit, page) = hitTestAnnotation(atViewPoint: locInView, tolerance: 5.5),
           let kind = AnnotationKind.from(annotation: hit) {
            clearSelection()
            setSelectedAnnotation(hit, on: page)
            actionState?.selectAnnotation(hit, on: page)
            let viewRect = convert(AnnotationEngine.selectionFrameRect(for: hit), from: page)
            let anchor = toSwiftUIPoint(NSPoint(x: viewRect.midX, y: viewRect.maxY))
            return PDFAnnotationMenuBuilder.menuForAnnotation(hit, on: page, kind: kind, anchor: anchor, state: actionState)
        }

        if let sel = currentSelection,
           let str = sel.string?.trimmingCharacters(in: .whitespacesAndNewlines), !str.isEmpty,
           let firstPage = sel.pages.first {
            let viewRect = convert(sel.bounds(for: firstPage), from: firstPage)
            let anchor = toSwiftUIPoint(NSPoint(x: viewRect.midX, y: viewRect.maxY))
            return PDFAnnotationMenuBuilder.prependSelectionItems(
                to: super.menu(for: event) ?? NSMenu(),
                selection: sel,
                anchor: anchor,
                state: actionState
            )
        }

        dismissPopoversAndSelection()
        return super.menu(for: event)
    }

    private func dismissPopoversAndSelection() {
        setSelectedAnnotation(nil, on: nil)
        actionState?.dismissAnnotationPopovers()
        actionState?.clearSelectedAnnotation()
    }

    private func performSyncTeXClick(pageIndex: Int, point: NSPoint, pageHeight: CGFloat) {
        guard let state = actionState, let url = state.fileURL else { return }
        let capturedCanonical = state.canonicalFilePath
        Task { @MainActor [weak state] in
            guard let state else { return }
            let settings = AppSettings.shared
            let loc = await SyncTeXService.inverseSearchAsync(
                pdfURL: url, pageIndex: pageIndex, pagePoint: point, pageHeight: pageHeight
            )
            guard state.canonicalFilePath == capturedCanonical else { return }
            if let loc {
                state.showToast(SyncTeXService.openInEditor(loc, preferred: settings.syncTeXEditor, english: settings.isEnglish))
            } else {
                state.showToast(settings.t("未找到对应的源码映射文件", "No matching SyncTeX file or binary found"))
            }
        }
    }

    private func toSwiftUIPoint(_ appKitPoint: NSPoint) -> CGPoint {
        CGPoint(x: appKitPoint.x, y: max(0, bounds.height - appKitPoint.y))
    }

    private func updateRubberBand(from start: NSPoint, to end: NSPoint) {
        wantsLayer = true
        let rect = NSRect(
            x: min(start.x, end.x), y: min(start.y, end.y),
            width: abs(end.x - start.x), height: abs(end.y - start.y)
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

private struct AppearanceCacheKey: Equatable {
    let mode: ReadingAppearance
    let warmth: Double
    let contrast: Double
    let pureFullScreen: Bool
    let fullScreenBG: FullScreenBackgroundStyle
    let isDarkChrome: Bool
}

private struct HUDStyleKey: Equatable {
    let enableGlass: Bool
    let tintOpacity: Double
    let isDarkChrome: Bool
}

public struct VellumPDFView: NSViewRepresentable {
    @ObservedObject public var state: ReaderState
    public let isPureFullScreen: Bool
    public var topContentInset: CGFloat = 0
    public var isActiveTab: Bool = true
    public var onActivate: (() -> Void)?
    public var onScrollChromeHiddenChanged: ((Bool) -> Void)?
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.colorScheme) private var colorScheme

    public init(
        state: ReaderState,
        isPureFullScreen: Bool = false,
        topContentInset: CGFloat = 0,
        isActiveTab: Bool = true,
        onActivate: (() -> Void)? = nil,
        onScrollChromeHiddenChanged: ((Bool) -> Void)? = nil
    ) {
        self.state = state
        self.isPureFullScreen = isPureFullScreen
        self.topContentInset = topContentInset
        self.isActiveTab = isActiveTab
        self.onActivate = onActivate
        self.onScrollChromeHiddenChanged = onScrollChromeHiddenChanged
    }

    public func makeCoordinator() -> Coordinator { Coordinator(state: state) }

    public func makeNSView(context: Context) -> InteractivePDFView {
        let view = InteractivePDFView()
        view.autoScales = true
        view.minScaleFactor = 0.25
        view.maxScaleFactor = 8.0
        view.displaysPageBreaks = true
        view.pageShadowsEnabled = true
        view.pageBreakMargins = NSEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
        view.displayMode = state.displayLayout.pdfDisplayMode
        view.interpolationQuality = .high
        view.wantsLayer = true
        view.layerUsesCoreImageFilters = true

        view.actionState = state
        view.onExplicitNavigation = { [weak coordinator = context.coordinator] in coordinator?.cancelTimers() }
        context.coordinator.isActiveTab = isActiveTab
        context.coordinator.onScrollChromeHiddenChanged = onScrollChromeHiddenChanged
        view.isHidden = !isActiveTab
        state.pdfView = view
        context.coordinator.attach(to: view)
        applyScrollInsets(to: view, top: topContentInset)
        applyAppearanceIfNeeded(to: view, coordinator: context.coordinator)
        applyHUDStyleIfNeeded(to: view, coordinator: context.coordinator)
        DispatchQueue.main.async { [weak state] in state?.pdfViewAttachToken += 1 }
        return view
    }

    public func updateNSView(_ view: InteractivePDFView, context: Context) {
        if context.coordinator.state !== state {
            context.coordinator.state.saveCurrentPosition(immediate: true)
            context.coordinator.cancelTimers()
            context.coordinator.state = state
            view.actionState = state
            context.coordinator.lastAppearanceKey = nil
        }
        if state.pdfView !== view { state.pdfView = view }
        view.onActivate = onActivate
        context.coordinator.isActiveTab = isActiveTab
        context.coordinator.onScrollChromeHiddenChanged = onScrollChromeHiddenChanged
        if view.isHidden != !isActiveTab { view.isHidden = !isActiveTab }
        applyScrollInsets(to: view, top: topContentInset)

        if view.isAreaSelectionMode != state.isAreaSelectionMode { view.isAreaSelectionMode = state.isAreaSelectionMode }
        view.continuousMarkupKind = state.continuousMarkupKind
        view.areaStrokeColor = settings.defaultAnnotationColor.nsColor(alpha: 0.95)
        view.setSelectedAnnotation(state.selectedAnnotation?.annotation, on: state.selectedAnnotation?.page)
        view.updateNoteBadgesLayer()

        if view.displayMode != state.displayLayout.pdfDisplayMode {
            let snap = state.captureViewportSnapshot()
            view.displayMode = state.displayLayout.pdfDisplayMode
            if let snap { restoreViewport(snap, in: view) }
        }

        applyAppearanceIfNeeded(to: view, coordinator: context.coordinator)
        applyHUDStyleIfNeeded(to: view, coordinator: context.coordinator)

        if view.document !== state.document {
            installDocument(on: view, coordinator: context.coordinator)
        }
    }

    public static func dismantleNSView(_ nsView: InteractivePDFView, coordinator: Coordinator) {
        coordinator.detach()
        if coordinator.state.pdfView === nsView { coordinator.state.pdfView = nil }
        nsView.scrollHUD.cancelTimers()
    }

    private func installDocument(on view: InteractivePDFView, coordinator: Coordinator) {
        let restore = state.pendingRestorePosition
        state.pendingRestorePosition = nil
        let deferredSearch = state.pendingSearchAfterDocumentAttach
        state.pendingSearchAfterDocumentAttach = nil
        coordinator.beginRestore()

        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        view.document = state.document
        view.invalidateNoteBadgeCache()
        view.layoutDocumentView()
        if let restore { restoreViewport(restore, in: view) } else { view.autoScales = true }
        NSAnimationContext.endGrouping()

        if let query = deferredSearch, !query.isEmpty {
            DispatchQueue.main.async { [weak state] in state?.performSearch(query, moveToFirstHit: false) }
        }

        let generation = coordinator.restoreGeneration
        let settlePass = DispatchWorkItem { [weak view, weak coordinator] in
            Task { @MainActor in
                guard let view, let coordinator, coordinator.restoreGeneration == generation else { return }
                if let restore, coordinator.isRestoring { restoreViewport(restore, in: view) }
                syncMetrics(from: view, into: coordinator.state)
                coordinator.endRestore(generation: generation)
            }
        }
        if let restore {
            let firstPass = DispatchWorkItem { [weak view, weak coordinator] in
                Task { @MainActor in
                    guard let view, let coordinator, coordinator.restoreGeneration == generation, coordinator.isRestoring else { return }
                    restoreViewport(restore, in: view)
                    syncMetrics(from: view, into: coordinator.state)
                }
            }
            coordinator.registerRestoreWorkItems([firstPass, settlePass])
            DispatchQueue.main.async(execute: firstPass)
        } else {
            coordinator.registerRestoreWorkItems([settlePass])
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.10, execute: settlePass)
    }

    private func restoreViewport(_ pos: SavedPosition, in view: PDFView) {
        guard let doc = view.document, doc.pageCount > 0 else { return }
        view.autoScales = pos.autoScales
        if !pos.autoScales, pos.scaleFactor > 0.05 { view.scaleFactor = CGFloat(pos.scaleFactor) }
        view.layoutDocumentView()
        let safeIdx = max(0, min(doc.pageCount - 1, pos.pageIndex))
        guard let targetPage = doc.page(at: safeIdx) else { return }
        let pageBounds = targetPage.bounds(for: view.displayBox)
        let clampedX = min(max(CGFloat(pos.pointX), pageBounds.minX), pageBounds.maxX)
        let clampedY = min(max(CGFloat(pos.pointY), pageBounds.minY), pageBounds.maxY)
        view.go(to: PDFDestination(page: targetPage, at: NSPoint(x: clampedX, y: clampedY)))
    }

    private func syncMetrics(from view: PDFView, into targetState: ReaderState) {
        guard let doc = view.document else { return }
        let centerPt = NSPoint(x: view.bounds.midX, y: view.bounds.midY)
        if let page = view.page(for: centerPt, nearest: true) ?? view.currentPage {
            let idx = doc.index(for: page)
            if targetState.currentPageIndex != idx { targetState.currentPageIndex = idx }
        }
        let pct = Int((view.scaleFactor * 100).rounded())
        if pct > 0 && targetState.scalePercent != pct { targetState.scalePercent = pct }
    }

    private func applyScrollInsets(to view: PDFView, top: CGFloat) {
        guard let scrollView = view.enclosingScrollView ?? view.subviews.compactMap({ $0 as? NSScrollView }).first else { return }
        if scrollView.scrollerStyle != .overlay {
            scrollView.scrollerStyle = .overlay
            scrollView.autohidesScrollers = true
            scrollView.tile()
        }
        if scrollView.automaticallyAdjustsContentInsets { scrollView.automaticallyAdjustsContentInsets = false }
        if abs(scrollView.contentInsets.top - top) > 0.5 {
            var insets = scrollView.contentInsets
            insets.top = top
            scrollView.contentInsets = insets
        }
    }

    private func applyHUDStyleIfNeeded(to view: InteractivePDFView, coordinator: Coordinator) {
        let isDarkChrome = (colorScheme == .dark)
        let key = HUDStyleKey(
            enableGlass: settings.enableLiquidGlass,
            tintOpacity: settings.glassTintOpacity,
            isDarkChrome: isDarkChrome
        )
        let hadPreviousStyle = coordinator.lastHUDStyleKey != nil
        guard coordinator.lastHUDStyleKey != key else { return }
        coordinator.lastHUDStyleKey = key
        view.scrollHUD.applyStyle(
            enableGlass: settings.enableLiquidGlass,
            tintOpacity: settings.glassTintOpacity,
            isDark: isDarkChrome
        )
        if hadPreviousStyle, isActiveTab, view.document != nil {
            view.updateScrollHUDImmediate()
        }
    }

    private func applyAppearanceIfNeeded(to view: PDFView, coordinator: Coordinator) {
        let isDarkChrome = (colorScheme == .dark)
        let key = AppearanceCacheKey(
            mode: state.appearance,
            warmth: settings.warmthIntensity,
            contrast: settings.darkContrast,
            pureFullScreen: isPureFullScreen,
            fullScreenBG: settings.fullScreenBackground,
            isDarkChrome: isDarkChrome
        )
        guard coordinator.lastAppearanceKey != key else { return }
        coordinator.lastAppearanceKey = key

        let warmth = max(0.3, min(1.3, settings.warmthIntensity))
        let contrast = max(0.75, min(1.05, settings.darkContrast))
        let previewCanvas = VellumPalette.nsCanvas

        switch state.appearance {
        case .original:
            view.contentFilters = []
            view.backgroundColor = canvasBackground(defaultColor: previewCanvas, inverted: false)
        case .vellum:
            let warm = CIFilter(name: "CIColorMatrix")
            warm?.setValue(CIVector(x: 1.0 - 0.035 * warmth, y: 0, z: 0, w: 0), forKey: "inputRVector")
            warm?.setValue(CIVector(x: 0, y: 1.0 - 0.067 * warmth, z: 0, w: 0), forKey: "inputGVector")
            warm?.setValue(CIVector(x: 0, y: 0, z: 1.0 - 0.141 * warmth, w: 0), forKey: "inputBVector")
            warm?.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputAVector")
            view.contentFilters = warm.map { [$0] } ?? []
            view.backgroundColor = canvasBackground(defaultColor: previewCanvas, inverted: false)
        case .dark:
            let invert = CIFilter(name: "CIColorInvert")
            let hue = CIFilter(name: "CIHueAdjust")
            hue?.setValue(Double.pi, forKey: kCIInputAngleKey)
            let soften = CIFilter(name: "CIColorControls")
            soften?.setValue(0.06, forKey: kCIInputBrightnessKey)
            soften?.setValue(contrast, forKey: kCIInputContrastKey)
            soften?.setValue(0.92, forKey: kCIInputSaturationKey)
            view.contentFilters = [invert, hue, soften].compactMap { $0 }
            view.backgroundColor = canvasBackground(defaultColor: NSColor(srgbRed: 0.88, green: 0.88, blue: 0.89, alpha: 1.0), inverted: true)
        }
        view.needsDisplay = true
        view.documentView?.needsDisplay = true
    }

    private func canvasBackground(defaultColor: NSColor, inverted: Bool) -> NSColor {
        guard isPureFullScreen else { return defaultColor }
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
        var state: ReaderState
        var isActiveTab: Bool = true
        var onScrollChromeHiddenChanged: ((Bool) -> Void)?
        private weak var pdfView: InteractivePDFView?
        nonisolated(unsafe) private var tokens: [NSObjectProtocol] = []
        var isRestoring: Bool = false
        var restoreGeneration: Int = 0
        fileprivate var lastAppearanceKey: AppearanceCacheKey?
        fileprivate var lastHUDStyleKey: HUDStyleKey?
        private var settleWorkItem: DispatchWorkItem?
        private var restoreWorkItems: [DispatchWorkItem] = []
        private var lastDistanceFromTop: CGFloat? = nil
        private var downwardScrollAccum: CGFloat = 0
        private var upwardScrollAccum: CGFloat = 0

        init(state: ReaderState) { self.state = state }

        deinit {
            for token in tokens { NotificationCenter.default.removeObserver(token) }
        }

        func beginRestore() {
            cancelRestoreWorkItems()
            restoreGeneration += 1
            isRestoring = true
        }

        func registerRestoreWorkItems(_ items: [DispatchWorkItem]) { restoreWorkItems = items }

        func cancelRestoreWorkItems() {
            restoreWorkItems.forEach { $0.cancel() }
            restoreWorkItems.removeAll()
        }

        func endRestore(generation: Int) {
            if restoreGeneration == generation {
                isRestoring = false
                restoreWorkItems.removeAll()
            }
        }

        func cancelTimers() {
            settleWorkItem?.cancel()
            settleWorkItem = nil
            cancelRestoreWorkItems()
            isRestoring = false
        }

        func detach() {
            cancelTimers()
            for token in tokens { NotificationCenter.default.removeObserver(token) }
            tokens.removeAll()
        }

        func attach(to view: InteractivePDFView) {
            detach()
            self.pdfView = view
            let center = NotificationCenter.default

            tokens.append(center.addObserver(forName: .PDFViewScaleChanged, object: view, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.pdfView?.updateSelectionBoxLayer()
                    self.pdfView?.updateNoteBadgesLayer()
                    if !self.isRestoring { self.scheduleSettledStateSync() }
                }
            })
            tokens.append(center.addObserver(forName: .PDFViewPageChanged, object: view, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.isActiveTab, !self.isRestoring else { return }
                    self.pdfView?.updateScrollHUDImmediate()
                    self.pdfView?.updateSelectionBoxLayer()
                    self.pdfView?.updateNoteBadgesLayer()
                    self.syncCurrentPageImmediate()
                    self.scheduleSettledStateSync()
                }
            })

            guard let scrollView = view.enclosingScrollView ?? view.subviews.compactMap({ $0 as? NSScrollView }).first else { return }
            scrollView.scrollerStyle = .overlay
            scrollView.autohidesScrollers = true
            tokens.append(center.addObserver(forName: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil, queue: .main) { [weak scrollView] _ in
                MainActor.assumeIsolated {
                    guard let scrollView, scrollView.scrollerStyle != .overlay else { return }
                    scrollView.scrollerStyle = .overlay
                    scrollView.autohidesScrollers = true
                    scrollView.tile()
                }
            })
            scrollView.contentView.postsBoundsChangedNotifications = true
            tokens.append(center.addObserver(forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.isActiveTab else { return }
                    if let event = NSApp.currentEvent, event.type == .scrollWheel || event.type == .leftMouseDragged, self.isRestoring {
                        self.cancelRestoreWorkItems()
                        self.isRestoring = false
                    }
                    guard !self.isRestoring else { return }
                    self.pdfView?.updateScrollHUDImmediate()
                    self.pdfView?.updateSelectionBoxLayer()
                    self.pdfView?.updateNoteBadgesLayer()
                    self.syncCurrentPageImmediate()
                    self.handleScrollChromeDirection(in: scrollView)
                    if self.state.selectionPopover != nil || self.state.editingAnnotation != nil {
                        self.state.dismissAnnotationPopovers()
                    }
                    self.scheduleSettledStateSync()
                }
            })
        }

        private func handleScrollChromeDirection(in scrollView: NSScrollView) {
            guard let docView = scrollView.documentView else { return }
            let topInset = scrollView.contentInsets.top
            let scrollableSpan = max(0, docView.bounds.height - scrollView.contentView.bounds.height + topInset)
            let originY = scrollView.contentView.bounds.origin.y
            let distanceFromTop = docView.isFlipped ? (originY + topInset) : (scrollableSpan - originY)

            if scrollableSpan < 80 || distanceFromTop <= 24 {
                lastDistanceFromTop = distanceFromTop
                downwardScrollAccum = 0
                upwardScrollAccum = 0
                onScrollChromeHiddenChanged?(false)
                return
            }

            guard let prev = lastDistanceFromTop else {
                lastDistanceFromTop = distanceFromTop
                return
            }
            let delta = distanceFromTop - prev
            lastDistanceFromTop = distanceFromTop
            guard abs(delta) >= 0.5 else { return }

            if delta > 0 {
                downwardScrollAccum += delta
                upwardScrollAccum = 0
                if downwardScrollAccum >= 40 && distanceFromTop > 64 { onScrollChromeHiddenChanged?(true) }
            } else {
                upwardScrollAccum += -delta
                downwardScrollAccum = 0
                if upwardScrollAccum >= 20 { onScrollChromeHiddenChanged?(false) }
            }
        }

        private func syncCurrentPageImmediate() {
            guard let view = pdfView, let doc = view.document, doc.pageCount > 0 else { return }
            let centerPt = NSPoint(x: view.bounds.midX, y: view.bounds.midY)
            guard let page = view.page(for: centerPt, nearest: true) ?? view.currentPage else { return }
            let idx = doc.index(for: page)
            if idx >= 0, idx < doc.pageCount, state.currentPageIndex != idx {
                state.currentPageIndex = idx
            }
        }

        private func scheduleSettledStateSync() {
            settleWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                Task { @MainActor in self?.flushSettledViewportState() }
            }
            settleWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
        }

        private func flushSettledViewportState() {
            guard !isRestoring, let view = pdfView, view.document != nil else { return }
            syncCurrentPageImmediate()
            let pct = Int((view.scaleFactor * 100).rounded())
            if pct > 0 && state.scalePercent != pct { state.scalePercent = pct }
            state.saveCurrentPosition(immediate: false)
        }
    }
}
