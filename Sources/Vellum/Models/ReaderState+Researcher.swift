import AppKit
import CoreGraphics
import Foundation
import PDFKit
import SwiftUI
import VellumCore

/// Sibling link annotation detected on the same phrase/line as the hovered cross-reference link
/// (e.g. `"4"` in `"Fig. 2 and 4"`, `"(3)"` in `"Equations (2) and (3)"`, or `"Table 1"` in `"Fig. 2 and Table 1"`).
public struct HoverPeekSiblingLink: @unchecked Sendable {
    public let exactText: String
    public let destination: PDFDestination

    public init(exactText: String, destination: PDFDestination) {
        self.exactText = exactText
        self.destination = destination
    }
}

/// Single rendered item inside a single or multi-item Hover Peek card.
public struct HoverPeekItem: Equatable, Identifiable {
    public let id: String
    public let targetPageIndex: Int
    public let previewImage: NSImage
    public let focusRatioFromTop: CGFloat
    public let targetKind: HoverPeekTargetKind
    public let displayLabel: String?

    public init(
        id: String,
        targetPageIndex: Int,
        previewImage: NSImage,
        focusRatioFromTop: CGFloat,
        targetKind: HoverPeekTargetKind,
        displayLabel: String?
    ) {
        self.id = id
        self.targetPageIndex = targetPageIndex
        self.previewImage = previewImage
        self.focusRatioFromTop = focusRatioFromTop
        self.targetKind = targetKind
        self.displayLabel = displayLabel
    }

    public static func == (lhs: HoverPeekItem, rhs: HoverPeekItem) -> Bool {
        lhs.id == rhs.id && lhs.targetPageIndex == rhs.targetPageIndex && lhs.targetKind == rhs.targetKind
    }
}

/// Floating Cross-Reference Hover Peek snapshot context (supports 1..9 items at 300 DPI).
public struct HoverPeekContext: Equatable {
    public let id: String
    public let items: [HoverPeekItem]
    public let anchorPoint: CGPoint
    public let groupSummaryLabel: String?

    public init(
        id: String,
        items: [HoverPeekItem],
        anchorPoint: CGPoint,
        groupSummaryLabel: String? = nil
    ) {
        self.id = id
        self.items = items
        self.anchorPoint = anchorPoint
        self.groupSummaryLabel = groupSummaryLabel
    }

    public var targetPageIndex: Int { items.first?.targetPageIndex ?? 0 }
    public var previewImage: NSImage { items.first?.previewImage ?? NSImage() }
    public var focusRatioFromTop: CGFloat { items.first?.focusRatioFromTop ?? 0.25 }
    public var targetKind: HoverPeekTargetKind { items.first?.targetKind ?? .generic }
    public var displayLabel: String? { groupSummaryLabel ?? items.first?.displayLabel }

    public static func == (lhs: HoverPeekContext, rhs: HoverPeekContext) -> Bool {
        lhs.id == rhs.id && lhs.items == rhs.items
            && abs(lhs.anchorPoint.x - rhs.anchorPoint.x) < 1
            && abs(lhs.anchorPoint.y - rhs.anchorPoint.y) < 1
    }
}

private final class HoverPeekCacheEntry: NSObject {
    let items: [HoverPeekItem]
    let groupSummaryLabel: String?

    init(items: [HoverPeekItem], groupSummaryLabel: String?) {
        self.items = items
        self.groupSummaryLabel = groupSummaryLabel
    }
}

@MainActor
private enum HoverPeekImageCache {
    static let shared: NSCache<NSString, HoverPeekCacheEntry> = {
        let cache = NSCache<NSString, HoverPeekCacheEntry>()
        cache.countLimit = 40
        return cache
    }()
}

private struct SiblingHint: Sendable {
    let exactText: String
    let pageIndex: Int
    let destPoint: CGPoint
}

private final class UncheckedHoverRenderInputs: @unchecked Sendable {
    let document: PDFDocument
    let pageIndex: Int
    let destPoint: CGPoint
    let linkText: String?
    let exactLinkText: String?
    let requestedItems: [HoverPeekLinkClassification]
    let groupSummaryLabel: String?
    let siblingHints: [SiblingHint]

