import AppKit
import CoreGraphics
import Foundation
import PDFKit
import SwiftUI
import VellumCore

public struct HoverPeekSiblingLink: @unchecked Sendable {
    public let exactText: String
    public let destination: PDFDestination

    public init(exactText: String, destination: PDFDestination) {
        self.exactText = exactText
        self.destination = destination
    }
}

public struct HoverPeekItem: Equatable, Identifiable {
    public let id: String
    public let targetPageIndex: Int
    public let previewImage: NSImage
    public let focusRatioFromTop: CGFloat
    public let targetKind: HoverPeekTargetKind
    public let displayLabel: String?

    public init(id: String, targetPageIndex: Int, previewImage: NSImage, focusRatioFromTop: CGFloat, targetKind: HoverPeekTargetKind, displayLabel: String?) {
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

public struct HoverPeekContext: Equatable {
    public let id: String
    public let items: [HoverPeekItem]
    public let anchorPoint: CGPoint
    public let groupSummaryLabel: String?

    public init(id: String, items: [HoverPeekItem], anchorPoint: CGPoint, groupSummaryLabel: String? = nil) {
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
        let c = NSCache<NSString, HoverPeekCacheEntry>()
        c.countLimit = 40
        return c
    }()
}

private struct SiblingHint: Sendable {
    let exactText: String
    let pageIndex: Int
    let destPoint: CGPoint
}

private struct HoverRenderJob: @unchecked Sendable {
    let document: PDFDocument
    let pageIndex: Int
    let destPoint: CGPoint
    let linkText: String?
    let exactLinkText: String?
    let requestedItems: [HoverPeekLinkClassification]
    let siblingHints: [SiblingHint]
}

private struct UncheckedPDFBox: @unchecked Sendable {
    let document: PDFDocument
}

extension ReaderState {
    nonisolated private static func renderHighResCropImage(page: PDFPage, crop: HoverPeekCropResult, isMultiGrid: Bool) -> NSImage? {
        let maxCropDim = max(crop.cropRect.width, crop.cropRect.height)
        guard maxCropDim >= 2.0 else { return nil }
        let cfg = HoverPeekConfig.shared
        let maxEdge = isMultiGrid ? cfg.multiGridMaxPixelEdge : cfg.singleMaxPixelEdge
        let scale = max(2.2, min(cfg.renderDPI / 72.0, maxEdge / maxCropDim))
        guard let rendered = PageStructuralOps.renderUprightCGImage(
            page: page, uprightRect: crop.cropRect, scale: scale, includeAnnotations: false, postRotationDegrees: crop.displayRotationDegrees
        ) else { return nil }
        return NSImage(cgImage: rendered.image, size: NSSize(width: rendered.pointSize.width, height: rendered.pointSize.height))
    }

    nonisolated private static func resolveHoverTarget(
        req: HoverPeekLinkClassification,
        reqKey: String,
        isMulti: Bool,
        job: HoverRenderJob,
        directKey: String,
        siblingMap: [String: (pageIndex: Int, point: CGPoint)],
        runningPageIdx: Int
    ) -> (pageIndex: Int, crop: HoverPeekCropResult)? {
        if !isMulti, let page = job.document.page(at: job.pageIndex) {
            if let exact = HoverPeekGeometry.computeSmartCropExactNumber(
                forPage: page, destinationPoint: job.destPoint, kind: req.kind,
                baseNumber: req.baseNumber, targetNumber: req.targetNumber, displayLabel: req.displayLabel
            ) { return (job.pageIndex, exact) }
            if let cross = DocLayoutCoreMLEngine.shared.resolveTargetAcrossDocument(
                in: job.document, preferredPageIndex: job.pageIndex, preferredPoint: job.destPoint,
                kind: req.kind, baseNumber: req.baseNumber, targetNumber: req.targetNumber, displayLabel: req.displayLabel
            ) { return cross }
            let fb = HoverPeekGeometry.computeSmartCrop(forPage: page, destinationPoint: job.destPoint, linkText: job.linkText, exactLinkText: job.exactLinkText)
            return (fb.isValidTarget && fb.targetKind.isHoverPeekEnabled) ? (job.pageIndex, fb) : nil
        }

        let (prefPage, prefPt): (Int, CGPoint?) = reqKey == directKey
            ? (job.pageIndex, job.destPoint)
            : (siblingMap[reqKey].map { ($0.pageIndex, $0.point) } ?? (runningPageIdx, nil))
        return DocLayoutCoreMLEngine.shared.resolveTargetAcrossDocument(
            in: job.document, preferredPageIndex: prefPage, preferredPoint: prefPt,
            kind: req.kind, baseNumber: req.baseNumber, targetNumber: req.targetNumber, displayLabel: req.displayLabel
        )
    }

    public func updateHoverPeek(
        for destination: PDFDestination?,
        linkText: String? = nil,
        exactLinkText: String? = nil,
        siblingLinks: [HoverPeekSiblingLink] = [],
        anchorPoint: CGPoint
    ) {
        guard let dest = destination, let targetPage = dest.page, let doc = document else {
            dismissHoverPeek()
            return
        }
        let targetIdx = doc.index(for: targetPage)
        let requested = HoverPeekLinkClassifier.classifyMulti(linkText: linkText, exactText: exactLinkText).enabledItems
        guard targetIdx >= 0, !requested.isEmpty else {
            dismissHoverPeek()
            return
        }

        let pxKey = dest.point.x.isFinite && abs(dest.point.x) < 1e7 ? Int(dest.point.x.rounded()) : -1
        let pyKey = dest.point.y.isFinite && abs(dest.point.y) < 1e7 ? Int(dest.point.y.rounded()) : -1
        let key = "\(targetIdx)|\(pxKey)|\(pyKey)|\(requested.map(HoverPeekLinkClassifier.canonicalDedupKey).joined(separator: ","))"
        if hoverPeek?.id == key { return }

        let cacheKey = "\(ObjectIdentifier(doc))|\(key)"
        if let cached = HoverPeekImageCache.shared.object(forKey: cacheKey as NSString) {
            hoverPeekWorkItem?.cancel()
            hoverPeekWorkItem = nil
            lastHoverPeekKey = key
            hoverPeek = HoverPeekContext(id: key, items: cached.items, anchorPoint: anchorPoint, groupSummaryLabel: cached.groupSummaryLabel)
            return
        }
        if lastHoverPeekKey == key { return }

        lastHoverPeekKey = key
        hoverPeekWorkItem?.cancel()
        hoverPeekGeneration &+= 1
        let gen = hoverPeekGeneration

        let hints: [SiblingHint] = siblingLinks.compactMap { sib in
            guard let sp = sib.destination.page else { return nil }
            let idx = doc.index(for: sp)
            return idx >= 0 ? SiblingHint(exactText: sib.exactText, pageIndex: idx, destPoint: sib.destination.point) : nil
        }
        let job = HoverRenderJob(
            document: doc, pageIndex: targetIdx, destPoint: dest.point,
            linkText: linkText, exactLinkText: exactLinkText, requestedItems: requested, siblingHints: hints
        )

        let debounce = DispatchWorkItem { [weak self] in
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let isMulti = job.requestedItems.count > 1
                let directKey = HoverPeekLinkClassifier.canonicalDedupKey(
                    HoverPeekLinkClassifier.classify(linkText: job.linkText, exactText: job.exactLinkText)
                )
                var siblingMap: [String: (pageIndex: Int, point: CGPoint)] = [:]
                for hint in job.siblingHints {
                    let sCls = HoverPeekLinkClassifier.classify(linkText: job.linkText, exactText: hint.exactText)
                    if sCls.kind.isHoverPeekEnabled {
                        let k = HoverPeekLinkClassifier.canonicalDedupKey(sCls)
                        if siblingMap[k] == nil { siblingMap[k] = (hint.pageIndex, hint.destPoint) }
                    }
                    let bare = HoverPeekLinkClassifier.stripSubpanelSuffix(
                        hint.exactText.trimmingCharacters(in: CharacterSet(charactersIn: "()[].,;: \t\n"))
                    ).uppercased()
                    if !bare.isEmpty {
                        for kind in [HoverPeekTargetKind.figure, .table, .equation] where siblingMap["\(kind.rawValue):\(bare)"] == nil {
                            siblingMap["\(kind.rawValue):\(bare)"] = (hint.pageIndex, hint.destPoint)
                        }
                    }
                }

                var renderedItems: [HoverPeekItem] = []
                var seenRectKeys = Set<String>()
                var runningPageIdx = job.pageIndex

                for req in job.requestedItems {
                    let reqKey = HoverPeekLinkClassifier.canonicalDedupKey(req)
                    guard let hit = Self.resolveHoverTarget(
                        req: req, reqKey: reqKey, isMulti: isMulti, job: job,
                        directKey: directKey, siblingMap: siblingMap, runningPageIdx: runningPageIdx
                    ), hit.crop.isValidTarget, hit.crop.targetKind.isHoverPeekEnabled,
                    let page = job.document.page(at: hit.pageIndex) else { continue }

                    runningPageIdx = hit.pageIndex
                    if isMulti {
                        let r = hit.crop.cropRect
                        let rKey = "\(hit.pageIndex)|\(Int((r.minX / 6.0).rounded()))|\(Int((r.minY / 6.0).rounded()))|\(Int((r.width / 6.0).rounded()))|\(Int((r.height / 6.0).rounded()))"
                        guard seenRectKeys.insert(rKey).inserted else { continue }
                    }
                    if let nsImg = Self.renderHighResCropImage(page: page, crop: hit.crop, isMultiGrid: isMulti) {
                        renderedItems.append(HoverPeekItem(
                            id: "\(hit.pageIndex)|\(reqKey)", targetPageIndex: hit.pageIndex, previewImage: nsImg,
                            focusRatioFromTop: hit.crop.focusRatioFromTop, targetKind: hit.crop.targetKind,
                            displayLabel: hit.crop.displayLabel ?? req.displayLabel
                        ))
                    }
                }

                let summary = renderedItems.count == 1 ? renderedItems[0].displayLabel : renderedItems.compactMap(\.displayLabel).joined(separator: " · ")
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.hoverPeekGeneration == gen else { return }
                    guard !renderedItems.isEmpty else { self.hoverPeek = nil; return }
                    HoverPeekImageCache.shared.setObject(HoverPeekCacheEntry(items: renderedItems, groupSummaryLabel: summary), forKey: cacheKey as NSString)
                    self.hoverPeek = HoverPeekContext(id: key, items: renderedItems, anchorPoint: anchorPoint, groupSummaryLabel: summary)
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
        if hoverPeek != nil { hoverPeek = nil }
    }

    public func copyAreaAnnotationAsPNG(dpi: CGFloat = 300) {
        guard let ctx = editingAnnotation, ctx.kind == .rectangle,
              let rendered = PageStructuralOps.renderRawSliceCGImage(page: ctx.page, rawRect: ctx.annotation.bounds, dpi: dpi) else { return }
        let rep = NSBitmapImageRep(cgImage: rendered.image)
        rep.size = NSSize(width: rendered.pointSize.width, height: rendered.pointSize.height)
        guard let pngData = rep.representation(using: .png, properties: [:]) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(pngData, forType: .png)
        showToast(AppSettings.shared.t("已复制 \(Int(dpi)) DPI 高清图（\(rendered.image.width)×\(rendered.image.height)）", "Copied \(Int(dpi)) DPI PNG (\(rendered.image.width)×\(rendered.image.height))"))
    }

    public func copyAreaAnnotationAsPDFSlice() {
        guard let ctx = editingAnnotation, ctx.kind == .rectangle,
              let pdfData = PageStructuralOps.renderRawSliceVectorPDF(page: ctx.page, rawRect: ctx.annotation.bounds) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(pdfData, forType: .pdf)
        showToast(AppSettings.shared.t("已复制矢量 PDF 切片（可粘贴至 Illustrator / Keynote）", "Copied vector PDF slice"))
    }

    public func copyScientificAssetToPasteboard() {
        guard let img = assetImage, let tiff = img.tiffRepresentation else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(tiff, forType: .tiff)
        showToast(AppSettings.shared.t("已复制科研素材图像", "Copied scientific asset image"))
    }

    public func applyForwardSync(page oneBasedPage: Int, line: Int?) {
        guard document != nil else { return }
        jumpToPage(oneBasedPage)
        let s = AppSettings.shared
        forwardSyncLabel = line.map { s.t("正向同步 · 第 \(oneBasedPage) 页（源码第 \($0) 行）", "Forward Sync · Page \(oneBasedPage) (Line \($0))") }
            ?? s.t("正向同步 · 第 \(oneBasedPage) 页", "Forward Sync · Page \(oneBasedPage)")
        forwardSyncPulseToken += 1
        showToast(forwardSyncLabel ?? "")
    }

    public func computePreflightReport() -> PDFPreflightReport? {
        guard let doc = document else { return nil }
        let size = (fileURL.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.size] as? NSNumber })?.int64Value ?? 0
        return PDFPreflightEngine.inspect(document: doc, fileSizeBytes: size)
    }

    public func exportAnonymizedFlattenedPDF(includeAnnotationAppearance: Bool = true) {
        guard let doc = document else { return }
        let baseName = fileURL?.deletingPathExtension().lastPathComponent ?? "Manuscript"
        runModalSaveExport(
            defaultFilename: "\(baseName)-anonymous.pdf",
            contentType: .pdf,
            failureZhPrefix: "匿名导出失败",
            failureEnPrefix: "Anonymize export failed"
        ) { dest in
            try PDFPreflightEngine.exportAnonymizedFlattenedPDF(from: doc, to: dest, includeAnnotationAppearance: includeAnnotationAppearance)
            return ("已导出匿名展平 PDF：\(dest.lastPathComponent)", "Exported anonymized PDF: \(dest.lastPathComponent)")
        }
    }

    public func currentJumpPoint() -> ViewportJumpPoint? {
        captureViewportSnapshot().map {
            ViewportJumpPoint(pageIndex: $0.pageIndex, pointX: $0.pointX, pointY: $0.pointY, scaleFactor: $0.scaleFactor, autoScales: $0.autoScales)
        }
    }

    public func recordJumpAnchorBeforeNavigation() {
        guard !isNavigatingHistory, let pt = currentJumpPoint() else { return }
        navHistory.recordJump(from: pt)
        canGoBack = navHistory.canGoBack
        canGoForward = navHistory.canGoForward
    }

    public func navigateBack() {
        if let cur = currentJumpPoint(), let target = navHistory.goBack(current: cur) { applyHistoryTarget(target) }
    }

    public func navigateForward() {
        if let cur = currentJumpPoint(), let target = navHistory.goForward(current: cur) { applyHistoryTarget(target) }
    }

    private func applyHistoryTarget(_ target: ViewportJumpPoint) {
        canGoBack = navHistory.canGoBack
        canGoForward = navHistory.canGoForward
        guard let pdfView, let doc = pdfView.document, target.pageIndex >= 0, target.pageIndex < doc.pageCount,
              let page = doc.page(at: target.pageIndex) else { return }
        isNavigatingHistory = true
        defer { isNavigatingHistory = false }
        (pdfView as? InteractivePDFView)?.onExplicitNavigation?()
        currentPageIndex = target.pageIndex
        pdfView.go(to: PDFDestination(page: page, at: NSPoint(x: target.pointX, y: target.pointY)))
    }

    public func invalidateResearchIndex() {
        researchIndexGeneration &+= 1
        indexedResearchDocGeneration = -1
        indexedResearchMutationToken = -1
        isIndexingResearch = false
        if researchIndex != .empty { researchIndex = .empty }
    }

    public func ensureResearchIndexLoaded(force: Bool = false) {
        guard let doc = document, doc.pageCount > 0 else {
            invalidateResearchIndex()
            return
        }
        if !force, indexedResearchDocGeneration == documentGeneration, indexedResearchMutationToken == pageMutationToken, !isIndexingResearch {
            return
        }
        researchIndexGeneration &+= 1
        let gen = researchIndexGeneration, targetDocGen = documentGeneration, targetMutTok = pageMutationToken
        isIndexingResearch = true
        let box = UncheckedPDFBox(document: doc)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let built = ResearchDocumentIndexer.buildIndex(pageTexts: ResearchDocumentIndexer.extractPageTexts(from: box.document))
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
        if let pdfView, let token, let onPage = ResearchDocumentIndexer.findFirstSelectionOnPage(in: doc, pageIndex: pageIndex, token: token) {
            pdfView.setCurrentSelection(onPage, animate: true)
            pdfView.go(to: onPage)
        }
    }

    public func scheduleHoverPeekLayoutPrewarm(invalidateExisting: Bool = false) {
        hoverLayoutPrewarmTask?.cancel()
        hoverLayoutPrewarmTask = nil
        if invalidateExisting {
            HoverPeekImageCache.shared.removeAllObjects()
            DocLayoutCoreMLEngine.shared.invalidateCache(for: fileURL)
        }
        guard let doc = document, doc.pageCount > 0 else { return }
        let box = UncheckedPDFBox(document: doc)
        let anchor = currentPageIndex
        hoverLayoutPrewarmTask = Task.detached(priority: .utility) {
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled, DocLayoutCoreMLEngine.shared.isAvailable else { return }
            let queue = PageStructuralOps.prioritizedHoverTargetPages(in: box.document, anchorPage: anchor, limit: 32)
            DocLayoutCoreMLEngine.shared.warmupModel()
            for targetIdx in queue {
                if Task.isCancelled { return }
                autoreleasepool {
                    if let targetPage = box.document.page(at: targetIdx) { _ = DocLayoutCoreMLEngine.shared.layoutIndex(for: targetPage) }
                }
                try? await Task.sleep(nanoseconds: 40_000_000)
            }
        }
    }
}
