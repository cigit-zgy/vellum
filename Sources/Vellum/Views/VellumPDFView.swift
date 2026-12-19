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

            NSLayoutConstraint.activate([
                glass.leadingAnchor.constraint(equalTo: leadingAnchor),
                glass.trailingAnchor.constraint(equalTo: trailingAnchor),
                glass.topAnchor.constraint(equalTo: topAnchor),
                glass.bottomAnchor.constraint(equalTo: bottomAnchor),

                label.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 13 * sqrt(2)),
                label.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -13 * sqrt(2)),
                label.topAnchor.constraint(equalTo: content.topAnchor, constant: 7 * sqrt(2)),
                label.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -7 * sqrt(2))
            ])
        } else {
            addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 13 * sqrt(2)),
                label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -13 * sqrt(2)),
                label.topAnchor.constraint(equalTo: topAnchor, constant: 7 * sqrt(2)),
                label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7 * sqrt(2))
            ])
        }

        NSLayoutConstraint.activate([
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

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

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
            if enableGlass {
                fallbackBackdrop.state = .active
                fallbackBackdrop.material = clamped < 0.45 ? .popover : .hudWindow
            } else {
                fallbackBackdrop.state = .inactive
                fallbackBackdrop.material = .windowBackground
            }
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

/// Custom PDFView subclass implementing Preview-style drag-and-drop, async SyncTeX jump,
/// PDF Expert floating selection/edit bubbles with per-quad hit-testing, area-box drawing,
/// and native 120Hz bottom-right scroll page HUD.
public final class InteractivePDFView: PDFView {
    var onExplicitNavigation: (() -> Void)?
    /// Focuses this pane in Split View; mouse events bypass SwiftUI tap gestures.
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
            if !isAreaSelectionMode {
                clearRubberBand()
            }
            window?.invalidateCursorRects(for: self)
        }
    }
    public var areaStrokeColor: NSColor = AnnotationColor.cyan.nsColor(alpha: 0.95)

    let scrollHUD = NativeScrollPageHUD(frame: .zero)

    private var areaDragStart: NSPoint?
    private var areaDragCurrent: NSPoint?
    private var rubberBandLayer: CAShapeLayer?
    private var mouseDownPoint: NSPoint?
    private var pendingLinkDestination: PDFDestination?
    private var pageAtMouseDown: PDFPage?
    private var scrollOriginAtMouseDown: NSPoint?
    private var hoverTrackingArea: NSTrackingArea?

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

    public override func resetCursorRects() {
        super.resetCursorRects()
        if isAreaSelectionMode {
            addCursorRect(bounds, cursor: .crosshair)
        }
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
        onDropPDF?(url)
        return true
    }

    private func extractPDFURL(from info: any NSDraggingInfo) -> URL? {
        guard let items = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [
            .urlReadingFileURLsOnly: true
        ]) as? [URL] else { return nil }
        return items.first { VellumDocumentKind.from(url: $0) != nil }
    }

    // MARK: Hover Peek Tracking (#1 Cross-Reference & Citation Hover Peek)

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    public override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        guard !isAreaSelectionMode, document != nil else {
            onLinkHoverPeek?(nil, nil, nil, [], .zero)
            return
        }
        let locInView = convert(event.locationInWindow, from: nil)
        if let hit = internalLinkHit(atViewPoint: locInView) {
            onLinkHoverPeek?(hit.destination, hit.linkText, hit.exactText, hit.siblingLinks, toSwiftUIPoint(locInView))
        } else {
            onLinkHoverPeek?(nil, nil, nil, [], .zero)
        }
    }

    public override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onLinkHoverPeek?(nil, nil, nil, [], .zero)
    }

    private static func resolveAnnotationDestination(_ annot: PDFAnnotation) -> PDFDestination? {
        if let direct = annot.destination, direct.page != nil {
            return direct
        }
        if let goTo = annot.action as? PDFActionGoTo, goTo.destination.page != nil {
            return goTo.destination
        }
        return nil
    }

    private func internalLinkHit(
        atViewPoint viewPoint: NSPoint
    ) -> (destination: PDFDestination, linkText: String?, exactText: String?, siblingLinks: [HoverPeekSiblingLink])? {
        guard let page = page(for: viewPoint, nearest: false) else { return nil }
        let ptOnPage = convert(viewPoint, to: page)
        let allAnnotations = page.annotations
        for annot in allAnnotations.reversed() {
            let subtype = (annot.type ?? "").lowercased()
            guard subtype == "link" || subtype.hasSuffix("link") else { continue }
            guard annot.bounds.insetBy(dx: -3.5, dy: -3.5).contains(ptOnPage) else { continue }
            guard let dest = Self.resolveAnnotationDestination(annot) else { continue }

            let exactText = page.selection(for: annot.bounds)?.string
            let pb = page.bounds(for: displayBox)

            // Detect whether page is two-column vs single-column around this link
            let linkCrossesMid = annot.bounds.minX < pb.midX - 18.0 && annot.bounds.maxX > pb.midX + 18.0
            let isRightColumn = !linkCrossesMid && pb.width >= 380 && annot.bounds.minX >= pb.midX - 6.0
            let isLeftColumn = !linkCrossesMid && pb.width >= 380 && annot.bounds.maxX <= pb.midX + 6.0 &&
                (page.selection(for: CGRect(x: pb.midX - 5.0, y: max(pb.minY, annot.bounds.minY - 12.0), width: 10.0, height: 24.0))?.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)

            let colMinX: CGFloat = isRightColumn ? (pb.midX - 3.0) : pb.minX
            let colMaxX: CGFloat = isLeftColumn ? min(pb.maxX - 14.0, pb.midX + 3.0) : (pb.maxX - 14.0)

            // Expand BOTH left (-88pt) AND right (+88pt) so multi-item phrases ("Figs. 2–4", "Fig. 2 and 4",
            // "Equations (2) and (3)", "Fig. 2 and Table 1") are captured regardless of which token is hovered!
            let leftReach = max(colMinX, annot.bounds.minX - 88.0)
            let rightReach = min(colMaxX, annot.bounds.maxX + 88.0)
            let expanded = CGRect(
                x: leftReach,
                y: annot.bounds.minY - 0.5,
                width: max(annot.bounds.width + 4.0, rightReach - leftReach),
                height: annot.bounds.height + 1.0
            )
            var linkText = page.selection(for: expanded)?.string ?? exactText

            // Prepend previous line tail if link sits near left column edge (e.g. "Figs. 2 and\n4")
            if annot.bounds.minX - colMinX <= 62.0 && colMaxX > colMinX + 60.0 {
                let prevLineTail = CGRect(
                    x: max(colMinX, colMaxX - 82.0),
                    y: annot.bounds.maxY + 1.0,
                    width: min(82.0, colMaxX - colMinX),
                    height: max(8.0, min(14.5, annot.bounds.height + 2.5))
                )
                if let prevStr = page.selection(for: prevLineTail)?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !prevStr.isEmpty {
                    linkText = prevStr + " " + (linkText ?? "")
                }
            }

            // Append next line head if link sits near right column edge (e.g. "Figs. 2\nand 4")
            if colMaxX - annot.bounds.maxX <= 62.0 && colMaxX > colMinX + 60.0 {
                let nextLineHead = CGRect(
                    x: colMinX,
                    y: max(pb.minY, annot.bounds.minY - max(10.0, min(15.0, annot.bounds.height + 3.0))),
                    width: min(88.0, colMaxX - colMinX),
                    height: max(8.0, min(14.5, annot.bounds.height + 2.5))
                )
                if let nextStr = page.selection(for: nextLineHead)?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !nextStr.isEmpty {
                    linkText = (linkText ?? "") + " " + nextStr
                }
            }

            // Collect sibling internal link destinations on the same phrase/wrapped line within the active column
            var siblings: [HoverPeekSiblingLink] = []
            for other in allAnnotations where other !== annot {
                let st = (other.type ?? "").lowercased()
                guard st == "link" || st.hasSuffix("link") else { continue }
                guard other.bounds.maxX >= colMinX - 4.0 && other.bounds.minX <= colMaxX + 4.0 else { continue }
                guard abs(other.bounds.midY - annot.bounds.midY) <= 19.0 else { continue }
                guard let oDest = Self.resolveAnnotationDestination(other) else { continue }
                if let oText = page.selection(for: other.bounds)?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !oText.isEmpty {
                    siblings.append(HoverPeekSiblingLink(exactText: oText, destination: oDest))
                }
            }

            return (dest, linkText, exactText, siblings)
        }
        return nil
    }

    private func internalLinkDestination(atViewPoint viewPoint: NSPoint) -> PDFDestination? {
        internalLinkHit(atViewPoint: viewPoint)?.destination
    }

    private func currentScrollOrigin() -> NSPoint? {
        let sv = enclosingScrollView ?? subviews.compactMap({ $0 as? NSScrollView }).first
        return sv?.contentView.bounds.origin
    }

    /// Sanitizes PDF destinations that carry `kPDFDestinationUnspecifiedValue` (`Inf` / `NaN` / `/XYZ null`)
    /// so `go(to:)` reliably jumps to the target page & anchor 100% of the time.
    private func navigateReliably(to rawDest: PDFDestination) {
        guard let targetPage = rawDest.page else { return }
        let tb = targetPage.bounds(for: displayBox)
        let rawPt = rawDest.point
        let safeX: CGFloat = (rawPt.x.isFinite && abs(rawPt.x) < 1e7)
            ? min(max(rawPt.x, tb.minX), tb.maxX)
            : tb.minX
        let safeY: CGFloat = (rawPt.y.isFinite && abs(rawPt.y) < 1e7)
            ? min(max(rawPt.y, tb.minY), tb.maxY)
            : tb.maxY
        let cleanDest = PDFDestination(page: targetPage, at: NSPoint(x: safeX, y: safeY))
        onExplicitNavigation?()
        go(to: cleanDest)
        updateScrollHUDImmediate()
    }

    // MARK: Mouse Interactions

    public override func mouseDown(with event: NSEvent) {
        onActivate?()
        onLinkHoverPeek?(nil, nil, nil, [], .zero)
        let locInView = convert(event.locationInWindow, from: nil)
        mouseDownPoint = locInView
        pageAtMouseDown = currentPage
        scrollOriginAtMouseDown = currentScrollOrigin()
        let hitDest = internalLinkDestination(atViewPoint: locInView)
        pendingLinkDestination = hitDest
        if hitDest != nil {
            onWillNavigateLink?()
        }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == [.command, .shift], let doc = document {
            if let page = page(for: locInView, nearest: true) {
                let pageIdx = doc.index(for: page)
                let pt = convert(locInView, to: page)
                let pageBounds = page.bounds(for: displayBox)
                // Normalize against a non-zero crop box origin before SyncTeX's top-left flip.
                let local = NSPoint(x: pt.x - pageBounds.minX, y: pt.y - pageBounds.minY)
                onSyncTeXClick?(pageIdx, local, pageBounds.height)
                return
            }
        }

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

        let movedDist: CGFloat = {
            guard let down = mouseDownPoint else { return 0 }
            return hypot(locInView.x - down.x, locInView.y - down.y)
        }()
        let capturedLinkDest = pendingLinkDestination ?? (movedDist < 6 ? internalLinkDestination(atViewPoint: locInView) : nil)
        pendingLinkDestination = nil

        // Guarantee 100% reliable internal cross-reference jump whenever PDFKit's built-in handler skipped navigation
        // (e.g. edge tolerance clicks, `/XYZ null` Inf/NaN destination points, or overlapping text highlights).
        if movedDist < 6, let linkDest = capturedLinkDest {
            let afterScroll = currentScrollOrigin()
            let pageChanged = (currentPage !== pageAtMouseDown)
            let scrollMoved = abs((afterScroll?.y ?? 0) - (scrollOriginAtMouseDown?.y ?? 0)) > 3.5 ||
                abs((afterScroll?.x ?? 0) - (scrollOriginAtMouseDown?.x ?? 0)) > 3.5
            if !pageChanged && !scrollMoved {
                navigateReliably(to: linkDest)
            }
            onDismissPopovers?()
            return
        }

        if movedDist < 6, let page = page(for: locInView, nearest: false) {
            let ptOnPage = convert(locInView, to: page)
            // Accurate per-quad hit test (clicking whitespace between multi-line quads won't falsely trigger)
            if let hit = page.annotations.reversed().first(where: { annot in
                AnnotationEngine.hitTest(annotation: annot, atPagePoint: ptOnPage, tolerance: 4.5)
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

    public func makeCoordinator() -> Coordinator {
        Coordinator(state: state)
    }

    public func makeNSView(context: Context) -> InteractivePDFView {
        let view = InteractivePDFView()
        view.autoScales = true
        view.minScaleFactor = 0.25
        view.maxScaleFactor = 8.0
        view.displaysPageBreaks = true
        view.pageShadowsEnabled = true
        // Zero horizontal margins so fit-width maximizes PDF display flush on both left & right edges.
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
        DispatchQueue.main.async { [weak state] in
            state?.pdfViewAttachToken += 1
        }
        return view
    }

    public func updateNSView(_ view: InteractivePDFView, context: Context) {
        // Dynamically rebind coordinator & closures if SwiftUI ever reuses the view for another ReaderState
        if context.coordinator.state !== state {
            context.coordinator.state.saveCurrentPosition(immediate: true)
            context.coordinator.cancelTimers()
            context.coordinator.state = state
            bindCallbacks(on: view, coordinator: context.coordinator)
            context.coordinator.lastAppearanceKey = nil
        }
        if state.pdfView !== view {
            state.pdfView = view
        }
        view.onActivate = onActivate
        context.coordinator.isActiveTab = isActiveTab
        context.coordinator.onScrollChromeHiddenChanged = onScrollChromeHiddenChanged
        if view.isHidden != !isActiveTab {
            view.isHidden = !isActiveTab
        }
        applyScrollInsets(to: view, top: topContentInset)

        if view.isAreaSelectionMode != state.isAreaSelectionMode {
            view.isAreaSelectionMode = state.isAreaSelectionMode
        }
        view.areaStrokeColor = settings.defaultAnnotationColor.nsColor(alpha: 0.95)

        if view.displayMode != state.displayLayout.pdfDisplayMode {
            let snap = state.captureViewportSnapshot()
            view.displayMode = state.displayLayout.pdfDisplayMode
            if let snap {
                restoreViewport(snap, in: view)
            }
        }

        applyAppearanceIfNeeded(to: view, coordinator: context.coordinator)
        applyHUDStyleIfNeeded(to: view, coordinator: context.coordinator)

        if view.document !== state.document {
            let restore = state.pendingRestorePosition
            state.pendingRestorePosition = nil
            let deferredSearch = state.pendingSearchAfterDocumentAttach
            state.pendingSearchAfterDocumentAttach = nil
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

            if let query = deferredSearch, !query.isEmpty {
                // Defer out of the view update and keep the restored viewport in place.
                DispatchQueue.main.async { [weak state] in
                    state?.performSearch(query, moveToFirstHit: false)
                }
            }

            let coordinator = context.coordinator
            let generation = coordinator.restoreGeneration
            if let restore {
                let firstPass = DispatchWorkItem { [weak view, weak coordinator] in
                    Task { @MainActor in
                        guard let view, let coordinator, coordinator.restoreGeneration == generation, coordinator.isRestoring else { return }
                        self.restoreViewport(restore, in: view)
                        self.syncMetrics(from: view, into: coordinator.state)
                    }
                }
                let settlePass = DispatchWorkItem { [weak view, weak coordinator] in
                    Task { @MainActor in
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
                    Task { @MainActor in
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
        view.onDropPDF = { [weak coordinator] url in
            Task { @MainActor in
                coordinator?.state.openFile(url)
            }
        }
        view.onSyncTeXClick = { [weak coordinator] pageIdx, pt, height in
            Task { @MainActor in
                guard let state = coordinator?.state, let url = state.fileURL else { return }
                let capturedCanonical = state.canonicalFilePath
                let s = AppSettings.shared
                let loc = await SyncTeXService.inverseSearchAsync(
                    pdfURL: url,
                    pageIndex: pageIdx,
                    pagePoint: pt,
                    pageHeight: height
                )
                // Re-verify document didn't change while async synctex ran
                guard state.canonicalFilePath == capturedCanonical else { return }
                if let loc {
                    let msg = SyncTeXService.openInEditor(loc, preferred: s.syncTeXEditor, english: s.isEnglish)
                    state.showToast(msg)
                } else {
                    state.showToast(s.t("未找到对应的源码映射文件", "No matching SyncTeX file or binary found"))
                }
            }
        }
        view.onTextSelectionPopover = { [weak coordinator] selection, anchor in
            Task { @MainActor in
                guard let state = coordinator?.state else { return }
                state.editingAnnotation = nil
                state.selectionPopover = SelectionPopoverContext(selection: selection, anchorPoint: anchor)
            }
        }
        view.onAnnotationClicked = { [weak coordinator] annot, page, anchor in
            Task { @MainActor in
                guard let state = coordinator?.state, let kind = AnnotationKind.from(annotation: annot) else { return }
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
        view.onAreaRectDrawn = { [weak coordinator] page, rect, anchor in
            Task { @MainActor in
                coordinator?.state.addRectangleAnnotation(page: page, rect: rect, anchorPoint: anchor)
            }
        }
        view.onDismissPopovers = { [weak coordinator] in
            Task { @MainActor in
                coordinator?.state.dismissAnnotationPopovers()
            }
        }
        view.onLinkHoverPeek = { [weak coordinator] dest, linkText, exactText, siblings, anchor in
            Task { @MainActor in
                coordinator?.state.updateHoverPeek(
                    for: dest,
                    linkText: linkText,
                    exactLinkText: exactText,
                    siblingLinks: siblings,
                    anchorPoint: anchor
                )
            }
        }
        view.onWillNavigateLink = { [weak coordinator] in
            Task { @MainActor in
                coordinator?.state.recordJumpAnchorBeforeNavigation()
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

    private func syncMetrics(from view: PDFView, into targetState: ReaderState) {
        guard let doc = view.document else { return }
        let centerPt = NSPoint(x: view.bounds.midX, y: view.bounds.midY)
        if let page = view.page(for: centerPt, nearest: true) ?? view.currentPage {
            let idx = doc.index(for: page)
            if targetState.currentPageIndex != idx {
                targetState.currentPageIndex = idx
            }
        }
        let pct = Int((view.scaleFactor * 100).rounded())
        if pct > 0 && targetState.scalePercent != pct {
            targetState.scalePercent = pct
        }
    }

    private func applyScrollInsets(to view: PDFView, top: CGFloat) {
        guard let scrollView = view.enclosingScrollView ?? view.subviews.compactMap({ $0 as? NSScrollView }).first else {
            return
        }
        // Keep overlay scroller style even with an external mouse so no 15pt right gutter is reserved.
        if scrollView.scrollerStyle != .overlay {
            scrollView.scrollerStyle = .overlay
            scrollView.autohidesScrollers = true
            scrollView.tile()
        }
        if scrollView.automaticallyAdjustsContentInsets {
            scrollView.automaticallyAdjustsContentInsets = false
        }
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
        // Live visual feedback when user tweaks Liquid Glass controls in Preferences.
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
        // Preview's own canvas colour, in step with the light/dark appearance.
        let previewCanvas = VellumPalette.nsCanvas

        switch state.appearance {
        case .original:
            view.contentFilters = []
            view.backgroundColor = canvasBackground(defaultColor: previewCanvas, inverted: false)
        case .vellum:
            let rGain = 1.0 - (0.035 * warmth)
            let gGain = 1.0 - (0.067 * warmth)
            let bGain = 1.0 - (0.141 * warmth)
            let warm = CIFilter(name: "CIColorMatrix")
            warm?.setValue(CIVector(x: rGain, y: 0, z: 0, w: 0), forKey: "inputRVector")
            warm?.setValue(CIVector(x: 0, y: gGain, z: 0, w: 0), forKey: "inputGVector")
            warm?.setValue(CIVector(x: 0, y: 0, z: bGain, w: 0), forKey: "inputBVector")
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
        // Force immediate repaint when user drags warmth/contrast or switches paper mode in Preferences.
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

        func beginRestore() {
            cancelRestoreWorkItems()
            restoreGeneration += 1
            isRestoring = true
        }

        func registerRestoreWorkItems(_ items: [DispatchWorkItem]) {
            restoreWorkItems = items
        }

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

        init(state: ReaderState) {
            self.state = state
        }

        deinit {
            let center = NotificationCenter.default
            for token in tokens {
                center.removeObserver(token)
            }
        }

        func detach() {
            cancelTimers()
            let center = NotificationCenter.default
            for token in tokens {
                center.removeObserver(token)
            }
            tokens.removeAll()
        }

        func attach(to view: InteractivePDFView) {
            detach()
            self.pdfView = view
            let center = NotificationCenter.default

            tokens.append(center.addObserver(forName: .PDFViewScaleChanged, object: view, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if !self.isRestoring {
                        self.scheduleSettledStateSync()
                    }
                }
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
                        guard let scrollView else { return }
                        if scrollView.scrollerStyle != .overlay {
                            scrollView.scrollerStyle = .overlay
                            scrollView.autohidesScrollers = true
                            scrollView.tile()
                        }
                    }
                })
                scrollView.contentView.postsBoundsChangedNotifications = true
                tokens.append(center.addObserver(forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, self.isActiveTab else { return }
                        // If user scrolls manually during restore window, yield to user immediately
                        if let event = NSApp.currentEvent, event.type == .scrollWheel || event.type == .leftMouseDragged {
                            if self.isRestoring {
                                self.cancelRestoreWorkItems()
                                self.isRestoring = false
                            }
                        }
                        guard !self.isRestoring else { return }

                        self.pdfView?.updateScrollHUDImmediate()
                        self.syncCurrentPageImmediate()
                        self.handleScrollChromeDirection(in: scrollView)
                        if self.state.selectionPopover != nil || self.state.editingAnnotation != nil {
                            self.state.dismissAnnotationPopovers()
                        }
                        self.scheduleSettledStateSync()
                    }
                })
            }
        }

        /// Detects intentional downward vs upward PDF scrolling (independent of NSView flippedness)
        /// to smoothly auto-hide the top tab bar when reading down and reveal it when scrolling up.
        private func handleScrollChromeDirection(in scrollView: NSScrollView) {
            guard let docView = scrollView.documentView else { return }
            let docHeight = docView.bounds.height
            let visHeight = scrollView.contentView.bounds.height
            let topInset = scrollView.contentInsets.top
            let scrollableSpan = max(0, docHeight - visHeight + topInset)
            let isFlipped = docView.isFlipped
            let originY = scrollView.contentView.bounds.origin.y
            let distanceFromTop: CGFloat = isFlipped
                ? (originY + topInset)
                : (scrollableSpan - originY)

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
                if downwardScrollAccum >= 40 && distanceFromTop > 64 {
                    onScrollChromeHiddenChanged?(true)
                }
            } else {
                upwardScrollAccum += -delta
                downwardScrollAccum = 0
                if upwardScrollAccum >= 20 {
                    onScrollChromeHiddenChanged?(false)
                }
            }
        }

        /// Updates `state.currentPageIndex` immediately during PDF scrolling so the left thumbnail
        /// strip scrolls smoothly in real time alongside the document.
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
                Task { @MainActor in
                    self?.flushSettledViewportState()
                }
            }
            settleWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
        }

        private func flushSettledViewportState() {
            guard !isRestoring, let view = pdfView, let doc = view.document else { return }
            let centerPt = NSPoint(x: view.bounds.midX, y: view.bounds.midY)
            if let page = view.page(for: centerPt, nearest: true) ?? view.currentPage {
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
