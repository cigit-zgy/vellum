import AppKit
import Foundation
import PDFKit

// MARK: - Annotation Domain Models

public enum AnnotationKind: String, CaseIterable, Identifiable, Sendable {
    case highlight, underline, strikeOut, rectangle
    public var id: String { rawValue }

    public var pdfSubtype: PDFAnnotationSubtype {
        switch self {
        case .highlight: return .highlight
        case .underline: return .underline
        case .strikeOut: return .strikeOut
        case .rectangle: return .square
        }
    }

    public var iconName: String {
        switch self {
        case .highlight: return "highlighter"
        case .underline: return "underline"
        case .strikeOut: return "strikethrough"
        case .rectangle: return "rectangle.dashed"
        }
    }

    public func label(english: Bool) -> String {
        switch self {
        case .highlight: return english ? "Highlight" : "荧光高亮"
        case .underline: return english ? "Underline" : "下划线"
        case .strikeOut: return english ? "Strikethrough" : "删除线"
        case .rectangle: return english ? "Area Box" : "区域框选"
        }
    }

    public var isTextMarkup: Bool { self != .rectangle }

    public static func from(annotation: PDFAnnotation) -> AnnotationKind? {
        switch annotation.type {
        case "Highlight": return .highlight
        case "Underline": return .underline
        case "StrikeOut": return .strikeOut
        case "Square":    return .rectangle
        default:          return nil
        }
    }
}

public struct AnnotationItem: Identifiable {
    public let id: String
    public let pageIndex: Int
    public let pageLabel: String
    public let kind: AnnotationKind
    public let color: AnnotationColor
    public let quotedText: String
    public let noteText: String
    public let bounds: CGRect
    public let annotation: PDFAnnotation
    public let page: PDFPage
}

public struct SelectionPopoverContext {
    public let selection: PDFSelection
    public let anchorPoint: CGPoint
    public init(selection: PDFSelection, anchorPoint: CGPoint) {
        self.selection = selection
        self.anchorPoint = anchorPoint
    }
}

public struct SelectedAnnotationContext: Equatable {
    public let annotation: PDFAnnotation
    public let page: PDFPage
    public let kind: AnnotationKind
    public var color: AnnotationColor

    public init(annotation: PDFAnnotation, page: PDFPage, kind: AnnotationKind, color: AnnotationColor) {
        self.annotation = annotation
        self.page = page
        self.kind = kind
        self.color = color
    }

    public static func == (lhs: SelectedAnnotationContext, rhs: SelectedAnnotationContext) -> Bool {
        ObjectIdentifier(lhs.annotation) == ObjectIdentifier(rhs.annotation)
            && ObjectIdentifier(lhs.page) == ObjectIdentifier(rhs.page)
            && lhs.kind == rhs.kind
            && lhs.color == rhs.color
    }
}

public struct ExistingAnnotationContext {
    public let annotation: PDFAnnotation
    public let page: PDFPage
    public let kind: AnnotationKind
    public let color: AnnotationColor
    public let anchorPoint: CGPoint
    public var openNoteEditor: Bool = false

    public init(
        annotation: PDFAnnotation,
        page: PDFPage,
        kind: AnnotationKind,
        color: AnnotationColor,
        anchorPoint: CGPoint,
        openNoteEditor: Bool = false
    ) {
        self.annotation = annotation
        self.page = page
        self.kind = kind
        self.color = color
        self.anchorPoint = anchorPoint
        self.openNoteEditor = openNoteEditor
    }
}

/// Algebraic reversible page annotation diff:
/// - Add: `removed = []`, `added = [a]`
/// - Remove: `removed = [a]`, `added = []`
/// - Venn-merge / Resize: `removed = oldCluster`, `added = [merged]`
public struct PageAnnotationMutation {
    public let page: PDFPage
    public let removed: [PDFAnnotation]
    public let added: [PDFAnnotation]

    public init(page: PDFPage, removed: [PDFAnnotation], added: [PDFAnnotation]) {
        self.page = page
        self.removed = removed
        self.added = added
    }

    /// Exact inverse: removes `added` and restores `removed`.
    public func revert() {
        for a in added { page.removeAnnotation(a) }
        for r in removed { page.addAnnotation(r) }
    }
}

public struct DocumentUndoEntry {
    public let generation: Int
    public let payload: Payload

