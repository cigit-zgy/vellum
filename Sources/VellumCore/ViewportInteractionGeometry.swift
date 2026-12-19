import CoreGraphics
import Foundation

/// Shared Liquid Glass opacity clamping and normalized frost intensity SSOT.
public enum LiquidGlassMetrics {
    public static let minOpacity: Double = 0.15
    public static let maxOpacity: Double = 0.95

    public static func clampedOpacity(_ raw: Double) -> Double {
        raw.isFinite ? min(maxOpacity, max(minOpacity, raw)) : 0.82
    }

    public static func normalizedIntensity(_ raw: Double) -> Double {
        (clampedOpacity(raw) - minOpacity) / (maxOpacity - minOpacity)
    }
}

/// Pure viewport clamping, PDF destination sanitization, and Contact Sheet hero anchor math.
public enum ViewportOverlayGeometry {
    /// Clamps a floating popover or Hover Peek card inside `[0, containerSize.width] x [topInset, containerSize.height]`.
    /// Fixes narrow Split-View pane right-edge overflow by symmetrically centering whenever `overlaySize.width + 2*edgeMargin > containerSize.width`.
    public static func clampOverlayCenter(
        anchor: CGPoint,
        overlaySize: CGSize,
        containerSize: CGSize,
        topInset: CGFloat = 0,
        edgeMargin: CGFloat = 12,
        aboveGap: CGFloat = 18,
        belowGap: CGFloat? = nil
    ) -> CGPoint {
        let halfW = overlaySize.width * 0.5
        let halfH = overlaySize.height * 0.5
        let minX = halfW + edgeMargin
        let maxX = containerSize.width - halfW - edgeMargin
        let cx: CGFloat = (minX <= maxX)
            ? min(max(anchor.x, minX), maxX)
            : (containerSize.width * 0.5)

        let topLimit = topInset + edgeMargin + halfH
        let bottomLimit = containerSize.height - edgeMargin - halfH
        guard topLimit <= bottomLimit else {
            return CGPoint(x: cx, y: (topInset + containerSize.height) * 0.5)
        }

        let aboveY = anchor.y - halfH - aboveGap
        let belowY = anchor.y + halfH + (belowGap ?? aboveGap)
        let cy: CGFloat
        if aboveY >= topLimit {
            cy = min(aboveY, bottomLimit)
        } else if belowY <= bottomLimit {
            cy = max(belowY, topLimit)
        } else {
            cy = (topLimit + bottomLimit) * 0.5
        }
        return CGPoint(x: cx, y: cy)
    }

    /// Sanitizes PDF destinations carrying `kPDFDestinationUnspecifiedValue` (`NaN` / `Inf` / `/XYZ null`)
    /// so internal links, TOC chapters, and Command Palette jumps always land inside `pageBounds`.
    public static func sanitizeDestinationPoint(rawPoint: CGPoint, pageBounds: CGRect) -> CGPoint {
        let box = pageBounds.standardized
        let safeX: CGFloat = (rawPoint.x.isFinite && abs(rawPoint.x) < 1e7)
            ? min(max(rawPoint.x, box.minX), box.maxX)
            : box.minX
        let safeY: CGFloat = (rawPoint.y.isFinite && abs(rawPoint.y) < 1e7)
            ? min(max(rawPoint.y, box.minY), box.maxY)
            : box.maxY
        return CGPoint(x: safeX, y: safeY)
    }

    /// Normalized `[0.05, 0.95]^2` zoom anchor for Apple Preview-style Contact Sheet hero transitions.
    public static func clampedUnitAnchor(for rect: CGRect, in containerSize: CGSize) -> CGPoint {
        guard containerSize.width > 1, containerSize.height > 1 else {
            return CGPoint(x: 0.5, y: 0.5)
        }
        return CGPoint(
            x: min(0.95, max(0.05, rect.midX / containerSize.width)),
            y: min(0.95, max(0.05, rect.midY / containerSize.height))
        )
    }

