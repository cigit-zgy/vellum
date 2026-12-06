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
}

public enum AnnotationUndoAction {
    case added(page: PDFPage, annotation: PDFAnnotation)
    case removed(page: PDFPage, annotation: PDFAnnotation)
    case modified(annotation: PDFAnnotation, oldColor: NSColor, oldInterior: NSColor?, oldType: String?, oldContents: String?)
}

/// Unified custom PDF markup renderer for Highlight, Underline, and StrikeOut:
/// - Highlight: snug PDF Expert fluorescent marker band with refined 5pt corners and multiply blend
/// - Underline: crisp 1.5pt solid line neatly beneath each text line
/// - StrikeOut: crisp 1.5pt solid horizontal line right through the vertical midpoint of each line
/// Serializes as 100% standard ISO 32000 PDF annotations interoperable with Apple Preview & PDF Expert.
public final class VellumMarkupAnnotation: PDFAnnotation {
    public override func draw(with box: PDFDisplayBox, in context: CGContext) {
        let rects = lineRectsInPageSpace()
        guard !rects.isEmpty else {
            super.draw(with: box, in: context)
            return
        }

        switch type {
        case "Highlight":
            context.saveGState()
            context.setBlendMode(.multiply)
            context.setFillColor(color.cgColor)
            for rect in rects {
                let radius = min(5.0, min(rect.width, rect.height) * 0.35)
                let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
                context.addPath(path)
                context.fillPath()
            }
            context.restoreGState()

        case "Underline":
            context.saveGState()
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(1.5)
            context.setLineCap(.round)
            for rect in rects {
                let y = rect.minY + 1.0
                context.move(to: CGPoint(x: rect.minX, y: y))
                context.addLine(to: CGPoint(x: rect.maxX, y: y))
            }
            context.strokePath()
            context.restoreGState()

        case "StrikeOut":
            context.saveGState()
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(1.5)
            context.setLineCap(.round)
            for rect in rects {
                let y = rect.midY
                context.move(to: CGPoint(x: rect.minX, y: y))
                context.addLine(to: CGPoint(x: rect.maxX, y: y))
            }
            context.strokePath()
            context.restoreGState()

        default:
            super.draw(with: box, in: context)
        }
    }

    private func lineRectsInPageSpace() -> [CGRect] {
        if let quads = quadrilateralPoints, quads.count >= 4 {
            var result: [CGRect] = []
            var idx = 0
            while idx + 3 < quads.count {
                let pts = (0..<4).map { quads[idx + $0].pointValue }
                let minX = pts.map(\.x).min() ?? 0
                let maxX = pts.map(\.x).max() ?? 0
                let minY = pts.map(\.y).min() ?? 0
                let maxY = pts.map(\.y).max() ?? 0
                result.append(CGRect(
                    x: bounds.minX + minX,
                    y: bounds.minY + minY,
                    width: max(1, maxX - minX),
                    height: max(1, maxY - minY)
                ))
                idx += 4
            }
            return result
        }
        return [bounds]
    }
}

/// Factory & utilities for ISO 32000-compliant PDFKit annotations.
public enum AnnotationEngine {
    public static func createTextMarkup(
        from selection: PDFSelection,
        kind: AnnotationKind,
        color: AnnotationColor,
        highlightOpacity: Double
    ) -> [(page: PDFPage, annotation: PDFAnnotation)] {
        guard kind.isTextMarkup else { return [] }
        let lineSelections = selection.selectionsByLine()
        let effectiveLines = lineSelections.isEmpty ? [selection] : lineSelections

        var rectsByPage: [(page: PDFPage, rects: [CGRect])] = []
        for line in effectiveLines {
            for page in line.pages {
                let raw = line.bounds(for: page)
                guard !raw.isNull, !raw.isEmpty, raw.width > 0.5, raw.height > 0.5 else { continue }

                let adjusted: CGRect
                if kind == .highlight {
                    let padY = max(1.0, raw.height * 0.08)
                    let padX: CGFloat = 1.4
                    let pageBounds = page.bounds(for: .cropBox)
                    adjusted = raw.insetBy(dx: -padX, dy: -padY).intersection(pageBounds)
                } else {
                    adjusted = raw
                }

                if let idx = rectsByPage.firstIndex(where: { $0.page === page }) {
                    rectsByPage[idx].rects.append(adjusted)
                } else {
                    rectsByPage.append((page: page, rects: [adjusted]))
                }
            }
        }

        var created: [(page: PDFPage, annotation: PDFAnnotation)] = []
        for group in rectsByPage {
            guard let first = group.rects.first else { continue }
            let unionBounds = group.rects.dropFirst().reduce(first) { $0.union($1) }
            let annot = VellumMarkupAnnotation(bounds: unionBounds, forType: kind.pdfSubtype, withProperties: nil)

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

    /// Upgrades loaded Highlight/Underline/StrikeOut annotations in memory to VellumMarkupAnnotation
    /// so every annotation renders crisply with 5pt corners and razor-sharp underline/strikeout strokes.
    public static func upgradeHighlightAppearances(in doc: PDFDocument) {
        for pageIdx in 0..<doc.pageCount {
            guard let page = doc.page(at: pageIdx) else { continue }
            let existing = page.annotations
            for annot in existing {
                guard let kind = AnnotationKind.from(annotation: annot),
                      kind.isTextMarkup,
                      !(annot is VellumMarkupAnnotation) else { continue }
                let upgraded = VellumMarkupAnnotation(bounds: annot.bounds, forType: kind.pdfSubtype, withProperties: nil)
                upgraded.color = annot.color
                upgraded.quadrilateralPoints = annot.quadrilateralPoints
                upgraded.contents = annot.contents
                upgraded.userName = annot.userName
                page.removeAnnotation(annot)
                page.addAnnotation(upgraded)
            }
        }
    }

    public static func extractAnnotations(from doc: PDFDocument) -> [AnnotationItem] {
        var result: [AnnotationItem] = []
        for pageIdx in 0..<doc.pageCount {
            guard let page = doc.page(at: pageIdx) else { continue }
            // Always use physical 1-based page numbers
            let physicalLabel = "\(pageIdx + 1)"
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
