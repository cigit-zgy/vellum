import CoreGraphics
import Foundation
import PDFKit

public typealias PDFPageOperations = PageStructuralOps

/// Unified SSOT for pure PDF page structural algebra, cross-reference target page discovery,
/// and upright-bijective CoreGraphics raster/vector slice rendering.
public enum PageStructuralOps {
    public static func clonePagesInMemory(_ pages: [PDFPage]) -> [PDFPage] {
        pages.compactMap { $0.copy() as? PDFPage }
    }

    @discardableResult
    public static func insertPages(_ pages: [PDFPage], into document: PDFDocument, at index: Int) -> [Int] {
        let clamped = max(0, min(document.pageCount, index))
        for (offset, page) in pages.enumerated() {
            document.insert(page, at: clamped + offset)
        }
        return Array(clamped..<(clamped + pages.count))
    }

    public static func undoInsertedPages(_ indices: [Int], in document: PDFDocument) {
        for idx in indices.sorted(by: >) where idx >= 0 && idx < document.pageCount && document.pageCount > 1 {
            document.removePage(at: idx)
        }
    }

    @discardableResult
    public static func rotatePages(at indices: [Int], by deltaDegrees: Int, in document: PDFDocument) -> [Int] {
        let valid = Array(Set(indices.filter { $0 >= 0 && $0 < document.pageCount })).sorted()
        for idx in valid {
            if let page = document.page(at: idx) {
                page.rotation = UprightPageSpace.normalizeRotation(page.rotation + deltaDegrees)
            }
        }
        return valid
    }

    public static func makeBlankPage(matching referencePage: PDFPage?) -> PDFPage? {
        let size = referencePage?.bounds(for: .mediaBox).size ?? CGSize(width: 595.28, height: 841.89)
        let data = NSMutableData()
        var mediaBox = CGRect(origin: .zero, size: size)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else { return nil }
        ctx.beginPDFPage(nil)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(mediaBox)
        ctx.endPDFPage()
        ctx.closePDF()
        return PDFDocument(data: data as Data)?.page(at: 0)
    }

    public static func normalizedMovePlan(pageCount: Int, selectedIndices: [Int], destinationSlot: Int) -> (valid: [Int], insertAt: Int)? {
        let valid = Array(Set(selectedIndices.filter { $0 >= 0 && $0 < pageCount })).sorted()
        guard !valid.isEmpty, pageCount > 0 else { return nil }
        let target = max(0, min(pageCount, destinationSlot))
        let removedBefore = valid.filter { $0 < target }.count
        return (valid, max(0, min(pageCount - valid.count, target - removedBefore)))
    }

    public static func previewOrder(pageCount: Int, moving: [Int], to destinationSlot: Int) -> [Int] {
        guard pageCount > 0 else { return [] }
        guard let plan = normalizedMovePlan(pageCount: pageCount, selectedIndices: moving, destinationSlot: destinationSlot) else {
            return Array(0..<pageCount)
        }
        var order = Array(0..<pageCount)
        for idx in plan.valid.reversed() { order.remove(at: idx) }
        order.insert(contentsOf: plan.valid, at: plan.insertAt)
        return order
    }

    public static func moveChangesOrder(pageCount: Int, selectedIndices: [Int], to destinationSlot: Int) -> Bool {
        pageCount > 1 && previewOrder(pageCount: pageCount, moving: selectedIndices, to: destinationSlot) != Array(0..<pageCount)
    }

    @discardableResult
    public static func reorderPages(in doc: PDFDocument, selectedIndices: [Int], to destinationSlot: Int) -> [Int] {
        guard let plan = normalizedMovePlan(pageCount: doc.pageCount, selectedIndices: selectedIndices, destinationSlot: destinationSlot) else {
            return []
        }
        let moving = plan.valid.compactMap(doc.page(at:))
        guard moving.count == plan.valid.count else { return plan.valid }
        for idx in plan.valid.reversed() { doc.removePage(at: idx) }
        return insertPages(moving, into: doc, at: plan.insertAt)
    }

    public static func extractDocument(from doc: PDFDocument, indices: [Int]) -> PDFDocument? {
        let valid = Array(Set(indices.filter { $0 >= 0 && $0 < doc.pageCount })).sorted()
        guard !valid.isEmpty else { return nil }
        let out = PDFDocument()
        for srcIdx in valid {
            if let page = doc.page(at: srcIdx)?.copy() as? PDFPage { out.insert(page, at: out.pageCount) }
        }
        return out.pageCount > 0 ? out : nil
    }

    /// Scans internal PDF link annotations to prioritize target pages referenced by Figure/Table/Equation links.
    public static func prioritizedHoverTargetPages(in pdfDoc: PDFDocument, anchorPage: Int, limit: Int = 32) -> [Int] {
        let total = pdfDoc.pageCount
        guard total > 0 else { return [] }
        var primary = Set<Int>()
        var secondary = Set<Int>()
        for pIdx in 0..<total {
            autoreleasepool {
                guard let page = pdfDoc.page(at: pIdx) else { return }
                let pBounds = page.bounds(for: .cropBox)
                for annot in page.annotations {
                    let subtype = annot.type ?? ""
                    guard subtype == "Link" || subtype == PDFAnnotationSubtype.link.rawValue || subtype.hasSuffix("Link"),
                          let targetPage = (annot.destination ?? (annot.action as? PDFActionGoTo)?.destination)?.page else { continue }
                    let targetIdx = pdfDoc.index(for: targetPage)
                    guard targetIdx >= 0, targetIdx < total else { continue }
                    let exactRect = annot.bounds.intersection(pBounds)
                    let ctxRect = annot.bounds.insetBy(dx: -42.0, dy: -2.0).intersection(pBounds)
                    let cls = HoverPeekLinkClassifier.classify(
                        linkText: ctxRect.isNull ? nil : page.selection(for: ctxRect)?.string,
                        exactText: exactRect.isNull ? nil : page.selection(for: exactRect)?.string
                    )
                    if cls.kind.isHoverPeekEnabled { primary.insert(targetIdx) }
                    else if cls.kind != .reference { secondary.insert(targetIdx) }
                }
            }
        }
        let pSorted = primary.sorted { abs($0 - anchorPage) < abs($1 - anchorPage) }
        let sSorted = secondary.subtracting(primary).sorted { abs($0 - anchorPage) < abs($1 - anchorPage) }
        return Array((pSorted + sSorted).prefix(limit))
    }