    /// Computes a centered aspect-fitted rectangle inside `containerSize` used for Contact Sheet hero fallbacks.
    public static func centeredAspectFitRect(
        aspectRatio: CGFloat,
        maxWidth: CGFloat,
        maxHeight: CGFloat,
        in containerSize: CGSize
    ) -> CGRect {
        let safeRatio = max(0.2, aspectRatio)
        let w = min(maxWidth, maxHeight * safeRatio)
        let h = min(maxHeight, w / safeRatio)
        return CGRect(
            x: (containerSize.width - w) * 0.5,
            y: (containerSize.height - h) * 0.5,
            width: w,
            height: h
        )
    }

    /// Computes the left or right Split-View drop preview zone inside a reader window.
    public static func splitDropZoneRect(
        windowSize: CGSize,
        sidebarWidth: CGFloat,
        topInset: CGFloat,
        isLeftSide: Bool,
        padding: CGFloat = 14
    ) -> CGRect {
        let halfW = max(120, windowSize.width - sidebarWidth) * 0.5
        let zoneW = max(80, halfW - padding * 1.5)
        let zoneH = max(80, max(120, windowSize.height - topInset) - padding * 2)
        let minX = isLeftSide ? (sidebarWidth + padding) : (sidebarWidth + halfW + padding * 0.5)
        return CGRect(x: minX, y: topInset + padding, width: zoneW, height: zoneH)
    }
}

/// Pure layout specification for single and multi-item (<= 3 per row) Cross-Reference Hover Peek cards.
public enum HoverPeekCardLayout {
    public struct SingleSpec: Equatable, Sendable {
        public let imageSize: CGSize
        public let cardSize: CGSize
        public let center: CGPoint
        public let focusBandOffsetY: CGFloat
    }

    public struct MultiGridSpec: Equatable, Sendable {
        public let rows: [[Int]]
        public let gridWidth: CGFloat
        public let cellWidth: CGFloat
        public let rowImageHeights: [CGFloat]
        public let visibleContentHeight: CGFloat
        public let needsVerticalScroll: Bool
        public let cardSize: CGSize
        public let center: CGPoint
    }

    public static func single(
        imagePixelSize: CGSize,
        targetKind: HoverPeekTargetKind,
        focusRatioFromTop: CGFloat,
        anchor: CGPoint,
        paneSize: CGSize,
        topChromeHeight: CGFloat
    ) -> SingleSpec {
        let aspect = (imagePixelSize.width > 1 && imagePixelSize.height > 1)
            ? (imagePixelSize.width / imagePixelSize.height)
            : 1.65
        let headerH: CGFloat = 27
        let pad: CGFloat = 12
        let isFloat = (targetKind == .figure || targetKind == .table)
        let paneCapW = max(240, paneSize.width * 0.90 - pad)
        let naturalEqCapW = max(240, imagePixelSize.width * 1.72)
        let maxImgW = isFloat ? min(740, paneCapW) : min(600, min(paneCapW, naturalEqCapW))
        let maxImgH = min(isFloat ? 680 : 380, max(130, paneSize.height * (isFloat ? 0.78 : 0.60) - headerH - pad))
        let minImgH: CGFloat = targetKind == .equation ? 34 : 58

        let wIfMaxH = maxImgH * aspect
        let fitted: CGSize = (wIfMaxH <= maxImgW)
            ? CGSize(width: max(180, wIfMaxH), height: maxImgH)
            : CGSize(width: maxImgW, height: max(minImgH, maxImgW / max(0.22, aspect)))

        let cardSize = CGSize(width: fitted.width + pad, height: fitted.height + headerH + 8)
        let center = ViewportOverlayGeometry.clampOverlayCenter(
            anchor: anchor,
            overlaySize: cardSize,
            containerSize: paneSize,
            topInset: topChromeHeight,
            edgeMargin: 12,
            aboveGap: 20,
            belowGap: 20
        )
        let bandY = max(0, min(fitted.height - 16, fitted.height * focusRatioFromTop - 8))
        return SingleSpec(imageSize: fitted, cardSize: cardSize, center: center, focusBandOffsetY: bandY)
    }

