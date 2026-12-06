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
        case .highlight: return english ? "Highlight" : "背景高亮"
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

/// Parsed annotation entry displayed in the Sidebar Annotations tab & Markdown export.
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

/// Floating PDF Expert-style bar context shown immediately after selecting text.
public struct SelectionPopoverContext {
    public let selection: PDFSelection
    public let anchorPoint: CGPoint
}

/// Floating PDF Expert-style edit bar context shown when clicking an existing annotation.
public struct ExistingAnnotationContext {
    public let annotation: PDFAnnotation
    public let page: PDFPage
    public let kind: AnnotationKind
    public let color: AnnotationColor
    public let anchorPoint: CGPoint
}

/// Undoable annotation action for Cmd+Z support.
public enum AnnotationUndoAction {
    case added(page: PDFPage, annotation: PDFAnnotation)
    case removed(page: PDFPage, annotation: PDFAnnotation)
    case modified(annotation: PDFAnnotation, oldColor: NSColor, oldInterior: NSColor?, oldType: String?, oldContents: String?)
}

/// Factory & utilities for creating ISO 32000-compliant PDFKit annotations interoperable
/// with Apple Preview, PDF Expert, and Adobe Acrobat.
public enum AnnotationEngine {
    /// Creates one standard PDF markup annotation per page spanned by `selection`,
    /// populating `quadrilateralPoints` per text line so multi-line highlights/underlines/strikethroughs
    /// act as a single cohesive annotation.
    public static func createTextMarkup(
        from selection: PDFSelection,
        kind: AnnotationKind,
        color: AnnotationColor,
        highlightOpacity: Double
    ) -> [(page: PDFPage, annotation: PDFAnnotation)] {
        guard kind.isTextMarkup else { return [] }
        let lineSelections = selection.selectionsByLine()
        let effectiveLines = lineSelections.isEmpty ? [selection] : lineSelections

        // Group line bounds by PDFPage
        var rectsByPage: [(page: PDFPage, rects: [CGRect])] = []
        for line in effectiveLines {
            for page in line.pages {
                let r = line.bounds(for: page)
                guard !r.isNull, !r.isEmpty, r.width > 0.5, r.height > 0.5 else { continue }
                if let idx = rectsByPage.firstIndex(where: { $0.page === page }) {
                    rectsByPage[idx].rects.append(r)
                } else {
                    rectsByPage.append((page: page, rects: [r]))
                }
            }
        }

        var created: [(page: PDFPage, annotation: PDFAnnotation)] = []
        for group in rectsByPage {
            guard let first = group.rects.first else { continue }
            let unionBounds = group.rects.dropFirst().reduce(first) { $0.union($1) }
            let annot = PDFAnnotation(bounds: unionBounds, forType: kind.pdfSubtype, withProperties: nil)

            // Quadrilateral points are in annotation-local coordinates (relative to unionBounds.origin)
            // PDF spec QuadPoints order per line: top-left, top-right, bottom-left, bottom-right
            var quadValues: [NSValue] = []
            for r in group.rects {
                let x0 = r.minX - unionBounds.minX
                let x1 = r.maxX - unionBounds.minX
                let y0 = r.minY - unionBounds.minY
                let y1 = r.maxY - unionBounds.minY
                quadValues.append(NSValue(point: NSPoint(x: x0, y: y1)))
                quadValues.append(NSValue(point: NSPoint(x: x1, y: y1)))
                quadValues.append(NSValue(point: NSPoint(x: x0, y: y0)))
                quadValues.append(NSValue(point: NSPoint(x: x1, y: y0)))
            }
            annot.quadrilateralPoints = quadValues
            applyStyle(to: annot, kind: kind, color: color, highlightOpacity: highlightOpacity)
            group.page.addAnnotation(annot)
            created.append((page: group.page, annotation: annot))
        }
        return created
    }

    /// Creates a crisp area/rectangle annotation for equations, tables, and figures.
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
        border.style = .solid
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
            annot.color = color.nsColor(alpha: CGFloat(max(0.2, min(0.9, highlightOpacity))))
        case .underline:
            annot.type = "Underline"
            annot.color = color.nsColor(alpha: 0.95)
        case .strikeOut:
            annot.type = "StrikeOut"
            annot.color = color.nsColor(alpha: 0.95)
        case .rectangle:
            annot.type = "Square"
            annot.color = color.nsColor(alpha: 0.95)
            annot.interiorColor = color.nsColor(alpha: CGFloat(max(0.08, min(0.28, highlightOpacity * 0.28))))
        }
    }

    /// Extracts all Vellum-supported markup & box annotations in reading order.
    public static func extractAnnotations(from doc: PDFDocument) -> [AnnotationItem] {
        var result: [AnnotationItem] = []
        for pageIdx in 0..<doc.pageCount {
            guard let page = doc.page(at: pageIdx) else { continue }
            let pageLabel = page.label ?? "\(pageIdx + 1)"
            for (aIdx, annot) in page.annotations.enumerated() {
                guard let kind = AnnotationKind.from(annotation: annot) else { continue }
                let color = AnnotationColor.nearest(to: annot.color)
                let note = (annot.contents ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

                var quoted = ""
                if kind.isTextMarkup {
                    if let sel = page.selection(for: annot.bounds), let str = sel.string {
                        quoted = str
                            .replacingOccurrences(of: "\n", with: " ")
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
                let uid = "\(pageIdx)-\(aIdx)-\(ObjectIdentifier(annot).hashValue)"
                result.append(AnnotationItem(
                    id: uid,
                    pageIndex: pageIdx,
                    pageLabel: pageLabel,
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
