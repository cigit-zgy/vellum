import AppKit
import Foundation
import PDFKit
import VellumCore

public enum AnnotationKind: String, CaseIterable, Identifiable, Sendable {
    case highlight, underline, strikeOut, rectangle
    public var id: String { rawValue }

    private static let specs: [Self: (subtypeRaw: String, pdfType: String, icon: String, zh: String, en: String)] = [
        .highlight: (PDFAnnotationSubtype.highlight.rawValue, "Highlight", "highlighter", "荧光高亮", "Highlight"),
        .underline: (PDFAnnotationSubtype.underline.rawValue, "Underline", "underline", "下划线", "Underline"),
        .strikeOut: (PDFAnnotationSubtype.strikeOut.rawValue, "StrikeOut", "strikethrough", "删除线", "Strikethrough"),
        .rectangle: (PDFAnnotationSubtype.square.rawValue, "Square", "rectangle.dashed", "区域框选", "Area Box"),
    ]

    public var pdfSubtype: PDFAnnotationSubtype { PDFAnnotationSubtype(rawValue: Self.specs[self]!.subtypeRaw) }
    public var pdfTypeName: String { Self.specs[self]!.pdfType }
    public var iconName: String { Self.specs[self]!.icon }
    public func label(english: Bool) -> String { english ? Self.specs[self]!.en : Self.specs[self]!.zh }
    public var isTextMarkup: Bool { self != .rectangle }

    public static func from(annotation: PDFAnnotation) -> AnnotationKind? {
        guard let t = annotation.type else { return nil }
        return allCases.first { specs[$0]!.pdfType == t }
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
    public var openNoteEditor: Bool = false
}

public struct DocumentUndoEntry {
    public let generation: Int
    public let payload: Payload