    init(
        document: PDFDocument,
        pageIndex: Int,
        destPoint: CGPoint,
        linkText: String?,
        exactLinkText: String?,
        requestedItems: [HoverPeekLinkClassification],
        groupSummaryLabel: String?,
        siblingHints: [SiblingHint]
    ) {
        self.document = document
        self.pageIndex = pageIndex
        self.destPoint = destPoint
        self.linkText = linkText
        self.exactLinkText = exactLinkText
        self.requestedItems = requestedItems
        self.groupSummaryLabel = groupSummaryLabel
        self.siblingHints = siblingHints
    }
}

extension ReaderState {
    /// Print-grade 300 DPI rasterizer (`4.1667x` native PDF points, max edge up to `3400 px` single / `2400 px` multi-grid)
    /// so thin vector plot lines, small superscripts/subscripts, and table typography stay crystal clear on Retina displays.
    nonisolated private static func renderHighResCropImage(
        page: PDFPage,
        crop: HoverPeekCropResult,
        isMultiGrid: Bool
    ) -> NSImage? {
        let maxCropDim = max(crop.cropRect.width, crop.cropRect.height)
        guard maxCropDim >= 2.0 else { return nil }

        let cfg = HoverPeekConfig.shared
        let printDPIScale: CGFloat = cfg.renderDPI / 72.0
        let maxPixelEdge: CGFloat = isMultiGrid ? cfg.multiGridMaxPixelEdge : cfg.singleMaxPixelEdge
        let scale = max(2.2, min(printDPIScale, maxPixelEdge / maxCropDim))
        let pixelW = max(1, Int((crop.cropRect.width * scale).rounded()))
        let pixelH = max(1, Int((crop.cropRect.height * scale).rounded()))

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let ctx = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo.rawValue
        ) else { return nil }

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
        ctx.translateBy(x: -crop.cropRect.minX, y: -crop.cropRect.minY)

        let prevDisplays = page.displaysAnnotations
        page.displaysAnnotations = false
        page.draw(with: .cropBox, to: ctx)
        page.displaysAnnotations = prevDisplays

        guard let rawCGImg = ctx.makeImage() else { return nil }

        let rotDeg = crop.displayRotationDegrees
        let finalCGImg: CGImage
        let imgSize: NSSize
        if rotDeg == 90 || rotDeg == 270 {
            let outW = pixelH
            let outH = pixelW
            if let rCtx = CGContext(
                data: nil,
                width: outW,
                height: outH,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: bitmapInfo.rawValue
            ) {
                rCtx.interpolationQuality = .high
                rCtx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                rCtx.fill(CGRect(x: 0, y: 0, width: outW, height: outH))
                if rotDeg == 90 {
                    rCtx.translateBy(x: 0, y: CGFloat(outH))
                    rCtx.rotate(by: -.pi / 2)
                } else {
                    rCtx.translateBy(x: CGFloat(outW), y: 0)
                    rCtx.rotate(by: .pi / 2)
                }
                rCtx.draw(rawCGImg, in: CGRect(x: 0, y: 0, width: pixelW, height: pixelH))
                finalCGImg = rCtx.makeImage() ?? rawCGImg
                imgSize = NSSize(width: crop.cropRect.height, height: crop.cropRect.width)
            } else {
                finalCGImg = rawCGImg
                imgSize = NSSize(width: crop.cropRect.width, height: crop.cropRect.height)
            }
        } else if rotDeg == 180,
                  let rCtx = CGContext(
                      data: nil, width: pixelW, height: pixelH,
                      bitsPerComponent: 8, bytesPerRow: 0,
                      space: colorSpace, bitmapInfo: bitmapInfo.rawValue
                  ) {
            rCtx.interpolationQuality = .high
            rCtx.translateBy(x: CGFloat(pixelW), y: CGFloat(pixelH))
            rCtx.rotate(by: .pi)
            rCtx.draw(rawCGImg, in: CGRect(x: 0, y: 0, width: pixelW, height: pixelH))
            finalCGImg = rCtx.makeImage() ?? rawCGImg
            imgSize = NSSize(width: crop.cropRect.width, height: crop.cropRect.height)
        } else {
            finalCGImg = rawCGImg
            imgSize = NSSize(width: crop.cropRect.width, height: crop.cropRect.height)
        }