    public static func multiGrid(
        items: [(size: CGSize, kind: HoverPeekTargetKind)],
        anchor: CGPoint,
        paneSize: CGSize,
        topChromeHeight: CGFloat
    ) -> MultiGridSpec {
        let rows = HoverPeekGeometry.partitionGridRows(count: items.count)
        let maxCols = max(1, rows.map(\.count).max() ?? 2)
        let outerPad: CGFloat = 10
        let cellGap: CGFloat = 8
        let topBarH: CGFloat = 26
        let cellHeaderH: CGFloat = 19

        let maxAllowedGridW = max(320, min(1120, paneSize.width * 0.94) - outerPad * 2)
        let idealCellW: CGFloat = maxCols == 2 ? 430 : 340
        let gridW = min(maxAllowedGridW, CGFloat(maxCols) * idealCellW + CGFloat(maxCols - 1) * cellGap)
        let baseCellW = max(140, (gridW - CGFloat(maxCols - 1) * cellGap) / CGFloat(maxCols))

        let rawRowImgHeights: [CGFloat] = rows.map { rowIndices in
            var rowMax: CGFloat = 80
            for idx in rowIndices where idx < items.count {
                let it = items[idx]
                let asp = (it.size.width > 1 && it.size.height > 1) ? (it.size.width / it.size.height) : 1.5
                let minH: CGFloat = it.kind == .equation ? 46 : 115
                let naturalH = min(390, max(minH, (baseCellW - 8) / max(0.28, asp)))
                if naturalH > rowMax { rowMax = naturalH }
            }
            return rowMax
        }

        let maxViewportCardH = max(240, min(820, paneSize.height * 0.84 - topChromeHeight * 0.35))
        let maxContentH = max(180, maxViewportCardH - topBarH - outerPad - 6)
        let chromePerRow = CGFloat(rows.count) * (cellHeaderH + 10) + CGFloat(max(0, rows.count - 1)) * cellGap
        let rawImgSum = rawRowImgHeights.reduce(0, +)
        let unscaledContentH = rawImgSum + chromePerRow

        let scaleDown: CGFloat = {
            guard unscaledContentH > maxContentH else { return 1.0 }
            let availImgSum = max(CGFloat(rows.count) * 115, maxContentH - chromePerRow)
            return max(0.50, min(1.0, availImgSum / max(1, rawImgSum)))
        }()

        let finalRowHeights = rawRowImgHeights.map { max(52, ($0 * scaleDown).rounded()) }
        let totalRowsContentH = finalRowHeights.reduce(0, +) + chromePerRow
        let visibleContentH = min(maxContentH, totalRowsContentH)
        let cardSize = CGSize(width: gridW + outerPad * 2, height: visibleContentH + topBarH + outerPad + 2)
        let center = ViewportOverlayGeometry.clampOverlayCenter(
            anchor: anchor,
            overlaySize: cardSize,
            containerSize: paneSize,
            topInset: topChromeHeight,
            edgeMargin: 12,
            aboveGap: 20,
            belowGap: 20
        )
        return MultiGridSpec(
            rows: rows,
            gridWidth: gridW,
            cellWidth: baseCellW,
            rowImageHeights: finalRowHeights,
            visibleContentHeight: visibleContentH,
            needsVerticalScroll: totalRowsContentH > maxContentH + 2,
            cardSize: cardSize,
            center: center
        )
    }
}

/// Column-aware phrase window calculator for multi-item cross-reference link hover (`Figs. 2–4`, `Eqs. (2) and (3)`).
/// Invariant under arbitrary non-zero `cropBox.origin`.
public struct LinkPhraseWindowGeometry: Equatable, Sendable {
    public let colMinX: CGFloat
    public let colMaxX: CGFloat
    public let expandedPhraseRect: CGRect
    public let prevLineTailRect: CGRect?
    public let nextLineHeadRect: CGRect?

    public static func midGutterProbeRect(linkBounds: CGRect, pageBounds: CGRect) -> CGRect {
        CGRect(
            x: pageBounds.midX - 5.0,
            y: max(pageBounds.minY, linkBounds.minY - 12.0),
            width: 10.0,
            height: 24.0
        )
    }