    public init(generation: Int, payload: Payload) {
        self.generation = generation
        self.payload = payload
    }

    public enum Payload {
        case annotationMutation([PageAnnotationMutation])
        case modifiedAnnotation(
            annotation: PDFAnnotation,
            oldColor: NSColor,
            oldInterior: NSColor?,
            oldType: String?,
            oldContents: String?
        )
        case documentSnapshot(Data, bookmarkIndexMap: [UUID: Int])
    }
}

// MARK: - Custom Markup Renderer

public final class VellumMarkupAnnotation: PDFAnnotation {
    public override func draw(with box: PDFDisplayBox, in context: CGContext) {
        let rects = AnnotationEngine.quadRectsInPageSpace(for: self)
        guard !rects.isEmpty else {
            super.draw(with: box, in: context)
            return
        }

        context.saveGState()
        if let page {
            let boxOrigin = page.bounds(for: box).origin
            if boxOrigin != .zero { context.translateBy(x: -boxOrigin.x, y: -boxOrigin.y) }
        }

        switch type {
        case "Highlight":
            context.setBlendMode(.multiply)
            context.setFillColor(color.cgColor)
            let crop = page?.bounds(for: box)
            for raw in rects {
                var rect = AnnotationEngine.paddedHighlightRect(raw)
                if let crop { rect = rect.intersection(crop) }
                let radius = min(5.0, min(rect.width, rect.height) * 0.35)
                context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
                context.fillPath()
            }
        case "Underline", "StrikeOut":
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(1.8)
            context.setLineCap(.round)
            let isStrike = (type == "StrikeOut")
            for rect in rects {
                let y = isStrike ? rect.midY : rect.minY + 1.0
                context.move(to: CGPoint(x: rect.minX, y: y))
                context.addLine(to: CGPoint(x: rect.maxX, y: y))
            }
            context.strokePath()
        default:
            context.restoreGState()
            super.draw(with: box, in: context)
            return
        }
        context.restoreGState()
    }
}

// MARK: - Annotation Engine (O(N log N) Sweep-Line Venn Union + Unified Clustering)

public enum AnnotationEngine {
    public static func paddedHighlightRect(_ raw: CGRect) -> CGRect {
        raw.insetBy(dx: -1.4, dy: -max(1.0, raw.height * 0.08))
    }

    public static func quadRectsInPageSpace(for annot: PDFAnnotation) -> [CGRect] {
        guard let quads = annot.quadrilateralPoints, quads.count >= 4 else { return [annot.bounds] }
        var result: [CGRect] = []
        result.reserveCapacity(quads.count / 4)
        var idx = 0
        while idx + 3 < quads.count {
            let p0 = quads[idx].pointValue
            let p1 = quads[idx + 1].pointValue
            let p2 = quads[idx + 2].pointValue
            let p3 = quads[idx + 3].pointValue
            let minX = min(min(p0.x, p1.x), min(p2.x, p3.x))
            let maxX = max(max(p0.x, p1.x), max(p2.x, p3.x))
            let minY = min(min(p0.y, p1.y), min(p2.y, p3.y))
            let maxY = max(max(p0.y, p1.y), max(p2.y, p3.y))
            result.append(CGRect(
                x: annot.bounds.minX + minX,
                y: annot.bounds.minY + minY,
                width: max(1, maxX - minX),
                height: max(1, maxY - minY)
            ))
            idx += 4
        }
        return result
    }

    public static func selectionFrameRect(for annot: PDFAnnotation) -> CGRect {
        if let kind = AnnotationKind.from(annotation: annot), kind.isTextMarkup {
            let rects = quadRectsInPageSpace(for: annot)
            if let first = rects.first {
                return rects.dropFirst().reduce(first) { $0.union($1) }.insetBy(dx: -2.0, dy: -2.0)
            }
        }
        return annot.bounds.standardized
    }

    public static func dashedSelectionRectsInPageSpace(for annot: PDFAnnotation) -> [CGRect] {
        guard let kind = AnnotationKind.from(annotation: annot), kind.isTextMarkup else {
            return [annot.bounds.standardized]
        }
        let rawQuads = mergeLineRects(quadRectsInPageSpace(for: annot))
        let source = rawQuads.isEmpty ? [annot.bounds.standardized] : rawQuads
        return source.map { raw in
            kind == .highlight ? paddedHighlightRect(raw) : raw.insetBy(dx: -1.5, dy: -1.5)
        }
    }

