import VellumCore
import AppKit
import Foundation
import PDFKit

/// Supported PDF Expert-style annotation types.
public enum AnnotationKind: String, CaseIterable, Identifiable, Sendable {
    case highlight
    case underline
    case strikeOut
    case rectangle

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

    public var isTextMarkup: Bool {
        self != .rectangle
    }

    public static func from(annotation: PDFAnnotation) -> AnnotationKind? {
        switch annotation.type {
        case "Highlight": return .highlight
        case "Underline": return .underline
        case "StrikeOut": return .strikeOut
        case "Square": return .rectangle
        default: return nil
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
}

public struct ExistingAnnotationContext {
    public let annotation: PDFAnnotation
    public let page: PDFPage
    public let kind: AnnotationKind
    public let color: AnnotationColor
    public let anchorPoint: CGPoint
    /// Opens the note editor immediately (used by "Highlight & add note").
    public var openNoteEditor: Bool = false
}

/// Unified chronological undo entry covering both annotations and page structure edits,
/// tagged with `documentGeneration` so external hot-reloads cleanly invalidate stale history.
public struct DocumentUndoEntry {
    public let generation: Int
    public let payload: Payload

    public enum Payload {
        case addedAnnotation(page: PDFPage, annotation: PDFAnnotation)
        case removedAnnotation(page: PDFPage, annotation: PDFAnnotation)
        case modifiedAnnotation(
            annotation: PDFAnnotation,
            oldColor: NSColor,
            oldInterior: NSColor?,
            oldType: String?,
            oldContents: String?
        )
        /// Whole-document snapshot taken before a destructive page edit. `bookmarkIndexMap` records where each
        /// bookmark was before the edit, so bookmarks can follow their pages when the edit is undone.
        case documentSnapshot(Data, bookmarkIndexMap: [UUID: Int])
        /// Lightweight structural undo for page insertion/paste (avoids full-PDF serialization on MainActor).
        case insertedPages(indices: [Int])
        /// Lightweight structural undo for page rotation.
        case rotatedPages(indices: [Int], deltaDegrees: Int)
        /// Venn-merged text markup replacement (restores absorbed annotations and removes merged one).
        case replacedAnnotations(page: PDFPage, added: PDFAnnotation, removed: [PDFAnnotation])
    }
}

/// Custom PDF markup renderer for newly created Vellum Highlight/Underline/StrikeOut annotations:
/// - Preserves exact text-line quads (no vertical bloat baked into quads, so switching
///   Highlight <-> Underline <-> StrikeOut always uses exact consistent geometry!)
/// - Properly transforms into displayBox coordinates (handles non-zero CropBox origins accurately!)
/// - Draws crisp 5pt rounded-rect multiply highlights with snug PDF Expert padding, and 1.5pt underline/strikeout lines.
/// Loaded pre-existing PDF annotations are left untouched so their original flags/metadata are never rewritten.
public final class VellumMarkupAnnotation: PDFAnnotation {
    public override func draw(with box: PDFDisplayBox, in context: CGContext) {
        let rects = AnnotationEngine.quadRectsInPageSpace(for: self)
        guard !rects.isEmpty else {
            super.draw(with: box, in: context)
            return
        }

        context.saveGState()
        // Account for non-zero displayBox origin (e.g., PDFs with shifted CropBox)
        if let page {
            let boxOrigin = page.bounds(for: box).origin
            if boxOrigin != .zero {
                context.translateBy(x: -boxOrigin.x, y: -boxOrigin.y)
            }
        }

        switch type {
        case "Highlight":
            context.setBlendMode(.multiply)
            context.setFillColor(color.cgColor)
            let crop = page?.bounds(for: box)
            for raw in rects {
                let padY = max(1.0, raw.height * 0.08)
                let padX: CGFloat = 1.4
                var rect = raw.insetBy(dx: -padX, dy: -padY)
                if let crop { rect = rect.intersection(crop) }
                let radius = min(5.0, min(rect.width, rect.height) * 0.35)
                let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
                context.addPath(path)
                context.fillPath()
            }

        case "Underline":
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(1.5)
            context.setLineCap(.round)
            for rect in rects {
                let y = rect.minY + 1.0
                context.move(to: CGPoint(x: rect.minX, y: y))
                context.addLine(to: CGPoint(x: rect.maxX, y: y))
            }
            context.strokePath()

        case "StrikeOut":
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(1.5)
            context.setLineCap(.round)
            for rect in rects {
                let y = rect.midY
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

/// Factory & utilities for ISO 32000-compliant PDFKit annotations.
public enum AnnotationEngine {
    /// Extracts individual line bounding boxes in page space from an annotation's quadrilateralPoints.
    public static func quadRectsInPageSpace(for annot: PDFAnnotation) -> [CGRect] {
        if let quads = annot.quadrilateralPoints, quads.count >= 4 {
            var result: [CGRect] = []
            var idx = 0
            while idx + 3 < quads.count {
                let pts = (0..<4).map { quads[idx + $0].pointValue }
                let minX = pts.map(\.x).min() ?? 0
                let maxX = pts.map(\.x).max() ?? 0
                let minY = pts.map(\.y).min() ?? 0
                let maxY = pts.map(\.y).max() ?? 0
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
        return [annot.bounds]
    }

    /// Accurate per-quad hit test so clicking whitespace between lines of a multi-line annotation
    /// does not falsely select the annotation.
    public static func hitTest(annotation: PDFAnnotation, atPagePoint pt: NSPoint, tolerance: CGFloat = 4.0) -> Bool {
        guard let kind = AnnotationKind.from(annotation: annotation) else { return false }
        if kind.isTextMarkup {
            let lineRects = quadRectsInPageSpace(for: annotation)
            return lineRects.contains { $0.insetBy(dx: -tolerance, dy: -tolerance).contains(pt) }
        }
        return annotation.bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(pt)
    }

    /// Merges overlapping or adjacent same-line rects into clean non-overlapping Venn-union intervals.
    private static func mergeLineRects(_ rects: [CGRect]) -> [CGRect] {
        AnnotationGeometry.mergeLineRects(rects)
    }

    private static func rectsOverlapOrTouch(_ a: [CGRect], _ b: [CGRect]) -> Bool {
        for ra in a {
            let expanded = ra.insetBy(dx: -4.0, dy: -1.5)
            for rb in b {
                if expanded.intersects(rb) { return true }
            }
        }
        return false
    }

    /// Creates text markup with Venn-diagram union merging: overlapping/touching annotations of the same kind
    /// on the same page fuse into a single clean annotation instead of stacking duplicates.
    public static func createTextMarkup(
        from selection: PDFSelection,
        kind: AnnotationKind,
        color: AnnotationColor,
        highlightOpacity: Double
    ) -> [(page: PDFPage, annotation: PDFAnnotation, removed: [PDFAnnotation])] {
        guard kind.isTextMarkup else { return [] }
        let lineSelections = selection.selectionsByLine()
        let effectiveLines = lineSelections.isEmpty ? [selection] : lineSelections

        var rectsByPage: [(page: PDFPage, rects: [CGRect])] = []
        for line in effectiveLines {
            for page in line.pages {
                let raw = line.bounds(for: page)
                guard !raw.isNull, !raw.isEmpty, raw.width > 0.5, raw.height > 0.5 else { continue }
                if let idx = rectsByPage.firstIndex(where: { $0.page === page }) {
                    rectsByPage[idx].rects.append(raw)
                } else {
                    rectsByPage.append((page: page, rects: [raw]))
                }
            }
        }

        var created: [(page: PDFPage, annotation: PDFAnnotation, removed: [PDFAnnotation])] = []
        for group in rectsByPage {
            guard !group.rects.isEmpty else { continue }
            var combinedRects = group.rects
            var absorbed: [PDFAnnotation] = []
            var preservedNotes: [String] = []

            for existing in group.page.annotations {
                guard AnnotationKind.from(annotation: existing) == kind else { continue }
                let existingQuads = quadRectsInPageSpace(for: existing)
                if rectsOverlapOrTouch(combinedRects, existingQuads) {
                    absorbed.append(existing)
                    combinedRects.append(contentsOf: existingQuads)
                    if let note = existing.contents?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
                        preservedNotes.append(note)
                    }
                }
            }

            let mergedRects = mergeLineRects(combinedRects)
            guard let first = mergedRects.first else { continue }
            let textUnion = mergedRects.dropFirst().reduce(first) { $0.union($1) }
            let drawBounds = textUnion.insetBy(dx: -2.0, dy: -3.0)
            let annot = VellumMarkupAnnotation(bounds: drawBounds, forType: kind.pdfSubtype, withProperties: nil)

            var quadValues: [NSValue] = []
            for r in mergedRects {
                let x0 = r.minX - drawBounds.minX
                let x1 = r.maxX - drawBounds.minX
                let y0 = r.minY - drawBounds.minY
                let y1 = r.maxY - drawBounds.minY
                quadValues.append(NSValue(point: NSPoint(x: x0, y: y1)))
                quadValues.append(NSValue(point: NSPoint(x: x1, y: y1)))
                quadValues.append(NSValue(point: NSPoint(x: x0, y: y0)))
                quadValues.append(NSValue(point: NSPoint(x: x1, y: y0)))
            }
            annot.quadrilateralPoints = quadValues
            if !preservedNotes.isEmpty {
                annot.contents = preservedNotes.joined(separator: "\n")
            }
            applyStyle(to: annot, kind: kind, color: color, highlightOpacity: highlightOpacity)

            for old in absorbed {
                group.page.removeAnnotation(old)
            }
            group.page.addAnnotation(annot)
            created.append((page: group.page, annotation: annot, removed: absorbed))
        }
        return created
    }

    public static func createRectangle(
        on page: PDFPage,
        rect: CGRect,
        color: AnnotationColor,
        highlightOpacity: Double
    ) -> PDFAnnotation {
        let normalized = rect.standardized
        let annot = PDFAnnotation(bounds: normalized, forType: .square, withProperties: nil)
        let border = PDFBorder()
        border.lineWidth = 2.0
        border.style = .dashed
        border.dashPattern = [5, 4]
        annot.border = border
        applyStyle(to: annot, kind: .rectangle, color: color, highlightOpacity: highlightOpacity)
        page.addAnnotation(annot)
        return annot
    }

    public static func applyStyle(
        to annot: PDFAnnotation,
        kind: AnnotationKind,
        color: AnnotationColor,
        highlightOpacity: Double
    ) {
        switch kind {
        case .highlight:
            annot.type = "Highlight"
            annot.color = color.nsColor(alpha: CGFloat(max(0.30, min(0.92, highlightOpacity))))
        case .underline:
            annot.type = "Underline"
            annot.color = color.nsColor(alpha: 0.96)
        case .strikeOut:
            annot.type = "StrikeOut"
            annot.color = color.nsColor(alpha: 0.96)
        case .rectangle:
            annot.type = "Square"
            annot.color = color.nsColor(alpha: 0.96)
            annot.interiorColor = color.nsColor(alpha: CGFloat(max(0.10, min(0.32, highlightOpacity * 0.30))))
        }
    }

    public static func extractAnnotations(from doc: PDFDocument) -> [AnnotationItem] {
        var result: [AnnotationItem] = []
        for pageIdx in 0..<doc.pageCount {
            guard let page = doc.page(at: pageIdx) else { continue }
            let physicalLabel = "\(pageIdx + 1)"
            for (aIdx, annot) in page.annotations.enumerated() {
                guard let kind = AnnotationKind.from(annotation: annot) else { continue }
                let color = AnnotationColor.nearest(to: annot.color)
                let note = (annot.contents ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

                var quoted = ""
                if kind.isTextMarkup {
                    // Per-line quads avoid pulling in neighbouring text that the padded bounds overlap.
                    let quads = quadRectsInPageSpace(for: annot)
                    let pieces = quads.isEmpty
                        ? [page.selection(for: annot.bounds)?.string].compactMap { $0 }
                        : quads.compactMap { page.selection(for: $0.insetBy(dx: 0, dy: $0.height * 0.2))?.string }
                    quoted = pieces.joined(separator: " ")
                        .replacingOccurrences(of: "\n", with: " ")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                }
                let uid = "\(pageIdx)-\(aIdx)-\(ObjectIdentifier(annot).hashValue)"
                result.append(AnnotationItem(
                    id: uid,
                    pageIndex: pageIdx,
                    pageLabel: physicalLabel,
                    kind: kind,
                    color: color,
                    quotedText: String(quoted.prefix(240)),
                    noteText: note,
                    bounds: annot.bounds,
                    annotation: annot,
                    page: page
                ))
            }
        }
        return result
    }

    public static func exportMarkdown(
        title: String,
        items: [AnnotationItem],
        english: Bool
    ) -> String {
        var lines: [String] = []
        lines.append("# \(title)")
        lines.append("")
        let grouped = Dictionary(grouping: items, by: \.pageIndex)
        for pageIdx in grouped.keys.sorted() {
            guard let pageItems = grouped[pageIdx], let first = pageItems.first else { continue }
            lines.append(english ? "## Page \(first.pageLabel)" : "## 第 \(first.pageLabel) 页")
            lines.append("")
            for item in pageItems {
                let tag = "[\(item.kind.label(english: english)) · \(item.color.label(english: english))]"
                if !item.quotedText.isEmpty {
                    lines.append("- \(tag) > \(item.quotedText)")
                } else {
                    lines.append("- \(tag)")
                }
                if !item.noteText.isEmpty {
                    lines.append("  - \(english ? "Note" : "笔记"): \(item.noteText)")
                }
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }
}