    public enum Payload {
        case addedAnnotation(page: PDFPage, annotation: PDFAnnotation)
        case removedAnnotation(page: PDFPage, annotation: PDFAnnotation)
        case modifiedAnnotation(annotation: PDFAnnotation, oldColor: NSColor, oldInterior: NSColor?, oldType: String?, oldContents: String?)
        case documentSnapshot(Data, bookmarkIndexMap: [UUID: Int])
        case insertedPages(indices: [Int])
        case rotatedPages(indices: [Int], deltaDegrees: Int)
        case replacedAnnotations(page: PDFPage, added: PDFAnnotation, removed: [PDFAnnotation])
    }
}

/// Custom PDF markup renderer preserving exact text-line quads and non-zero CropBox origin translation.
public final class VellumMarkupAnnotation: PDFAnnotation {
    public override func draw(with box: PDFDisplayBox, in context: CGContext) {
        let rects = AnnotationEngine.quadRectsInPageSpace(for: self)
        guard !rects.isEmpty else {
            super.draw(with: box, in: context)
            return
        }
        context.saveGState()
        if let origin = page?.bounds(for: box).origin, origin != .zero {
            context.translateBy(x: -origin.x, y: -origin.y)
        }

        switch type {
        case "Highlight":
            context.setBlendMode(.multiply)
            context.setFillColor(color.cgColor)
            let crop = page?.bounds(for: box)
            for raw in rects {
                var rect = raw.insetBy(dx: -1.4, dy: -max(1.0, raw.height * 0.08))
                if let crop { rect = rect.intersection(crop) }
                let radius = min(5.0, min(rect.width, rect.height) * 0.35)
                context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
                context.fillPath()
            }
        case "Underline", "StrikeOut":
            let isUnderline = (type == "Underline")
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(1.5)
            context.setLineCap(.round)
            for rect in rects {
                let y = isUnderline ? (rect.minY + 1.0) : rect.midY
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

public enum AnnotationEngine {
    public static func quadRectsInPageSpace(for annot: PDFAnnotation) -> [CGRect] {
        guard let quads = annot.quadrilateralPoints, quads.count >= 4 else { return [annot.bounds] }
        var result: [CGRect] = []
        var idx = 0
        while idx + 3 < quads.count {
            let pts = (0..<4).map { quads[idx + $0].pointValue }
            let xs = pts.map(\.x), ys = pts.map(\.y)
            let minX = xs.min() ?? 0, maxX = xs.max() ?? 0, minY = ys.min() ?? 0, maxY = ys.max() ?? 0
            result.append(CGRect(x: annot.bounds.minX + minX, y: annot.bounds.minY + minY, width: max(1, maxX - minX), height: max(1, maxY - minY)))
            idx += 4
        }
        return result
    }

    /// Unified per-quad quoted-text extractor shared across sidebar index and copy-annotation actions.
    public static func extractQuotedText(for annot: PDFAnnotation, on page: PDFPage) -> String {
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
        let targets = kind.isTextMarkup ? quadRectsInPageSpace(for: annotation) : [annotation.bounds]
        return targets.contains { $0.insetBy(dx: -tolerance, dy: -tolerance).contains(pt) }
    }

    private static func rectsOverlapOrTouch(_ a: [CGRect], _ b: [CGRect]) -> Bool {
        a.contains { ra in
            let expanded = ra.insetBy(dx: -4.0, dy: -1.5)
            return b.contains { expanded.intersects($0) }
        }
    }

    public static func createTextMarkup(
        from selection: PDFSelection,
        kind: AnnotationKind,
        color: AnnotationColor,
        highlightOpacity: Double
    ) -> [(page: PDFPage, annotation: PDFAnnotation, removed: [PDFAnnotation])] {
        guard kind.isTextMarkup else { return [] }
        let lines = selection.selectionsByLine()
        var rectsByPage: [(page: PDFPage, rects: [CGRect])] = []
        for line in (lines.isEmpty ? [selection] : lines) {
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
        for group in rectsByPage where !group.rects.isEmpty {
            var combined = group.rects
            var absorbed: [PDFAnnotation] = []
            var notes: [String] = []

            for existing in group.page.annotations where AnnotationKind.from(annotation: existing) == kind {
                let quads = quadRectsInPageSpace(for: existing)
                if rectsOverlapOrTouch(combined, quads) {
                    absorbed.append(existing)
                    combined.append(contentsOf: quads)
                    if let note = existing.contents?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
                        notes.append(note)
                    }
                }
            }

            let merged = AnnotationGeometry.mergeLineRects(combined)
            guard let first = merged.first else { continue }
            let drawBounds = merged.dropFirst().reduce(first, { $0.union($1) }).insetBy(dx: -2.0, dy: -3.0)
            let annot = VellumMarkupAnnotation(bounds: drawBounds, forType: kind.pdfSubtype, withProperties: nil)
            annot.quadrilateralPoints = merged.flatMap { r -> [NSValue] in
                let x0 = r.minX - drawBounds.minX, x1 = r.maxX - drawBounds.minX
                let y0 = r.minY - drawBounds.minY, y1 = r.maxY - drawBounds.minY
                return [NSPoint(x: x0, y: y1), NSPoint(x: x1, y: y1), NSPoint(x: x0, y: y0), NSPoint(x: x1, y: y0)].map(NSValue.init(point:))
            }
            if !notes.isEmpty { annot.contents = notes.joined(separator: "\n") }
            applyStyle(to: annot, kind: kind, color: color, highlightOpacity: highlightOpacity)
            for old in absorbed { group.page.removeAnnotation(old) }
            group.page.addAnnotation(annot)
            created.append((group.page, annot, absorbed))
        }
        return created
    }

    public static func createRectangle(on page: PDFPage, rect: CGRect, color: AnnotationColor, highlightOpacity: Double) -> PDFAnnotation {
        let annot = PDFAnnotation(bounds: rect.standardized, forType: .square, withProperties: nil)
        let border = PDFBorder()
        border.lineWidth = 2.0
        border.style = .dashed
        border.dashPattern = [5, 4]
        annot.border = border
        applyStyle(to: annot, kind: .rectangle, color: color, highlightOpacity: highlightOpacity)
        page.addAnnotation(annot)
        return annot
    }

    public static func applyStyle(to annot: PDFAnnotation, kind: AnnotationKind, color: AnnotationColor, highlightOpacity: Double) {
        annot.type = kind.pdfTypeName
        switch kind {
        case .highlight:
            annot.color = color.nsColor(alpha: CGFloat(max(0.30, min(0.92, highlightOpacity))))
        case .underline, .strikeOut:
            annot.color = color.nsColor(alpha: 0.96)
        case .rectangle:
            annot.color = color.nsColor(alpha: 0.96)
            annot.interiorColor = color.nsColor(alpha: CGFloat(max(0.10, min(0.32, highlightOpacity * 0.30))))
        }
    }

    public static func extractAnnotations(from doc: PDFDocument) -> [AnnotationItem] {
        var result: [AnnotationItem] = []
        for pageIdx in 0..<doc.pageCount {
            guard let page = doc.page(at: pageIdx) else { continue }
            for (aIdx, annot) in page.annotations.enumerated() {
                guard let kind = AnnotationKind.from(annotation: annot) else { continue }
                let quoted = kind.isTextMarkup ? extractQuotedText(for: annot, on: page) : ""
                result.append(AnnotationItem(
                    id: "\(pageIdx)-\(aIdx)-\(ObjectIdentifier(annot).hashValue)",
                    pageIndex: pageIdx,
                    pageLabel: "\(pageIdx + 1)",
                    kind: kind,
                    color: AnnotationColor.nearest(to: annot.color),
                    quotedText: String(quoted.prefix(240)),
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