    public static func compute(
        linkBounds: CGRect,
        pageBounds: CGRect,
        hasEmptyMidGutter: Bool
    ) -> LinkPhraseWindowGeometry {
        let linkCrossesMid = linkBounds.minX < pageBounds.midX - 18.0 && linkBounds.maxX > pageBounds.midX + 18.0
        let isRightColumn = !linkCrossesMid && pageBounds.width >= 380 && linkBounds.minX >= pageBounds.midX - 6.0
        let isLeftColumn = !linkCrossesMid && pageBounds.width >= 380 && linkBounds.maxX <= pageBounds.midX + 6.0 && hasEmptyMidGutter

        let colMinX: CGFloat = isRightColumn ? (pageBounds.midX - 3.0) : pageBounds.minX
        let colMaxX: CGFloat = isLeftColumn ? min(pageBounds.maxX - 14.0, pageBounds.midX + 3.0) : (pageBounds.maxX - 14.0)

        let leftReach = max(colMinX, linkBounds.minX - 88.0)
        let rightReach = min(colMaxX, linkBounds.maxX + 88.0)
        let expanded = CGRect(
            x: leftReach,
            y: linkBounds.minY - 0.5,
            width: max(linkBounds.width + 4.0, rightReach - leftReach),
            height: linkBounds.height + 1.0
        )

        let lineH = max(8.0, min(14.5, linkBounds.height + 2.5))
        let prevTail: CGRect? = (linkBounds.minX - colMinX <= 62.0 && colMaxX > colMinX + 60.0)
            ? CGRect(x: max(colMinX, colMaxX - 82.0), y: linkBounds.maxY + 1.0, width: min(82.0, colMaxX - colMinX), height: lineH)
            : nil
        let nextHead: CGRect? = (colMaxX - linkBounds.maxX <= 62.0 && colMaxX > colMinX + 60.0)
            ? CGRect(
                x: colMinX,
                y: max(pageBounds.minY, linkBounds.minY - max(10.0, min(15.0, linkBounds.height + 3.0))),
                width: min(88.0, colMaxX - colMinX),
                height: lineH
            )
            : nil

        return LinkPhraseWindowGeometry(
            colMinX: colMinX,
            colMaxX: colMaxX,
            expandedPhraseRect: expanded,
            prevLineTailRect: prevTail,
            nextLineHeadRect: nextHead
        )
    }

    public func acceptsSibling(bounds: CGRect, anchorBounds: CGRect) -> Bool {
        bounds.maxX >= colMinX - 4.0
            && bounds.minX <= colMaxX + 4.0
            && abs(bounds.midY - anchorBounds.midY) <= 19.0
    }
}

/// Pure hysteresis tracker that auto-hides the top tab bar on intentional downward scroll
/// and reveals it on upward scroll or near page 1 top.
public struct ScrollChromeTracker: Equatable, Sendable {
    private var lastDistanceFromTop: CGFloat? = nil
    private var downwardAccum: CGFloat = 0
    private var upwardAccum: CGFloat = 0

    public init() {}

    public mutating func reset() {
        lastDistanceFromTop = nil
        downwardAccum = 0
        upwardAccum = 0
    }

    /// Returns `true` to hide top chrome, `false` to reveal top chrome, or `nil` when hysteresis holds current state.
    public mutating func update(
        docHeight: CGFloat,
        visHeight: CGFloat,
        topInset: CGFloat,
        isFlipped: Bool,
        originY: CGFloat
    ) -> Bool? {
        let scrollableSpan = max(0, docHeight - visHeight + topInset)
        let distanceFromTop: CGFloat = isFlipped ? (originY + topInset) : (scrollableSpan - originY)

        if scrollableSpan < 80 || distanceFromTop <= 24 {
            lastDistanceFromTop = distanceFromTop
            downwardAccum = 0
            upwardAccum = 0
            return false
        }
        guard let prev = lastDistanceFromTop else {
            lastDistanceFromTop = distanceFromTop
            return nil
        }
        let delta = distanceFromTop - prev
        lastDistanceFromTop = distanceFromTop
        guard abs(delta) >= 0.5 else { return nil }

        if delta > 0 {
            downwardAccum += delta
            upwardAccum = 0
            return (downwardAccum >= 40 && distanceFromTop > 64) ? true : nil
        } else {
            upwardAccum += -delta
            downwardAccum = 0
            return (upwardAccum >= 20) ? false : nil
        }
    }
}
