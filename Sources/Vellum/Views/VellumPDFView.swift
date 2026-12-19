import AppKit
import CoreImage
import PDFKit
import SwiftUI
import VellumCore

@MainActor
private func pinEdges(of child: NSView, to parent: NSView, h: CGFloat = 0, v: CGFloat = 0) {
    NSLayoutConstraint.activate([
        child.leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: h),
        child.trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -h),
        child.topAnchor.constraint(equalTo: parent.topAnchor, constant: v),
        child.bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -v),
    ])
}

/// Native AppKit bottom-right page indicator (`3 / 22`) updated synchronously at 120Hz with zero SwiftUI redraws.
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
        pinEdges(of: fallbackBackdrop, to: self)

        tintOverlay.translatesAutoresizingMaskIntoConstraints = false
        tintOverlay.wantsLayer = true
        fallbackBackdrop.addSubview(tintOverlay)
        pinEdges(of: tintOverlay, to: fallbackBackdrop)

        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = NSFont.monospacedDigitSystemFont(ofSize: 14 * sqrt(2), weight: .medium)
        label.alignment = .center
        label.lineBreakMode = .byClipping
        label.setContentCompressionResistancePriority(.required, for: .horizontal)

        let padH = 13 * sqrt(2)
        let padV = 7 * sqrt(2)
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
            pinEdges(of: glass, to: self)
            pinEdges(of: label, to: content, h: padH, v: padV)
        } else {
            addSubview(label)
            pinEdges(of: label, to: self, h: padH, v: padV)
        }
        applyStyle(enableGlass: true, tintOpacity: 0.82, isDark: true)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func applyStyle(enableGlass: Bool, tintOpacity: Double, isDark: Bool) {
        let clamped = LiquidGlassMetrics.clampedOpacity(tintOpacity)
        let normalized = LiquidGlassMetrics.normalizedIntensity(clamped)

        if #available(macOS 26.0, *), let glass = glassHost as? NSGlassEffectView {
            if enableGlass {
                fallbackBackdrop.isHidden = true
                glass.style = clamped < 0.40 ? .clear : .regular
                let tintAlpha = normalized * 0.50
                glass.tintColor = tintAlpha > 0.03 ? NSColor.windowBackgroundColor.withAlphaComponent(tintAlpha) : nil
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
            tintOverlay.layer?.backgroundColor = VellumPalette.floatingSurfaceLayerColor(
                isDark: isDark, alpha: enableGlass ? clamped * 0.68 : 0.96
            )
        }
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
            NSAnimationContext.runAnimationGroup {
                $0.duration = 0.10
                animator().alphaValue = 1.0
            }
        }
        fadeWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            NSAnimationContext.runAnimationGroup {
                $0.duration = 0.28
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

/// Custom PDFView implementing drag-drop, async SyncTeX jump, per-quad annotation hit-testing,
/// area-box rubber-band selection, O(1)-cached 120Hz link Hover Peek, and native scroll HUD.
public final class InteractivePDFView: PDFView {
    private struct CachedLinkHit {
        let pageID: ObjectIdentifier
        let annotationID: ObjectIdentifier
        let annotationCount: Int
        let hitBounds: CGRect
        let destination: PDFDestination
        let linkText: String?
        let exactText: String?
        let siblingLinks: [HoverPeekSiblingLink]
    }

    var onExplicitNavigation: (() -> Void)?
    var onActivate: (() -> Void)?
    public var onDropPDF: ((URL) -> Void)?
    public var onSyncTeXClick: ((Int, NSPoint, CGFloat) -> Void)?
    public var onTextSelectionPopover: ((PDFSelection, CGPoint) -> Void)?
    public var onAnnotationClicked: ((PDFAnnotation, PDFPage, CGPoint) -> Void)?
    public var onAreaRectDrawn: ((PDFPage, CGRect, CGPoint) -> Void)?
    public var onDismissPopovers: (() -> Void)?
    public var onLinkHoverPeek: ((PDFDestination?, String?, String?, [HoverPeekSiblingLink], CGPoint) -> Void)?
    public var onWillNavigateLink: (() -> Void)?

    public var isAreaSelectionMode: Bool = false {
        didSet {
            if !isAreaSelectionMode { clearRubberBand() }
            window?.invalidateCursorRects(for: self)
        }
    }
    public var areaStrokeColor: NSColor = AnnotationColor.cyan.nsColor(alpha: 0.95)
    let scrollHUD = NativeScrollPageHUD(frame: .zero)

    private var areaDragStart: NSPoint?
    private var rubberBandLayer: CAShapeLayer?
    private var mouseDownPoint: NSPoint?
    private var pendingLinkDestination: PDFDestination?
    private var pageAtMouseDown: PDFPage?
    private var scrollOriginAtMouseDown: NSPoint?
    private var hoverTrackingArea: NSTrackingArea?
    private var cachedLinkHit: CachedLinkHit?
    private var hadActiveLinkHover = false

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
            scrollHUD.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -18),
        ])
    }

    func invalidateLinkHoverCache() {
        cachedLinkHit = nil
    }

    public override func resetCursorRects() {
        super.resetCursorRects()
        if isAreaSelectionMode { addCursorRect(bounds, cursor: .crosshair) }
    }

    public func updateScrollHUDImmediate() {
        guard let doc = document, doc.pageCount > 0,
              let page = page(for: NSPoint(x: bounds.midX, y: bounds.midY), nearest: true) ?? currentPage else { return }
        let idx = doc.index(for: page)
        if idx >= 0 && idx < doc.pageCount { scrollHUD.show(page: idx + 1, total: doc.pageCount) }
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
        let items = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        return items?.first { VellumDocumentKind.from(url: $0) != nil }
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    private func clearActiveHoverIfNeeded() {
        guard hadActiveLinkHover else { return }
        hadActiveLinkHover = false
        onLinkHoverPeek?(nil, nil, nil, [], .zero)
    }

    public override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        guard !isAreaSelectionMode, document != nil else {
            clearActiveHoverIfNeeded()
            return
        }
        let locInView = convert(event.locationInWindow, from: nil)
        if let hit = internalLinkHit(atViewPoint: locInView) {
            hadActiveLinkHover = true
            onLinkHoverPeek?(hit.destination, hit.linkText, hit.exactText, hit.siblingLinks, toSwiftUIPoint(locInView))
        } else {
            clearActiveHoverIfNeeded()
        }
    }

    public override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        clearActiveHoverIfNeeded()
    }

    private static func resolveAnnotationDestination(_ annot: PDFAnnotation) -> PDFDestination? {
        if let direct = annot.destination, direct.page != nil { return direct }
        if let goTo = annot.action as? PDFActionGoTo, goTo.destination.page != nil { return goTo.destination }
        return nil
    }

    private static func isLinkSubtype(_ annot: PDFAnnotation) -> Bool {
        let st = (annot.type ?? "").lowercased()
        return st == "link" || st.hasSuffix("link")
    }

    private func internalLinkHit(
        atViewPoint viewPoint: NSPoint
    ) -> (destination: PDFDestination, linkText: String?, exactText: String?, siblingLinks: [HoverPeekSiblingLink])? {
        guard let page = page(for: viewPoint, nearest: false) else { return nil }
        let ptOnPage = convert(viewPoint, to: page)
        let allAnnotations = page.annotations
        let pageID = ObjectIdentifier(page)

        // O(1) intra-annotation fast path: avoids CGPDF text extraction while sliding across the same link.
        if let cached = cachedLinkHit,
           cached.pageID == pageID,
           cached.annotationCount == allAnnotations.count,
           cached.hitBounds.contains(ptOnPage) {
            return (cached.destination, cached.linkText, cached.exactText, cached.siblingLinks)
        }

        for annot in allAnnotations.reversed() where Self.isLinkSubtype(annot) {
            let hitBounds = annot.bounds.insetBy(dx: -3.5, dy: -3.5)
            guard hitBounds.contains(ptOnPage), let dest = Self.resolveAnnotationDestination(annot) else { continue }

            let exactText = page.selection(for: annot.bounds)?.string
            let pb = page.bounds(for: displayBox)
            let midProbe = LinkPhraseWindowGeometry.midGutterProbeRect(linkBounds: annot.bounds, pageBounds: pb)
            let emptyMid = page.selection(for: midProbe)?.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true
            let win = LinkPhraseWindowGeometry.compute(linkBounds: annot.bounds, pageBounds: pb, hasEmptyMidGutter: emptyMid)

            var linkText = page.selection(for: win.expandedPhraseRect)?.string ?? exactText
            if let prevRect = win.prevLineTailRect,
               let prevStr = page.selection(for: prevRect)?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
               !prevStr.isEmpty {
                linkText = prevStr + " " + (linkText ?? "")
            }
            if let nextRect = win.nextLineHeadRect,
               let nextStr = page.selection(for: nextRect)?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
               !nextStr.isEmpty {
                linkText = (linkText ?? "") + " " + nextStr
            }

            var siblings: [HoverPeekSiblingLink] = []
            for other in allAnnotations where other !== annot && Self.isLinkSubtype(other) {
                guard win.acceptsSibling(bounds: other.bounds, anchorBounds: annot.bounds),
                      let oDest = Self.resolveAnnotationDestination(other),
                      let oText = page.selection(for: other.bounds)?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !oText.isEmpty else { continue }
                siblings.append(HoverPeekSiblingLink(exactText: oText, destination: oDest))
            }

            cachedLinkHit = CachedLinkHit(
                pageID: pageID, annotationID: ObjectIdentifier(annot), annotationCount: allAnnotations.count,
                hitBounds: hitBounds, destination: dest, linkText: linkText, exactText: exactText, siblingLinks: siblings
            )
            return (dest, linkText, exactText, siblings)
        }
        return nil
    }

    private func currentScrollOrigin() -> NSPoint? {
        (enclosingScrollView ?? subviews.compactMap { $0 as? NSScrollView }.first)?.contentView.bounds.origin
    }

    private func navigateReliably(to rawDest: PDFDestination) {
        guard let targetPage = rawDest.page else { return }
        let safePt = ViewportOverlayGeometry.sanitizeDestinationPoint(
            rawPoint: rawDest.point,
            pageBounds: targetPage.bounds(for: displayBox)
        )
        onExplicitNavigation?()
        go(to: PDFDestination(page: targetPage, at: safePt))
        updateScrollHUDImmediate()
    }

    public override func mouseDown(with event: NSEvent) {
        onActivate?()
        hadActiveLinkHover = true
        clearActiveHoverIfNeeded()
        let locInView = convert(event.locationInWindow, from: nil)
        mouseDownPoint = locInView
        pageAtMouseDown = currentPage
        scrollOriginAtMouseDown = currentScrollOrigin()
        let hitDest = internalLinkHit(atViewPoint: locInView)?.destination
        pendingLinkDestination = hitDest
        if hitDest != nil { onWillNavigateLink?() }

        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == [.command, .shift],
           let doc = document, let page = page(for: locInView, nearest: true) {
            let pt = convert(locInView, to: page)
            let pb = page.bounds(for: displayBox)
            onSyncTeXClick?(doc.index(for: page), NSPoint(x: pt.x - pb.minX, y: pt.y - pb.minY), pb.height)
            return
        }
        if isAreaSelectionMode {
            onDismissPopovers?()
            areaDragStart = locInView
            updateRubberBand(from: locInView, to: locInView)
            return
        }
        super.mouseDown(with: event)
    }

    public override func mouseDragged(with event: NSEvent) {
        if isAreaSelectionMode, let start = areaDragStart {
            updateRubberBand(from: start, to: convert(event.locationInWindow, from: nil))
            return
        }
        super.mouseDragged(with: event)
    }

    public override func mouseUp(with event: NSEvent) {
        let locInView = convert(event.locationInWindow, from: nil)
        if isAreaSelectionMode, let start = areaDragStart {
            clearRubberBand()
            areaDragStart = nil
            let rectInView = NSRect(
                x: min(start.x, locInView.x), y: min(start.y, locInView.y),
                width: abs(locInView.x - start.x), height: abs(locInView.y - start.y)
            )
            if rectInView.width >= 10, rectInView.height >= 10,
               let page = page(for: NSPoint(x: rectInView.midX, y: rectInView.midY), nearest: true) {
                onAreaRectDrawn?(page, convert(rectInView, to: page), toSwiftUIPoint(NSPoint(x: rectInView.midX, y: rectInView.maxY)))
            }
            return
        }

        super.mouseUp(with: event)

        if let sel = currentSelection,
           !(sel.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true),
           let firstPage = sel.pages.first {
            let viewRect = convert(sel.bounds(for: firstPage), from: firstPage)
            onTextSelectionPopover?(sel, toSwiftUIPoint(NSPoint(x: viewRect.midX, y: viewRect.maxY)))
            return
        }

        let movedDist = mouseDownPoint.map { hypot(locInView.x - $0.x, locInView.y - $0.y) } ?? 0
        let capturedDest = pendingLinkDestination ?? (movedDist < 6 ? internalLinkHit(atViewPoint: locInView)?.destination : nil)
        pendingLinkDestination = nil

        if movedDist < 6, let linkDest = capturedDest {
            let after = currentScrollOrigin()
            let scrollMoved = abs((after?.y ?? 0) - (scrollOriginAtMouseDown?.y ?? 0)) > 3.5
                || abs((after?.x ?? 0) - (scrollOriginAtMouseDown?.x ?? 0)) > 3.5
            if currentPage === pageAtMouseDown && !scrollMoved { navigateReliably(to: linkDest) }
            onDismissPopovers?()
            return
        }

        if movedDist < 6, let page = page(for: locInView, nearest: false) {
            let ptOnPage = convert(locInView, to: page)
            if let hit = page.annotations.reversed().first(where: { AnnotationEngine.hitTest(annotation: $0, atPagePoint: ptOnPage, tolerance: 4.5) }) {
                let viewRect = convert(hit.bounds, from: page)
                onAnnotationClicked?(hit, page, toSwiftUIPoint(NSPoint(x: viewRect.midX, y: viewRect.maxY)))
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
        let rect = NSRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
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
    let mode: ReadingAppearance, warmth: Double, contrast: Double
    let pureFullScreen: Bool, fullScreenBG: FullScreenBackgroundStyle, isDarkChrome: Bool
}

private struct HUDStyleKey: Equatable {
    let enableGlass: Bool, tintOpacity: Double, isDarkChrome: Bool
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

        bindCallbacks(on: view, coordinator: context.coordinator)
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
            bindCallbacks(on: view, coordinator: context.coordinator)
            context.coordinator.lastAppearanceKey = nil
        }
        if state.pdfView !== view { state.pdfView = view }
        view.onActivate = onActivate
        context.coordinator.isActiveTab = isActiveTab
        context.coordinator.onScrollChromeHiddenChanged = onScrollChromeHiddenChanged
        if view.isHidden != !isActiveTab { view.isHidden = !isActiveTab }
        applyScrollInsets(to: view, top: topContentInset)

        if view.isAreaSelectionMode != state.isAreaSelectionMode { view.isAreaSelectionMode = state.isAreaSelectionMode }
        view.areaStrokeColor = settings.defaultAnnotationColor.nsColor(alpha: 0.95)

        if view.displayMode != state.displayLayout.pdfDisplayMode {
            let snap = state.captureViewportSnapshot()
            view.displayMode = state.displayLayout.pdfDisplayMode
            if let snap { restoreViewport(snap, in: view) }
        }
        applyAppearanceIfNeeded(to: view, coordinator: context.coordinator)
        applyHUDStyleIfNeeded(to: view, coordinator: context.coordinator)

        if view.document !== state.document {
            view.invalidateLinkHoverCache()
            let restore = state.pendingRestorePosition
            state.pendingRestorePosition = nil
            let deferredSearch = state.pendingSearchAfterDocumentAttach
            state.pendingSearchAfterDocumentAttach = nil
            context.coordinator.beginRestore()

            NSAnimationContext.beginGrouping()
            NSAnimationContext.current.duration = 0
            view.document = state.document
            view.layoutDocumentView()
            if let restore { restoreViewport(restore, in: view) } else { view.autoScales = true }
            NSAnimationContext.endGrouping()

            if let query = deferredSearch, !query.isEmpty {
                DispatchQueue.main.async { [weak state] in state?.performSearch(query, moveToFirstHit: false) }
            }

            let coordinator = context.coordinator
            let generation = coordinator.restoreGeneration
            if let restore {
                let firstPass = DispatchWorkItem { [weak view, weak coordinator] in
                    MainActor.assumeIsolated {
                        guard let view, let coordinator, coordinator.restoreGeneration == generation, coordinator.isRestoring else { return }
                        self.restoreViewport(restore, in: view)
                        self.syncMetrics(from: view, into: coordinator.state)
                    }
                }
                let settlePass = DispatchWorkItem { [weak view, weak coordinator] in
                    MainActor.assumeIsolated {
                        guard let view, let coordinator, coordinator.restoreGeneration == generation else { return }
                        if coordinator.isRestoring {
                            self.restoreViewport(restore, in: view)
                            self.syncMetrics(from: view, into: coordinator.state)
                        }
                        coordinator.endRestore(generation: generation)
                    }
                }
                coordinator.registerRestoreWorkItems([firstPass, settlePass])
                DispatchQueue.main.async(execute: firstPass)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.10, execute: settlePass)
            } else {
                let settlePass = DispatchWorkItem { [weak view, weak coordinator] in
                    MainActor.assumeIsolated {
                        guard let view, let coordinator, coordinator.restoreGeneration == generation else { return }
                        self.syncMetrics(from: view, into: coordinator.state)
                        coordinator.endRestore(generation: generation)
                    }
                }
                coordinator.registerRestoreWorkItems([settlePass])
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.10, execute: settlePass)
            }
        }
    }

    public static func dismantleNSView(_ nsView: InteractivePDFView, coordinator: Coordinator) {
        coordinator.detach()
        if coordinator.state.pdfView === nsView { coordinator.state.pdfView = nil }
        nsView.scrollHUD.cancelTimers()
    }

    private func bindCallbacks(on view: InteractivePDFView, coordinator: Coordinator) {
        view.onExplicitNavigation = { [weak coordinator] in coordinator?.cancelTimers() }
        view.onDropPDF = { [weak coordinator] url in MainActor.assumeIsolated { coordinator?.state.openFile(url) } }
        view.onSyncTeXClick = { [weak coordinator] pageIdx, pt, height in
            Task { @MainActor in
                guard let state = coordinator?.state, let url = state.fileURL else { return }
                let capturedCanonical = state.canonicalFilePath
                let s = AppSettings.shared
                let loc = await SyncTeXService.inverseSearchAsync(pdfURL: url, pageIndex: pageIdx, pagePoint: pt, pageHeight: height)
                guard state.canonicalFilePath == capturedCanonical else { return }
                state.showToast(loc.map { SyncTeXService.openInEditor($0, preferred: s.syncTeXEditor, english: s.isEnglish) }
                    ?? s.t("未找到对应的源码映射文件", "No matching SyncTeX file or binary found"))
            }
        }
        view.onTextSelectionPopover = { [weak coordinator] selection, anchor in
            MainActor.assumeIsolated {
                guard let state = coordinator?.state else { return }
                state.editingAnnotation = nil
                state.selectionPopover = SelectionPopoverContext(selection: selection, anchorPoint: anchor)
            }
        }
        view.onAnnotationClicked = { [weak coordinator] annot, page, anchor in
            MainActor.assumeIsolated {
                guard let state = coordinator?.state, let kind = AnnotationKind.from(annotation: annot) else { return }
                state.selectionPopover = nil
                state.editingAnnotation = ExistingAnnotationContext(
                    annotation: annot, page: page, kind: kind, color: AnnotationColor.nearest(to: annot.color), anchorPoint: anchor
                )
            }
        }
        view.onAreaRectDrawn = { [weak coordinator] page, rect, anchor in
            MainActor.assumeIsolated { coordinator?.state.addRectangleAnnotation(page: page, rect: rect, anchorPoint: anchor) }
        }
        view.onDismissPopovers = { [weak coordinator] in
            MainActor.assumeIsolated { coordinator?.state.dismissAnnotationPopovers() }
        }
        view.onLinkHoverPeek = { [weak coordinator] dest, linkText, exactText, siblings, anchor in
            MainActor.assumeIsolated {
                coordinator?.state.updateHoverPeek(for: dest, linkText: linkText, exactLinkText: exactText, siblingLinks: siblings, anchorPoint: anchor)
            }
        }
        view.onWillNavigateLink = { [weak coordinator] in
            MainActor.assumeIsolated { coordinator?.state.recordJumpAnchorBeforeNavigation() }
        }
    }

    private func restoreViewport(_ pos: SavedPosition, in view: PDFView) {
        guard let doc = view.document, doc.pageCount > 0 else { return }
        view.autoScales = pos.autoScales
        if !pos.autoScales, pos.scaleFactor > 0.05 { view.scaleFactor = CGFloat(pos.scaleFactor) }
        view.layoutDocumentView()
        let safeIdx = max(0, min(doc.pageCount - 1, pos.pageIndex))
        guard let targetPage = doc.page(at: safeIdx) else { return }
        let safePt = ViewportOverlayGeometry.sanitizeDestinationPoint(
            rawPoint: CGPoint(x: pos.pointX, y: pos.pointY),
            pageBounds: targetPage.bounds(for: view.displayBox)
        )
        view.go(to: PDFDestination(page: targetPage, at: safePt))
    }

    private func syncMetrics(from view: PDFView, into targetState: ReaderState) {
        guard let doc = view.document else { return }
        if let page = view.page(for: NSPoint(x: view.bounds.midX, y: view.bounds.midY), nearest: true) ?? view.currentPage {
            let idx = doc.index(for: page)
            if idx >= 0, idx < doc.pageCount, targetState.currentPageIndex != idx { targetState.currentPageIndex = idx }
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
        if abs(scrollView.contentInsets.top - top) > 0.5 { scrollView.contentInsets.top = top }
    }

    private func applyHUDStyleIfNeeded(to view: InteractivePDFView, coordinator: Coordinator) {
        let isDarkChrome = (colorScheme == .dark)
        let key = HUDStyleKey(enableGlass: settings.enableLiquidGlass, tintOpacity: settings.glassTintOpacity, isDarkChrome: isDarkChrome)
        let hadPrevious = coordinator.lastHUDStyleKey != nil
        guard coordinator.lastHUDStyleKey != key else { return }
        coordinator.lastHUDStyleKey = key
        view.scrollHUD.applyStyle(enableGlass: settings.enableLiquidGlass, tintOpacity: settings.glassTintOpacity, isDark: isDarkChrome)
        if hadPrevious, isActiveTab, view.document != nil { view.updateScrollHUDImmediate() }
    }

    private func applyAppearanceIfNeeded(to view: PDFView, coordinator: Coordinator) {
        let key = AppearanceCacheKey(
            mode: state.appearance, warmth: settings.warmthIntensity, contrast: settings.darkContrast,
            pureFullScreen: isPureFullScreen, fullScreenBG: settings.fullScreenBackground, isDarkChrome: colorScheme == .dark
        )
        guard coordinator.lastAppearanceKey != key else { return }
        coordinator.lastAppearanceKey = key

        let warmth = max(0.3, min(1.3, settings.warmthIntensity))
        let contrast = max(0.75, min(1.05, settings.darkContrast))
        switch state.appearance {
        case .original:
            view.contentFilters = []
            view.backgroundColor = canvasBackground(defaultColor: VellumPalette.nsCanvas, inverted: false)
        case .vellum:
            let warm = CIFilter(name: "CIColorMatrix")
            warm?.setValue(CIVector(x: 1.0 - 0.035 * warmth, y: 0, z: 0, w: 0), forKey: "inputRVector")
            warm?.setValue(CIVector(x: 0, y: 1.0 - 0.067 * warmth, z: 0, w: 0), forKey: "inputGVector")
            warm?.setValue(CIVector(x: 0, y: 0, z: 1.0 - 0.141 * warmth, w: 0), forKey: "inputBVector")
            warm?.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputAVector")
            view.contentFilters = warm.map { [$0] } ?? []
            view.backgroundColor = canvasBackground(defaultColor: VellumPalette.nsCanvas, inverted: false)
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
            return inverted ? NSColor(srgbRed: 0.97, green: 0.97, blue: 0.97, alpha: 1.0) : NSColor(srgbRed: 0.04, green: 0.04, blue: 0.05, alpha: 1.0)
        case .warmCharcoal:
            return inverted ? NSColor(srgbRed: 0.91, green: 0.92, blue: 0.94, alpha: 1.0) : NSColor(srgbRed: 0.11, green: 0.10, blue: 0.09, alpha: 1.0)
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
        private var chromeTracker = ScrollChromeTracker()

        init(state: ReaderState) { self.state = state }

        deinit {
            for token in tokens { NotificationCenter.default.removeObserver(token) }
        }

        func beginRestore() {
            cancelRestoreWorkItems()
            chromeTracker.reset()
            restoreGeneration += 1
            isRestoring = true
        }

        func registerRestoreWorkItems(_ items: [DispatchWorkItem]) { restoreWorkItems = items }

        func cancelRestoreWorkItems() {
            for item in restoreWorkItems { item.cancel() }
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
                MainActor.assumeIsolated { if let self, !self.isRestoring { self.scheduleSettledStateSync() } }
            })
            tokens.append(center.addObserver(forName: .PDFViewPageChanged, object: view, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.isActiveTab, !self.isRestoring else { return }
                    self.pdfView?.updateScrollHUDImmediate()
                    self.syncCurrentPageImmediate()
                    self.scheduleSettledStateSync()
                }
            })
            if let scrollView = view.enclosingScrollView ?? view.subviews.compactMap({ $0 as? NSScrollView }).first {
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
                        if let ev = NSApp.currentEvent, (ev.type == .scrollWheel || ev.type == .leftMouseDragged), self.isRestoring {
                            self.cancelRestoreWorkItems()
                            self.isRestoring = false
                        }
                        guard !self.isRestoring else { return }
                        self.pdfView?.updateScrollHUDImmediate()
                        self.syncCurrentPageImmediate()
                        if let docView = scrollView.documentView,
                           let nextHidden = self.chromeTracker.update(
                               docHeight: docView.bounds.height,
                               visHeight: scrollView.contentView.bounds.height,
                               topInset: scrollView.contentInsets.top,
                               isFlipped: docView.isFlipped,
                               originY: scrollView.contentView.bounds.origin.y
                           ) {
                            self.onScrollChromeHiddenChanged?(nextHidden)
                        }
                        if self.state.selectionPopover != nil || self.state.editingAnnotation != nil {
                            self.state.dismissAnnotationPopovers()
                        }
                        self.scheduleSettledStateSync()
                    }
                })
            }
        }

        private func syncCurrentPageImmediate() {
            guard let view = pdfView, let doc = view.document, doc.pageCount > 0,
                  let page = view.page(for: NSPoint(x: view.bounds.midX, y: view.bounds.midY), nearest: true) ?? view.currentPage else { return }
            let idx = doc.index(for: page)
            if idx >= 0, idx < doc.pageCount, state.currentPageIndex != idx { state.currentPageIndex = idx }
        }

        private func scheduleSettledStateSync() {
            settleWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.flushSettledViewportState() } }
            settleWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
        }

        private func flushSettledViewportState() {
            guard !isRestoring, let view = pdfView else { return }
            syncCurrentPageImmediate()
            let pct = Int((view.scaleFactor * 100).rounded())
            if pct > 0 && state.scalePercent != pct { state.scalePercent = pct }
            state.saveCurrentPosition(immediate: false)
        }
    }
}