    // MARK: - Upright-Bijective CoreGraphics Raster & Vector Slice Renderers

    public static func renderUprightCGImage(
        page: PDFPage,
        uprightRect: CGRect? = nil,
        scale: CGFloat,
        includeAnnotations: Bool = false,
        postRotationDegrees: Int = 0
    ) -> (image: CGImage, pointSize: CGSize)? {
        guard scale.isFinite, scale > 0 else { return nil }
        let space = UprightPageSpace(page: page)
        let target = (uprightRect ?? space.uprightBounds).standardized.intersection(space.uprightBounds)
        guard !target.isNull, target.width >= 1.0, target.height >= 1.0 else { return nil }

        let pixelW = max(1, Int((target.width * scale).rounded()))
        let pixelH = max(1, Int((target.height * scale).rounded()))
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(data: nil, width: pixelW, height: pixelH, bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace, bitmapInfo: bitmapInfo) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.setShouldAntialias(true)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldSmoothFonts(true)
        ctx.setAllowsFontSmoothing(true)
        ctx.setShouldSubpixelPositionFonts(true)
        ctx.setAllowsFontSubpixelPositioning(true)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: pixelW, height: pixelH))
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -target.minX, y: -target.minY)
        drawPage(page, includeAnnotations: includeAnnotations, to: ctx)
        guard let rawImage = ctx.makeImage() else { return nil }

        let rot = UprightPageSpace.normalizeRotation(postRotationDegrees)
        guard rot != 0 else { return (rawImage, target.size) }
        let swapAxes = (rot == 90 || rot == 270)
        let (outW, outH) = swapAxes ? (pixelH, pixelW) : (pixelW, pixelH)
        guard let rCtx = CGContext(data: nil, width: outW, height: outH, bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace, bitmapInfo: bitmapInfo) else {
            return (rawImage, target.size)
        }
        rCtx.interpolationQuality = .high
        rCtx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        rCtx.fill(CGRect(x: 0, y: 0, width: outW, height: outH))
        if rot == 90 { rCtx.translateBy(x: 0, y: CGFloat(outH)); rCtx.rotate(by: -.pi / 2) }
        else if rot == 180 { rCtx.translateBy(x: CGFloat(outW), y: CGFloat(outH)); rCtx.rotate(by: .pi) }
        else if rot == 270 { rCtx.translateBy(x: CGFloat(outW), y: 0); rCtx.rotate(by: .pi / 2) }
        rCtx.draw(rawImage, in: CGRect(x: 0, y: 0, width: pixelW, height: pixelH))
        let outSize = swapAxes ? CGSize(width: target.height, height: target.width) : target.size
        return (rCtx.makeImage() ?? rawImage, outSize)
    }

    public static func renderRawSliceCGImage(page: PDFPage, rawRect: CGRect, dpi: CGFloat = 300.0, includeAnnotations: Bool = false) -> (image: CGImage, pointSize: CGSize)? {
        let uprightRect = UprightPageSpace(page: page).toUpright(rawRect.standardized)
        guard uprightRect.width >= 2.0, uprightRect.height >= 2.0 else { return nil }
        return renderUprightCGImage(page: page, uprightRect: uprightRect, scale: dpi / 72.0, includeAnnotations: includeAnnotations)
    }

    public static func renderRawSliceVectorPDF(page: PDFPage, rawRect: CGRect, includeAnnotations: Bool = false) -> Data? {
        let space = UprightPageSpace(page: page)
        let uprightRect = space.toUpright(rawRect.standardized).intersection(space.uprightBounds)
        guard !uprightRect.isNull, uprightRect.width >= 2.0, uprightRect.height >= 2.0 else { return nil }
        let mutableData = NSMutableData()
        var mediaBox = CGRect(origin: .zero, size: uprightRect.size)
        guard let consumer = CGDataConsumer(data: mutableData as CFMutableData),
              let pdfCtx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else { return nil }
        pdfCtx.beginPDFPage(nil)
        pdfCtx.translateBy(x: -uprightRect.minX, y: -uprightRect.minY)
        drawPage(page, includeAnnotations: includeAnnotations, to: pdfCtx)
        pdfCtx.endPDFPage()
        pdfCtx.closePDF()
        let data = mutableData as Data
        return VellumFileSafety.isValidPDFData(data) ? data : nil
    }

    private static func drawPage(_ page: PDFPage, includeAnnotations: Bool, to context: CGContext) {
        let previous = page.displaysAnnotations
        if previous != includeAnnotations { page.displaysAnnotations = includeAnnotations }
        page.draw(with: .cropBox, to: context)
        if previous != includeAnnotations { page.displaysAnnotations = previous }
    }
}