        return NSImage(cgImage: finalCGImg, size: imgSize)
    }

    // MARK: - #1 Cross-Reference Hover Peek (300 DPI + Multi-Figure / Multi-Table / Mixed Grid)

    public func updateHoverPeek(
        for destination: PDFDestination?,
        linkText: String? = nil,
        exactLinkText: String? = nil,
        siblingLinks: [HoverPeekSiblingLink] = [],
        anchorPoint: CGPoint
    ) {
        guard let dest = destination,
              let targetPage = dest.page,
              let doc = document else {
            dismissHoverPeek()
            return
        }
        let targetIdx = doc.index(for: targetPage)
        guard targetIdx >= 0 else {
            dismissHoverPeek()
            return
        }

        let multi = HoverPeekLinkClassifier.classifyMulti(linkText: linkText, exactText: exactLinkText)
        let requested = multi.enabledItems
        guard !requested.isEmpty else {
            dismissHoverPeek()
            return
        }

        let pxKey = dest.point.x.isFinite && abs(dest.point.x) < 1e7 ? Int(dest.point.x.rounded()) : -1
        let pyKey = dest.point.y.isFinite && abs(dest.point.y) < 1e7 ? Int(dest.point.y.rounded()) : -1
        let itemsSig = requested.map { "\($0.kind.rawValue):\($0.baseNumber ?? $0.targetNumber ?? "")" }.joined(separator: ",")
        let key = "\(targetIdx)|\(pxKey)|\(pyKey)|\(itemsSig)"
        if hoverPeek?.id == key {
            return
        }

        let cacheKeyString = "\(ObjectIdentifier(doc))|\(key)"
        if let cached = HoverPeekImageCache.shared.object(forKey: cacheKeyString as NSString) {
            hoverPeekWorkItem?.cancel()
            hoverPeekWorkItem = nil
            lastHoverPeekKey = key
            hoverPeek = HoverPeekContext(
                id: key,
                items: cached.items,
                anchorPoint: anchorPoint,
                groupSummaryLabel: cached.groupSummaryLabel
            )
            return
        }

        if lastHoverPeekKey == key {
            return
        }
        lastHoverPeekKey = key
        hoverPeekWorkItem?.cancel()
        hoverPeekGeneration &+= 1
        let gen = hoverPeekGeneration

        let hints: [SiblingHint] = siblingLinks.compactMap { sib in
            guard let sp = sib.destination.page else { return nil }
            let idx = doc.index(for: sp)
            guard idx >= 0 else { return nil }
            return SiblingHint(exactText: sib.exactText, pageIndex: idx, destPoint: sib.destination.point)
        }

        let inputs = UncheckedHoverRenderInputs(
            document: doc,
            pageIndex: targetIdx,
            destPoint: dest.point,
            linkText: linkText,
            exactLinkText: exactLinkText,
            requestedItems: requested,
            groupSummaryLabel: multi.groupSummaryLabel,
            siblingHints: hints
        )

        let debounce = DispatchWorkItem { [weak self] in
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let isMulti = inputs.requestedItems.count > 1
                let directCls = HoverPeekLinkClassifier.classify(linkText: inputs.linkText, exactText: inputs.exactLinkText)

                func canonicalNum(_ c: HoverPeekLinkClassification) -> String {
                    let n = (c.kind == .equation ? (c.targetNumber ?? c.baseNumber) : (c.baseNumber ?? c.targetNumber)) ?? ""
                    return n.uppercased()
                }

                // Pre-classify sibling links on the hovered phrase so explicit sibling destinations (e.g. "4" -> Page 5) hit in O(1)
                var siblingMap: [String: (pageIndex: Int, point: CGPoint)] = [:]
                for h in inputs.siblingHints {
                    let sCls = HoverPeekLinkClassifier.classify(linkText: inputs.linkText, exactText: h.exactText)
                    if sCls.kind.isHoverPeekEnabled {
                        let k = "\(sCls.kind.rawValue):\(canonicalNum(sCls))"
                        if siblingMap[k] == nil {
                            siblingMap[k] = (h.pageIndex, h.destPoint)
                        }
                    }
                    // Also index bare number tokens (e.g. "4" or "(3)") directly against any matching kind
                    let cleanedTok = HoverPeekLinkClassifier.stripSubpanelSuffix(
                        h.exactText.trimmingCharacters(in: CharacterSet(charactersIn: "()[].,;: \t\n"))
                    ).uppercased()
                    if !cleanedTok.isEmpty {
                        for kind in [HoverPeekTargetKind.figure, .table, .equation] {
                            let bareKey = "\(kind.rawValue):\(cleanedTok)"
                            if siblingMap[bareKey] == nil {
                                siblingMap[bareKey] = (h.pageIndex, h.destPoint)
                            }
                        }
                    }
                }

                var renderedItems: [HoverPeekItem] = []
                var seenRectKeys = Set<String>()
                var runningPageIdx = inputs.pageIndex

                if !isMulti, let singleReq = inputs.requestedItems.first {
                    // Single-item path: try target page first, and if exact requested number lives on an adjacent page, resolve across doc
                    var resolvedPageIdx = inputs.pageIndex
                    var resolvedCrop: HoverPeekCropResult?
                    if let page = inputs.document.page(at: inputs.pageIndex) {
                        if let exactOnTarget = HoverPeekGeometry.computeSmartCropExactNumber(
                            forPage: page,
                            destinationPoint: inputs.destPoint,
                            kind: singleReq.kind,
                            baseNumber: singleReq.baseNumber,
                            targetNumber: singleReq.targetNumber,
                            displayLabel: singleReq.displayLabel
                        ) {
                            resolvedCrop = exactOnTarget
                        } else if let crossHit = DocLayoutCoreMLEngine.shared.resolveTargetAcrossDocument(
                            in: inputs.document,
                            preferredPageIndex: inputs.pageIndex,
                            preferredPoint: inputs.destPoint,
                            kind: singleReq.kind,
                            baseNumber: singleReq.baseNumber,
                            targetNumber: singleReq.targetNumber,
                            displayLabel: singleReq.displayLabel
                        ) {
                            resolvedPageIdx = crossHit.pageIndex
                            resolvedCrop = crossHit.crop
                        } else {
                            let fallback = HoverPeekGeometry.computeSmartCrop(
                                forPage: page,
                                destinationPoint: inputs.destPoint,
                                linkText: inputs.linkText,
                                exactLinkText: inputs.exactLinkText
                            )
                            if fallback.isValidTarget && fallback.targetKind.isHoverPeekEnabled {
                                resolvedCrop = fallback
                            }
                        }
                    }

                    if let crop = resolvedCrop,
                       crop.isValidTarget,
                       crop.targetKind.isHoverPeekEnabled,
                       let page = inputs.document.page(at: resolvedPageIdx),
                       let nsImg = Self.renderHighResCropImage(page: page, crop: crop, isMultiGrid: false) {
                        renderedItems.append(HoverPeekItem(
                            id: "\(resolvedPageIdx)|\(singleReq.kind.rawValue)|\(canonicalNum(singleReq))",
                            targetPageIndex: resolvedPageIdx,
                            previewImage: nsImg,
                            focusRatioFromTop: crop.focusRatioFromTop,
                            targetKind: crop.targetKind,
                            displayLabel: crop.displayLabel ?? singleReq.displayLabel
                        ))
                    }
                } else {
                    // Multi-item grid path (2..9 items across same or multiple pages)
                    let directKey = "\(directCls.kind.rawValue):\(canonicalNum(directCls))"
                    for req in inputs.requestedItems {
                        let reqKey = "\(req.kind.rawValue):\(canonicalNum(req))"
                        let prefPage: Int
                        let prefPt: CGPoint?
                        if reqKey == directKey {
                            prefPage = inputs.pageIndex
                            prefPt = inputs.destPoint
                        } else if let sib = siblingMap[reqKey] {
                            prefPage = sib.pageIndex
                            prefPt = sib.point
                        } else {
                            prefPage = runningPageIdx
                            prefPt = nil
                        }

                        guard let hit = DocLayoutCoreMLEngine.shared.resolveTargetAcrossDocument(
                            in: inputs.document,
                            preferredPageIndex: prefPage,
                            preferredPoint: prefPt,
                            kind: req.kind,
                            baseNumber: req.baseNumber,
                            targetNumber: req.targetNumber,
                            displayLabel: req.displayLabel
                        ),
                        hit.crop.isValidTarget,
                        hit.crop.targetKind.isHoverPeekEnabled,
                        let page = inputs.document.page(at: hit.pageIndex) else {
                            continue
                        }

                        runningPageIdx = hit.pageIndex
                        let r = hit.crop.cropRect
                        let dedupRectKey = "\(hit.pageIndex)|\(Int((r.minX / 6.0).rounded()))|\(Int((r.minY / 6.0).rounded()))|\(Int((r.width / 6.0).rounded()))|\(Int((r.height / 6.0).rounded()))"
                        if seenRectKeys.contains(dedupRectKey) {
                            continue
                        }
                        seenRectKeys.insert(dedupRectKey)

                        if let nsImg = Self.renderHighResCropImage(
                            page: page,
                            crop: hit.crop,
                            isMultiGrid: inputs.requestedItems.count > 1
                        ) {
                            renderedItems.append(HoverPeekItem(
                                id: "\(hit.pageIndex)|\(reqKey)",
                                targetPageIndex: hit.pageIndex,
                                previewImage: nsImg,
                                focusRatioFromTop: hit.crop.focusRatioFromTop,
                                targetKind: hit.crop.targetKind,
                                displayLabel: hit.crop.displayLabel ?? req.displayLabel
                            ))
                        }
                    }
                }

                guard !renderedItems.isEmpty else {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.hoverPeekGeneration == gen else { return }
                        self.hoverPeek = nil
                    }
                    return
                }

                let summaryLabel: String? = {
                    if renderedItems.count == 1 {
                        return renderedItems[0].displayLabel
                    }
                    return renderedItems.compactMap(\.displayLabel).joined(separator: " · ")
                }()

                DispatchQueue.main.async { [weak self] in
                    guard let self, self.hoverPeekGeneration == gen else { return }
                    let entry = HoverPeekCacheEntry(items: renderedItems, groupSummaryLabel: summaryLabel)
                    HoverPeekImageCache.shared.setObject(entry, forKey: cacheKeyString as NSString)
                    self.hoverPeek = HoverPeekContext(
                        id: key,
                        items: renderedItems,
                        anchorPoint: anchorPoint,
                        groupSummaryLabel: summaryLabel
                    )
                }
            }
        }
        hoverPeekWorkItem = debounce
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(40), execute: debounce)
    }

    public func dismissHoverPeek() {
        hoverPeekWorkItem?.cancel()
        hoverPeekWorkItem = nil
        hoverPeekGeneration &+= 1
        lastHoverPeekKey = nil
        if hoverPeek != nil {
            hoverPeek = nil
        }
    }

    // MARK: - #5 Formula / Figure Area Box Export (300 DPI PNG & Vector PDF Slice)

    public func copyAreaAnnotationAsPNG(dpi: CGFloat = 300) {
        guard let ctx = editingAnnotation, ctx.kind == .rectangle else { return }
        let rect = ctx.annotation.bounds.standardized
        guard rect.width >= 2, rect.height >= 2 else { return }

        let scale = dpi / 72.0
        let pixelW = max(1, Int((rect.width * scale).rounded()))
        let pixelH = max(1, Int((rect.height * scale).rounded()))

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let cgCtx = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo.rawValue
        ) else { return }

        cgCtx.interpolationQuality = .high
        cgCtx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        cgCtx.fill(CGRect(x: 0, y: 0, width: pixelW, height: pixelH))
        cgCtx.scaleBy(x: scale, y: scale)
        cgCtx.translateBy(x: -rect.minX, y: -rect.minY)

        let prevDisplays = ctx.page.displaysAnnotations
        ctx.page.displaysAnnotations = false
        ctx.page.draw(with: .cropBox, to: cgCtx)
        ctx.page.displaysAnnotations = prevDisplays

        guard let cgImage = cgCtx.makeImage() else { return }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        rep.size = NSSize(width: rect.width, height: rect.height)
        guard let pngData = rep.representation(using: .png, properties: [:]) else { return }

        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(pngData, forType: .png)
        let s = AppSettings.shared
        showToast(s.t("已复制 \(Int(dpi)) DPI 高清图（\(pixelW)×\(pixelH)）", "Copied \(Int(dpi)) DPI PNG (\(pixelW)×\(pixelH))"))
    }

    public func copyAreaAnnotationAsPDFSlice() {
        guard let ctx = editingAnnotation, ctx.kind == .rectangle else { return }
        let rect = ctx.annotation.bounds.standardized
        guard rect.width >= 2, rect.height >= 2 else { return }

        let mutableData = NSMutableData()
        var mediaBox = CGRect(x: 0, y: 0, width: rect.width, height: rect.height)
        guard let consumer = CGDataConsumer(data: mutableData as CFMutableData),
              let pdfCtx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            return
        }

        pdfCtx.beginPDFPage(nil)
        pdfCtx.translateBy(x: -rect.minX, y: -rect.minY)
        let prevDisplays = ctx.page.displaysAnnotations
        ctx.page.displaysAnnotations = false
        ctx.page.draw(with: .cropBox, to: pdfCtx)
        ctx.page.displaysAnnotations = prevDisplays
        pdfCtx.endPDFPage()
        pdfCtx.closePDF()

        let pdfData = mutableData as Data
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(pdfData, forType: .pdf)
        let s = AppSettings.shared
        showToast(s.t("已复制矢量 PDF 切片（可粘贴至 Illustrator / Keynote）", "Copied vector PDF slice"))
    }

    // MARK: - #6 Scientific Asset Helper

    public func copyScientificAssetToPasteboard() {
        guard let img = assetImage, let tiff = img.tiffRepresentation else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(tiff, forType: .tiff)
        let s = AppSettings.shared
        showToast(s.t("已复制科研素材图像", "Copied scientific asset image"))
    }

    // MARK: - #7 LaTeX Forward Sync

    public func applyForwardSync(page oneBasedPage: Int, line: Int?) {
        guard document != nil else { return }
        jumpToPage(oneBasedPage)
        let s = AppSettings.shared
        if let line {
            forwardSyncLabel = s.t("正向同步 · 第 \(oneBasedPage) 页（源码第 \(line) 行）", "Forward Sync · Page \(oneBasedPage) (Line \(line))")
        } else {
            forwardSyncLabel = s.t("正向同步 · 第 \(oneBasedPage) 页", "Forward Sync · Page \(oneBasedPage)")
        }
        forwardSyncPulseToken += 1
        showToast(forwardSyncLabel ?? "")
    }

    // MARK: - #9 Pre-Submission PDF Preflight & Anonymize

    public func computePreflightReport() -> PDFPreflightReport? {
        guard let doc = document else { return nil }
        let fileSize: Int64 = {
            guard let url = fileURL,
                  let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let num = attrs[.size] as? NSNumber else { return 0 }
            return num.int64Value
        }()
        return PDFPreflightEngine.inspect(document: doc, fileSizeBytes: fileSize)
    }

    public func exportAnonymizedFlattenedPDF(includeAnnotationAppearance: Bool = true) {
        guard let doc = document else { return }
        let s = AppSettings.shared
        let baseName = fileURL?.deletingPathExtension().lastPathComponent ?? "Manuscript"
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(baseName)-anonymous.pdf"
        panel.allowedContentTypes = [.pdf]
        if panel.runModal() == .OK, let dest = panel.url {
            do {
                try PDFPreflightEngine.exportAnonymizedFlattenedPDF(
                    from: doc,
                    to: dest,
                    includeAnnotationAppearance: includeAnnotationAppearance
                )
                showToast(s.t("已导出匿名展平 PDF：\(dest.lastPathComponent)", "Exported anonymized PDF: \(dest.lastPathComponent)"))
            } catch {
                showToast(s.t("匿名导出失败：\(error.localizedDescription)", "Anonymize export failed: \(error.localizedDescription)"), isError: true)
            }
        }
    }

    // MARK: - #10 Navigation History Stack (⌘[ / ⌘])

    public func currentJumpPoint() -> ViewportJumpPoint? {
        guard let snap = captureViewportSnapshot() else { return nil }
        return ViewportJumpPoint(
            pageIndex: snap.pageIndex,
            pointX: snap.pointX,
            pointY: snap.pointY,
            scaleFactor: snap.scaleFactor,
            autoScales: snap.autoScales
        )
    }

    public func recordJumpAnchorBeforeNavigation() {
        guard !isNavigatingHistory, let pt = currentJumpPoint() else { return }
        navHistory.recordJump(from: pt)
        canGoBack = navHistory.canGoBack
        canGoForward = navHistory.canGoForward
    }

    public func navigateBack() {
        guard let current = currentJumpPoint(),
              let target = navHistory.goBack(current: current) else { return }
        applyHistoryTarget(target)
    }

    public func navigateForward() {
        guard let current = currentJumpPoint(),
              let target = navHistory.goForward(current: current) else { return }
        applyHistoryTarget(target)
    }

    private func applyHistoryTarget(_ target: ViewportJumpPoint) {
        canGoBack = navHistory.canGoBack
        canGoForward = navHistory.canGoForward
        guard let pdfView, let doc = pdfView.document,
              target.pageIndex >= 0, target.pageIndex < doc.pageCount,
              let page = doc.page(at: target.pageIndex) else { return }
        isNavigatingHistory = true
        defer { isNavigatingHistory = false }
        (pdfView as? InteractivePDFView)?.onExplicitNavigation?()
        currentPageIndex = target.pageIndex
        let dest = PDFDestination(page: page, at: NSPoint(x: target.pointX, y: target.pointY))
        pdfView.go(to: dest)
    }

    // MARK: - Phase 3: Lazy Single-Pass Research Index

    private final class UncheckedPDFBox: @unchecked Sendable {
        let document: PDFDocument
        init(_ document: PDFDocument) { self.document = document }
    }

    public func invalidateResearchIndex() {
        researchIndexGeneration &+= 1
        indexedResearchDocGeneration = -1
        indexedResearchMutationToken = -1
        isIndexingResearch = false
        if researchIndex != .empty {
            researchIndex = .empty
        }
    }

    public func ensureResearchIndexLoaded(force: Bool = false) {
        guard let doc = document, doc.pageCount > 0 else {
            invalidateResearchIndex()
            return
        }
        if !force,
           indexedResearchDocGeneration == documentGeneration,
           indexedResearchMutationToken == pageMutationToken,
           !isIndexingResearch {
            return
        }

        researchIndexGeneration &+= 1
        let gen = researchIndexGeneration
        let targetDocGen = documentGeneration
        let targetMutTok = pageMutationToken
        isIndexingResearch = true

        let box = UncheckedPDFBox(doc)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let pageTexts = ResearchDocumentIndexer.extractPageTexts(from: box.document)
            let built = ResearchDocumentIndexer.buildIndex(pageTexts: pageTexts)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.researchIndexGeneration == gen else { return }
                self.researchIndex = built
                self.indexedResearchDocGeneration = targetDocGen
                self.indexedResearchMutationToken = targetMutTok
                self.isIndexingResearch = false
            }
        }
    }

    public func jumpToResearchOccurrence(pageIndex: Int, token: String?) {
        guard let doc = document, pageIndex >= 0, pageIndex < doc.pageCount else { return }
        jumpToPage(pageIndex + 1)
        guard let pdfView, let page = doc.page(at: pageIndex),
              let token, !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        let matches = doc.findString(token, withOptions: [.caseInsensitive])
        if let onPage = matches.first(where: { $0.pages.contains(page) }) {
            pdfView.setCurrentSelection(onPage, animate: true)
            pdfView.go(to: onPage)
        }
    }

    // MARK: - Background Zero-Latency CoreML Layout Pre-Indexing (DocLayout-YOLO + MinerU Vector Snap)

    public func scheduleHoverPeekLayoutPrewarm(invalidateExisting: Bool = false) {
        hoverLayoutPrewarmTask?.cancel()
        hoverLayoutPrewarmTask = nil

        if invalidateExisting {
            HoverPeekImageCache.shared.removeAllObjects()
            DocLayoutCoreMLEngine.shared.invalidateCache(for: fileURL)
        }

        guard let doc = document, doc.pageCount > 0 else { return }
        let box = UncheckedPDFBox(doc)
        let anchorPage = currentPageIndex

        hoverLayoutPrewarmTask = Task.detached(priority: .utility) {
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled, DocLayoutCoreMLEngine.shared.isAvailable else { return }

            let pdfDoc = box.document
            let totalPages = pdfDoc.pageCount
            guard totalPages > 0 else { return }

            var highPriorityPages = Set<Int>()
            var secondaryLinkPages = Set<Int>()

            for pIdx in 0..<totalPages {
                if Task.isCancelled { return }
                autoreleasepool {
                    guard let page = pdfDoc.page(at: pIdx) else { return }
                    let pBounds = page.bounds(for: .cropBox)
                    for annot in page.annotations {
                        let subtype = annot.type ?? ""
                        guard subtype == "Link" || subtype == PDFAnnotationSubtype.link.rawValue || subtype.hasSuffix("Link") else {
                            continue
                        }
                        let dest = annot.destination ?? (annot.action as? PDFActionGoTo)?.destination
                        guard let targetPage = dest?.page else { continue }
                        let targetIdx = pdfDoc.index(for: targetPage)
                        guard targetIdx >= 0, targetIdx < totalPages else { continue }

                        let exactRect = annot.bounds.intersection(pBounds)
                        let contextRect = annot.bounds.insetBy(dx: -42.0, dy: -2.0).intersection(pBounds)
                        let exactStr = exactRect.isNull ? nil : page.selection(for: exactRect)?.string
                        let ctxStr = contextRect.isNull ? nil : page.selection(for: contextRect)?.string
                        let cls = HoverPeekLinkClassifier.classify(linkText: ctxStr, exactText: exactStr)
                        if cls.kind.isHoverPeekEnabled {
                            highPriorityPages.insert(targetIdx)
                        } else if cls.kind != .reference {
                            secondaryLinkPages.insert(targetIdx)
                        }
                    }
                }
            }

            let orderedPrimary = highPriorityPages.sorted { abs($0 - anchorPage) < abs($1 - anchorPage) }
            let orderedSecondary = secondaryLinkPages
                .subtracting(highPriorityPages)
                .sorted { abs($0 - anchorPage) < abs($1 - anchorPage) }
            let queue = Array((orderedPrimary + orderedSecondary).prefix(32))

            DocLayoutCoreMLEngine.shared.warmupModel()
            for targetIdx in queue {
                if Task.isCancelled { return }
                autoreleasepool {
                    if let targetPage = pdfDoc.page(at: targetIdx) {
                        _ = DocLayoutCoreMLEngine.shared.layoutIndex(for: targetPage)
                    }
                }
                try? await Task.sleep(nanoseconds: 40_000_000)
            }
        }
    }
}