    public static func extractQuotedText(for annot: PDFAnnotation, on page: PDFPage) -> String {
        guard let kind = AnnotationKind.from(annotation: annot), kind.isTextMarkup else { return "" }
        let quads = quadRectsInPageSpace(for: annot)
        let pieces = quads.isEmpty
            ? [page.selection(for: annot.bounds)?.string].compactMap { $0 }
            : quads.compactMap { page.selection(for: $0.insetBy(dx: 0, dy: $0.height * 0.2))?.string }
        return pieces.joined(separator: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func hitTest(annotation: PDFAnnotation, atPagePoint pt: NSPoint, tolerance: CGFloat = 4.0) -> Bool {
        guard let kind = AnnotationKind.from(annotation: annotation) else { return false }
        if kind.isTextMarkup {
            return quadRectsInPageSpace(for: annotation).contains { $0.insetBy(dx: -tolerance, dy: -tolerance).contains(pt) }
        }
        return annotation.bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(pt)
    }

    public static func lineRectsOverlapOrTouch(_ a: CGRect, _ b: CGRect, horizontalTolerance: CGFloat = 3.5) -> Bool {
        let minH = min(a.height, b.height)
        guard minH > 0.5 else { return false }
        let vOverlap = min(a.maxY, b.maxY) - max(a.minY, b.minY)
        guard vOverlap >= minH * 0.35 else { return false }
        return a.minX <= b.maxX + horizontalTolerance && b.minX <= a.maxX + horizontalTolerance
    }

    public static func quadSetsOverlapOrTouch(_ lhs: [CGRect], _ rhs: [CGRect], horizontalTolerance: CGFloat = 3.5) -> Bool {
        for a in lhs {
            for b in rhs {
                if lineRectsOverlapOrTouch(a, b, horizontalTolerance: horizontalTolerance) { return true }
            }
        }
        return false
    }

    /// O(N log N) sweep-line Venn-diagram union of text-line quads.
    /// Invariants:
    /// - Deterministic & commutative (invariant to input permutation)
    /// - Idempotent (`mergeLineRects(mergeLineRects(R)) == mergeLineRects(R)`)
    /// - Coverage-conserving (`∀r ∈ valid(R), ∃m ∈ out: r ⊆ m`)
    /// - Reading-order sorted (top-to-bottom by `midY`, then left-to-right by `minX`)
    public static func mergeLineRects(_ rects: [CGRect], horizontalTolerance: CGFloat = 3.5) -> [CGRect] {
        let valid = rects.filter { !$0.isNull && !$0.isEmpty && $0.width > 0.5 && $0.height > 0.5 }
        guard !valid.isEmpty else { return [] }

        // Deterministic total order by maxY descending -> enables O(N) sweep retiring bands strictly above current rect.
        let sorted = valid.sorted { a, b in
            if a.maxY != b.maxY { return a.maxY > b.maxY }
            if a.minX != b.minX { return a.minX < b.minX }
            if a.minY != b.minY { return a.minY < b.minY }
            return a.maxX < b.maxX
        }

        struct Band {
            var minY: CGFloat
            var maxY: CGFloat
            var rects: [CGRect]
        }

        var activeBands: [Band] = []
        var finishedBands: [Band] = []
        finishedBands.reserveCapacity(sorted.count)

        for rect in sorted {
            // Retire bands strictly above `rect` (cannot overlap `rect` or any later rect).
            var keepIdx = 0
            for i in activeBands.indices {
                if activeBands[i].minY >= rect.maxY {
                    finishedBands.append(activeBands[i])
                } else {
                    if keepIdx != i { activeBands[keepIdx] = activeBands[i] }
                    keepIdx += 1
                }
            }
            if keepIdx < activeBands.count { activeBands.removeSubrange(keepIdx..<activeBands.count) }

            var matched: Int? = nil
            for i in activeBands.indices {
                let bandH = activeBands[i].maxY - activeBands[i].minY
                let minH = min(rect.height, bandH)
                let vOverlap = min(rect.maxY, activeBands[i].maxY) - max(rect.minY, activeBands[i].minY)
                if minH > 0.5 && vOverlap >= minH * 0.35 {
                    matched = i
                    break
                }
            }
            if let idx = matched {
                activeBands[idx].minY = min(activeBands[idx].minY, rect.minY)
                activeBands[idx].maxY = max(activeBands[idx].maxY, rect.maxY)
                activeBands[idx].rects.append(rect)
            } else {
                activeBands.append(Band(minY: rect.minY, maxY: rect.maxY, rects: [rect]))
            }
        }
        finishedBands.append(contentsOf: activeBands)

        var merged: [CGRect] = []
        merged.reserveCapacity(finishedBands.count)
        for band in finishedBands {
            let byX = band.rects.sorted { $0.minX != $1.minX ? $0.minX < $1.minX : $0.maxX < $1.maxX }
            var current = byX[0]
            for next in byX.dropFirst() {
                if next.minX <= current.maxX + horizontalTolerance {
                    current = current.union(next)
                } else {
                    merged.append(current)
                    current = next
                }
            }
            merged.append(current)
        }

        return merged.sorted { a, b in
            if abs(a.midY - b.midY) > 3.0 { return a.midY > b.midY }
            return a.minX < b.minX
        }
    }

    public static func textMarkupHandlePoints(for annot: PDFAnnotation) -> (start: NSPoint, end: NSPoint)? {
        guard let kind = AnnotationKind.from(annotation: annot), kind.isTextMarkup else { return nil }
        let quads = mergeLineRects(quadRectsInPageSpace(for: annot))
        guard let first = quads.first, let last = quads.last else { return nil }
        return (NSPoint(x: first.minX, y: first.midY), NSPoint(x: last.maxX, y: last.midY))
    }

    // MARK: - Unified Transitive Cluster & Note Merging (SSOT)

    private static func combineNotes(from annotations: [PDFAnnotation]) -> String? {
        var seen: [String] = []
        for a in annotations {
            let trimmed = (a.contents ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !seen.contains(trimmed) { seen.append(trimmed) }
        }
        return seen.isEmpty ? nil : seen.joined(separator: "\n")
    }

    /// Collects the transitive closure of `candidates` connected to `seed` under `overlaps`,
    /// merging geometry via `merge` at most once per newly absorbed candidate.
    private static func collectTransitiveCluster<Geometry>(
        seed: Geometry,
        candidates: [(annotation: PDFAnnotation, geometry: Geometry)],
        overlaps: (Geometry, Geometry) -> Bool,
        combine: (Geometry, Geometry) -> Geometry
    ) -> (matched: [PDFAnnotation], geometry: Geometry) {
        var pool = seed
        var remaining = candidates
        var matched: [PDFAnnotation] = []
        var changed = true
        while changed {
            changed = false
            var nextRemaining: [(annotation: PDFAnnotation, geometry: Geometry)] = []
            for item in remaining {
                if overlaps(pool, item.geometry) {
                    matched.append(item.annotation)
                    pool = combine(pool, item.geometry)
                    changed = true
                } else {
                    nextRemaining.append(item)
                }
            }
            remaining = nextRemaining
        }
        return (matched, pool)
    }

    private static func makeTextMarkupAnnotation(
        rects: [CGRect],
        kind: AnnotationKind,
        color: AnnotationColor,
        highlightOpacity: Double,
        contents: String?
    ) -> VellumMarkupAnnotation? {
        guard let first = rects.first else { return nil }
        let drawBounds = rects.dropFirst().reduce(first) { $0.union($1) }.insetBy(dx: -2.0, dy: -3.0)
        let annot = VellumMarkupAnnotation(bounds: drawBounds, forType: kind.pdfSubtype, withProperties: nil)
        var quadValues: [NSValue] = []
        quadValues.reserveCapacity(rects.count * 4)
        for r in rects {
            let (x0, x1) = (r.minX - drawBounds.minX, r.maxX - drawBounds.minX)
            let (y0, y1) = (r.minY - drawBounds.minY, r.maxY - drawBounds.minY)
            quadValues.append(contentsOf: [
                NSValue(point: NSPoint(x: x0, y: y1)),
                NSValue(point: NSPoint(x: x1, y: y1)),
                NSValue(point: NSPoint(x: x0, y: y0)),
                NSValue(point: NSPoint(x: x1, y: y0))
            ])
        }
        annot.quadrilateralPoints = quadValues
        annot.contents = contents
        applyStyle(to: annot, kind: kind, color: color, highlightOpacity: highlightOpacity)
        return annot
    }

    private static func makeRectangleAnnotation(
        bounds: CGRect,
        color: AnnotationColor,
        highlightOpacity: Double,
        contents: String?
    ) -> PDFAnnotation {
        let annot = PDFAnnotation(bounds: bounds.standardized, forType: .square, withProperties: nil)
        let border = PDFBorder()
        border.lineWidth = 2.0
        border.style = .solid
        annot.border = border
        annot.contents = contents
        applyStyle(to: annot, kind: .rectangle, color: color, highlightOpacity: highlightOpacity)
        return annot
    }

    private static func lineRectsByPage(from selection: PDFSelection) -> [(page: PDFPage, rects: [CGRect])] {
        let lineSelections = selection.selectionsByLine()
        let effective = lineSelections.isEmpty ? [selection] : lineSelections
        var groups: [(page: PDFPage, rects: [CGRect])] = []
        for line in effective {
            for page in line.pages {
                let raw = line.bounds(for: page)
                guard !raw.isNull, !raw.isEmpty, raw.width > 0.5, raw.height > 0.5 else { continue }
                if let idx = groups.firstIndex(where: { $0.page === page }) {
                    groups[idx].rects.append(raw)
                } else {
                    groups.append((page, [raw]))
                }
            }
        }
        return groups
    }

    private static func fuseTextMarkupOnPage(
        _ page: PDFPage,
        seedRects: [CGRect],
        kind: AnnotationKind,
        color: AnnotationColor,
        highlightOpacity: Double,
        alwaysRemove: [PDFAnnotation] = []
    ) -> PageAnnotationMutation? {
        let seed = mergeLineRects(seedRects)
        guard !seed.isEmpty else { return nil }
        let excludedIDs = Set(alwaysRemove.map(ObjectIdentifier.init))
        let candidates = page.annotations
            .filter { !excludedIDs.contains(ObjectIdentifier($0)) && AnnotationKind.from(annotation: $0) == kind }
            .map { (annotation: $0, geometry: quadRectsInPageSpace(for: $0)) }

        let cluster = collectTransitiveCluster(
            seed: seed,
            candidates: candidates,
            overlaps: { quadSetsOverlapOrTouch($0, $1) },
            combine: { $0 + $1 }
        )
        let mergedRects = mergeLineRects(cluster.geometry)
        let allRemoved = alwaysRemove + cluster.matched
        guard let annot = makeTextMarkupAnnotation(
            rects: mergedRects,
            kind: kind,
            color: color,
            highlightOpacity: highlightOpacity,
            contents: combineNotes(from: allRemoved)
        ) else { return nil }

        for old in allRemoved { page.removeAnnotation(old) }
        page.addAnnotation(annot)
        return PageAnnotationMutation(page: page, removed: allRemoved, added: [annot])
    }

    public static func createOrMergeTextMarkup(
        from selection: PDFSelection,
        kind: AnnotationKind,
        color: AnnotationColor,
        highlightOpacity: Double
    ) -> [PageAnnotationMutation] {
        guard kind.isTextMarkup else { return [] }
        return lineRectsByPage(from: selection).compactMap { group in
            fuseTextMarkupOnPage(group.page, seedRects: group.rects, kind: kind, color: color, highlightOpacity: highlightOpacity)
        }
    }

    public static func resizeTextMarkup(
        _ original: PDFAnnotation,
        on page: PDFPage,
        newSelection: PDFSelection,
        highlightOpacity: Double,
        palette: [AnnotationColor] = AnnotationColor.defaultPalette
    ) -> PageAnnotationMutation? {
        guard let kind = AnnotationKind.from(annotation: original), kind.isTextMarkup else { return nil }
        let rects = lineRectsByPage(from: newSelection).first { $0.page === page }?.rects ?? []
        return fuseTextMarkupOnPage(
            page,
            seedRects: rects,
            kind: kind,
            color: AnnotationColor.match(original.color, in: palette),
            highlightOpacity: highlightOpacity,
            alwaysRemove: [original]
        )
    }

    public static func createOrMergeRectangle(
        on page: PDFPage,
        rect: CGRect,
        color: AnnotationColor,
        highlightOpacity: Double
    ) -> PageAnnotationMutation {
        let candidates = page.annotations
            .filter { AnnotationKind.from(annotation: $0) == .rectangle }
            .map { (annotation: $0, geometry: $0.bounds.standardized) }
        let cluster = collectTransitiveCluster(
            seed: rect.standardized,
            candidates: candidates,
            overlaps: { $0.insetBy(dx: -2.0, dy: -2.0).intersects($1) },
            combine: { $0.union($1) }
        )
        let annot = makeRectangleAnnotation(
            bounds: cluster.geometry,
            color: color,
            highlightOpacity: highlightOpacity,
            contents: combineNotes(from: cluster.matched)
        )
        for old in cluster.matched { page.removeAnnotation(old) }
        page.addAnnotation(annot)
        return PageAnnotationMutation(page: page, removed: cluster.matched, added: [annot])
    }

    public static func resizeRectangle(
        _ original: PDFAnnotation,
        on page: PDFPage,
        newBounds: CGRect,
        highlightOpacity: Double,
        palette: [AnnotationColor] = AnnotationColor.defaultPalette
    ) -> PageAnnotationMutation? {
        guard AnnotationKind.from(annotation: original) == .rectangle else { return nil }
        let normalized = newBounds.standardized
        guard normalized.width >= 8, normalized.height >= 8 else { return nil }
        let annot = makeRectangleAnnotation(
            bounds: normalized,
            color: AnnotationColor.match(original.color, in: palette),
            highlightOpacity: highlightOpacity,
            contents: original.contents
        )
        page.removeAnnotation(original)
        page.addAnnotation(annot)
        return PageAnnotationMutation(page: page, removed: [original], added: [annot])
    }

    public static func applyStyle(
        to annot: PDFAnnotation,
        kind: AnnotationKind,
        color: AnnotationColor,
        highlightOpacity: Double
    ) {
        annot.removeValue(forAnnotationKey: .appearanceDictionary)
        switch kind {
        case .highlight:
            annot.type = "Highlight"
            annot.color = color.nsColor(alpha: CGFloat(max(0.30, min(1.0, highlightOpacity))))
        case .underline:
            annot.type = "Underline"
            annot.color = color.nsColor(alpha: 0.98)
        case .strikeOut:
            annot.type = "StrikeOut"
            annot.color = color.nsColor(alpha: 0.98)
        case .rectangle:
            annot.type = "Square"
            annot.color = color.nsColor(alpha: 0.98)
            annot.interiorColor = color.nsColor(alpha: CGFloat(max(0.10, min(0.34, highlightOpacity * 0.28))))
        }
    }

    public static func extractAnnotations(
        from doc: PDFDocument,
        palette: [AnnotationColor] = AnnotationColor.defaultPalette
    ) -> [AnnotationItem] {
        var result: [AnnotationItem] = []
        for pageIdx in 0..<doc.pageCount {
            guard let page = doc.page(at: pageIdx) else { continue }
            let physicalLabel = "\(pageIdx + 1)"
            for (aIdx, annot) in page.annotations.enumerated() {
                guard let kind = AnnotationKind.from(annotation: annot) else { continue }
                result.append(AnnotationItem(
                    id: "\(pageIdx)-\(aIdx)-\(ObjectIdentifier(annot).hashValue)",
                    pageIndex: pageIdx,
                    pageLabel: physicalLabel,
                    kind: kind,
                    color: AnnotationColor.match(annot.color, in: palette),
                    quotedText: String(extractQuotedText(for: annot, on: page).prefix(240)),
                    noteText: (annot.contents ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                    bounds: annot.bounds,
                    annotation: annot,
                    page: page
                ))
            }
        }
        return result
    }

    public static func exportMarkdown(title: String, items: [AnnotationItem], english: Bool) -> String {
        var lines = ["# \(title)", ""]
        let grouped = Dictionary(grouping: items, by: \.pageIndex)
        for pageIdx in grouped.keys.sorted() {
            guard let pageItems = grouped[pageIdx], let first = pageItems.first else { continue }
            lines.append(english ? "## Page \(first.pageLabel)" : "## 第 \(first.pageLabel) 页")
            lines.append("")
            for item in pageItems {
                let tag = "[\(item.kind.label(english: english)) · \(item.color.label(english: english))]"
                lines.append(item.quotedText.isEmpty ? "- \(tag)" : "- \(tag) > \(item.quotedText)")
                if !item.noteText.isEmpty {
                    lines.append("  - \(english ? "Note" : "笔记"): \(item.noteText)")
                }
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }
}
