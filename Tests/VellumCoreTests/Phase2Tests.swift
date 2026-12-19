import AppKit
import CoreGraphics
import Foundation
import PDFKit
import VellumCore

private struct Phase2TestFailure: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}

private func verify(_ condition: @autoclosure () -> Bool, _ message: String, file: StaticString = #file, line: UInt = #line) throws {
    if !condition() {
        throw Phase2TestFailure(message: "\(file):\(line): \(message)")
    }
}

private struct Phase2RNG {
    private var state: UInt64
    init(seed: UInt64) { self.state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func nextCGFloat(in range: ClosedRange<CGFloat>) -> CGFloat {
        let unit = CGFloat(next() & 0xFFFF) / CGFloat(0xFFFF)
        return range.lowerBound + unit * (range.upperBound - range.lowerBound)
    }
}

private func makePhase2PDF(pageCount: Int) -> PDFDocument {
    let doc = PDFDocument()
    let mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
    for i in 0..<pageCount {
        let data = NSMutableData()
        var box = mediaBox
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else {
            return doc
        }
        ctx.beginPDFPage(nil)
        ctx.setFillColor(CGColor(gray: 0.96, alpha: 1.0))
        ctx.fill(mediaBox)
        ctx.setStrokeColor(CGColor(red: 0.1, green: 0.2, blue: 0.4, alpha: 1.0))
        ctx.setLineWidth(1.5)
        for line in 0..<24 {
            let y = CGFloat(720 - line * 26)
            ctx.move(to: CGPoint(x: 54, y: y))
            ctx.addLine(to: CGPoint(x: 558 - CGFloat(((i + 1) * 19 + line * 7) % 120), y: y))
        }
        ctx.strokePath()
        ctx.endPDFPage()
        ctx.closePDF()
        if let pageDoc = PDFDocument(data: data as Data), let page = pageDoc.page(at: 0) {
            doc.insert(page, at: doc.pageCount)
        }
    }
    return doc
}

extension VellumTestRunner {
    static func testHoverPeekGeometryInvariants() throws {
        var rng = Phase2RNG(seed: 0x1010_2026)
        for trial in 0..<150 {
            let w = rng.nextCGFloat(in: 240...900)
            let h = rng.nextCGFloat(in: 320...1200)
            let originX = rng.nextCGFloat(in: -20...40)
            let originY = rng.nextCGFloat(in: -20...40)
            let pageBounds = CGRect(x: originX, y: originY, width: w, height: h)

            let pt: CGPoint?
            switch trial % 5 {
            case 0: pt = nil
            case 1: pt = CGPoint(x: CGFloat.greatestFiniteMagnitude, y: CGFloat.greatestFiniteMagnitude)
            case 2: pt = CGPoint(x: CGFloat.nan, y: CGFloat.infinity)
            default:
                pt = CGPoint(
                    x: rng.nextCGFloat(in: (originX - 50)...(originX + w + 50)),
                    y: rng.nextCGFloat(in: (originY - 50)...(originY + h + 50))
                )
            }

            let res = HoverPeekGeometry.computeCrop(pageBounds: pageBounds, destinationPoint: pt)
            try verify(res.cropRect.width > 0 && res.cropRect.height > 0, "Non-positive crop on trial \(trial)")
            try verify(res.cropRect.minX.isFinite && res.cropRect.minY.isFinite, "NaN/Inf crop on trial \(trial)")
            try verify(pageBounds.insetBy(dx: -1e-3, dy: -1e-3).contains(res.cropRect), "Crop escaped pageBounds on trial \(trial)")
            try verify(res.focusRatioFromTop >= 0 && res.focusRatioFromTop <= 1, "Focus ratio out of [0,1] on trial \(trial)")
        }
    }

    static func testVisualDiffSymmetryAndBenchmark() throws {
        let w = 64, h = 64
        let byteCount = w * h * 4
        let bufA = [UInt8](repeating: 255, count: byteCount)
        var bufB = bufA
        let same = bufA.withUnsafeBufferPointer { a in
            bufB.withUnsafeBufferPointer { b in
                VisualDiffEngine.computeBufferDiff(leftRGBA: a.baseAddress!, rightRGBA: b.baseAddress!, width: w, height: h)
            }
        }
        try verify(same.changedPixelCount == 0 && same.changedRatio == 0.0, "Identical buffers must yield 0 diff")

        for i in 0..<100 {
            bufB[i * 4] = 20
            bufB[i * 4 + 1] = 20
            bufB[i * 4 + 2] = 20
        }
        let ab = bufA.withUnsafeBufferPointer { a in
            bufB.withUnsafeBufferPointer { b in
                VisualDiffEngine.computeBufferDiff(leftRGBA: a.baseAddress!, rightRGBA: b.baseAddress!, width: w, height: h)
            }
        }
        let ba = bufB.withUnsafeBufferPointer { b in
            bufA.withUnsafeBufferPointer { a in
                VisualDiffEngine.computeBufferDiff(leftRGBA: b.baseAddress!, rightRGBA: a.baseAddress!, width: w, height: h)
            }
        }
        try verify(ab.changedPixelCount == 100, "Expected 100 changed pixels, got \(ab.changedPixelCount)")
        try verify(ab.changedPixelCount == ba.changedPixelCount, "VisualDiff symmetry violated")
        try verify(ab.diffImage != nil, "Diff overlay image must be produced")

        let doc = makePhase2PDF(pageCount: 2)
        guard let p1 = doc.page(at: 0), let p2 = doc.page(at: 1) else {
            throw Phase2TestFailure(message: "Missing synthetic pages")
        }
        let t0 = CFAbsoluteTimeGetCurrent()
        let naive = VisualDiffEngine.computePageDiff(leftPage: p1, rightPage: p2, maxDimension: 2600)
        let naiveMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0

        let t1 = CFAbsoluteTimeGetCurrent()
        let fast = VisualDiffEngine.computePageDiff(leftPage: p1, rightPage: p2, maxDimension: 640)
        let fastMs = max(0.01, (CFAbsoluteTimeGetCurrent() - t1) * 1000.0)
        let speedup = naiveMs / fastMs

        print(String(format: "  [BENCHMARK] VisualDiff (1 page): naive2600=%.2fms, fast640=%.2fms, speedup=%.1fx", naiveMs, fastMs, speedup))
        try verify(naive.changedPixelCount > 0 && fast.changedPixelCount > 0, "Expected non-zero diff between distinct pages")
        try verify(speedup >= 8.0, "Expected >=8x speedup from downsampled VisualDiff, got \(speedup)x")
    }

    static func testScientificAssetInspectorAndSVGSanitizer() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("vellum-assets-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let svgURL = dir.appendingPathComponent("figure1.svg")
        let maliciousSVG = """
        <svg xmlns="http://www.w3.org/2000/svg" width="800" height="600" viewBox="0 0 800 600">
          <script>alert('xss')</script>
          <rect width="100" height="100" onclick="steal()" fill="red"/>
          <a href="javascript:evil()"><text x="10" y="20">Label</text></a>
        </svg>
        """
        try maliciousSVG.write(to: svgURL, atomically: true, encoding: .utf8)

        let svgMeta = try ScientificAssetInspector.inspect(url: svgURL, allowedRoot: dir)
        try verify(svgMeta.kind == .svg, "Expected .svg kind")
        try verify(svgMeta.pixelWidth == 800 && svgMeta.pixelHeight == 600, "SVG dimensions mismatch")
        try verify(svgMeta.svgViewBox == "0 0 800 600", "SVG viewBox mismatch")
        try verify(svgMeta.svgStrippedScriptCount >= 3, "Expected >=3 stripped active elements, got \(svgMeta.svgStrippedScriptCount)")
        try verify(svgMeta.isJournalPrintReady, "Vector SVG should be journal print ready")

        let sanitized = ScientificAssetInspector.sanitizeSVGForOfflinePreview(maliciousSVG)
        try verify(!sanitized.html.lowercased().contains("<script"), "Sanitized SVG still contains <script>")
        try verify(!sanitized.html.lowercased().contains("onclick"), "Sanitized SVG still contains onclick")
        try verify(!sanitized.html.lowercased().contains("javascript:"), "Sanitized SVG still contains javascript:")
        try verify(sanitized.html.contains("default-src 'none'"), "Strict offline CSP missing")

        let pngURL = dir.appendingPathComponent("plot.png")
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 120,
            pixelsHigh: 80,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            throw Phase2TestFailure(message: "Failed to encode synthetic PNG")
        }
        try pngData.write(to: pngURL)
        let pngMeta = try ScientificAssetInspector.inspect(url: pngURL, allowedRoot: dir)
        try verify(pngMeta.kind == .rasterImage, "Expected rasterImage kind")
        try verify(pngMeta.pixelWidth == 120 && pngMeta.pixelHeight == 80, "PNG dimensions mismatch")
        let loadedCG = try ScientificAssetInspector.loadRasterCGImage(from: pngURL, allowedRoot: dir)
        try verify(loadedCG != nil, "Failed to load PNG CGImage")

        try verify(VellumDocumentKind.from(extension: "psd") == .psd, "PSD must map to .psd")
        try verify(VellumDocumentKind.from(extension: "exe") == nil, "Unsupported .exe must return nil")
    }

    static func testForwardSyncRouterFailClosed() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("vellum-sync-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let paperPath = dir.appendingPathComponent("paper.pdf").path
        let encoded = paperPath.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!
        let validURL = URL(string: "vellum://sync?file=\(encoded)&page=7&line=142&column=4")!
        let parsed = try ForwardSyncRouter.parse(url: validURL, allowedRoot: dir)
        if case let .sync(fileURL, page, line, col) = parsed {
            try verify(fileURL.lastPathComponent == "paper.pdf", "Wrong sync filename")
            try verify(page == 7 && line == 142 && col == 4, "Wrong sync coordinates")
        } else {
            throw Phase2TestFailure(message: "Expected .sync deep link")
        }

        let badURLs = [
            "http://sync?file=\(encoded)&page=1",
            "vellum://delete?file=\(encoded)&page=1",
            "vellum://sync?file=\(dir.path)/../secret.pdf&page=1",
            "vellum://sync?file=\(encoded)&page=0",
            "vellum://sync?file=\(encoded)&page=abc",
            "vellum://sync?file=\(dir.path)/notes.txt&page=1",
        ]
        for raw in badURLs {
            if let u = URL(string: raw) {
                var threw = false
                do { _ = try ForwardSyncRouter.parse(url: u, allowedRoot: dir) } catch { threw = true }
                try verify(threw, "Expected ForwardSyncRouter to reject: \(raw)")
            }
        }
    }

    static func testPDFPreflightAndAnonymizeRoundTrip() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("vellum-preflight-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let doc = makePhase2PDF(pageCount: 3)
        doc.documentAttributes = [
            PDFDocumentAttribute.authorAttribute: "Dr. Secret Author",
            PDFDocumentAttribute.creatorAttribute: "LaTeX Private Machine",
            PDFDocumentAttribute.titleAttribute: "Confidential Manuscript"
        ]
        if let p0 = doc.page(at: 0) {
            let annot = PDFAnnotation(bounds: CGRect(x: 50, y: 500, width: 120, height: 24), forType: .highlight, withProperties: nil)
            annot.contents = "Reviewer hidden note"
            p0.addAnnotation(annot)
        }

        let before = PDFPreflightEngine.inspect(document: doc, fileSizeBytes: 12345)
        try verify(before.pageCount == 3, "Expected 3 pages")
        try verify(before.annotationCount == 1, "Expected 1 annotation before flatten")
        try verify(before.metadata.hasIdentifyingMetadata, "Expected identifying metadata flag")
        try verify(before.metadata.author == "Dr. Secret Author", "Author mismatch")

        let outURL = dir.appendingPathComponent("anonymous.pdf")
        try PDFPreflightEngine.exportAnonymizedFlattenedPDF(from: doc, to: outURL, allowedRoot: dir)

        guard let anonDoc = PDFDocument(url: outURL) else {
            throw Phase2TestFailure(message: "Failed to reopen anonymized PDF")
        }
        let after = PDFPreflightEngine.inspect(document: anonDoc)
        try verify(after.pageCount == 3, "Anonymized PDF page count mismatch")
        try verify(after.annotationCount == 0 && after.formFieldCount == 0, "Anonymized PDF still contains interactive annotations")
        try verify(after.metadata.author == nil, "Author metadata was not stripped")
        try verify(after.metadata.creator == nil, "Creator metadata was not stripped")
        try verify(after.metadata.title == nil, "Title metadata was not stripped")
    }

    static func testNavigationHistoryAndCommandPalette() throws {
        var stack = NavigationHistoryStack(maxDepth: 5)
        let p0 = ViewportJumpPoint(pageIndex: 0, pointX: 10, pointY: 700, scaleFactor: 1.0, autoScales: true)
        let p1 = ViewportJumpPoint(pageIndex: 4, pointX: 10, pointY: 600, scaleFactor: 1.0, autoScales: true)
        let p2 = ViewportJumpPoint(pageIndex: 11, pointX: 10, pointY: 500, scaleFactor: 1.0, autoScales: true)

        stack.recordJump(from: p0)
        stack.recordJump(from: p0)
        try verify(stack.backStack.count == 1, "Consecutive duplicate jump must collapse")
        stack.recordJump(from: p1)

        let backTarget = stack.goBack(current: p2)
        try verify(backTarget == p1, "Expected back to p1")
        let fwdTarget = stack.goForward(current: p1)
        try verify(fwdTarget == p2, "Expected forward back to p2")

        for i in 0..<20 {
            stack.recordJump(from: ViewportJumpPoint(pageIndex: i, pointX: 0, pointY: 0, scaleFactor: 1.0, autoScales: true))
        }
        try verify(stack.backStack.count <= 5, "History stack exceeded maxDepth")

        try verify(CommandPaletteMatcher.parseDirectPageNumber("p42", pageCount: 100) == 42, "Failed to parse p42")
        try verify(CommandPaletteMatcher.parseDirectPageNumber("page 7", pageCount: 10) == 7, "Failed to parse page 7")
        try verify(CommandPaletteMatcher.parseDirectPageNumber("999", pageCount: 10) == nil, "Out-of-bounds page must return nil")

        let items = [
            CommandPaletteItem(id: "split", title: "Compare PDF in Split View", keywords: ["split", "分屏"]),
            CommandPaletteItem(id: "diff", title: "Toggle Visual Diff", keywords: ["diff", "对比"]),
            CommandPaletteItem(id: "preflight", title: "Pre-Submission Preflight", keywords: ["anonymize", "预检"]),
        ]
        let ranked = CommandPaletteMatcher.filterAndRank(query: "diff", items: items)
        try verify(ranked.first?.id == "diff", "Expected 'diff' ranked first")
        let zhRanked = CommandPaletteMatcher.filterAndRank(query: "分屏", items: items)
        try verify(zhRanked.first?.id == "split", "Expected Chinese keyword match for 分屏")
    }

    static func testHoverPeekSmartFigureIsolationAndSpeed() throws {
        // 1. Link classifier checks
        let cFig = HoverPeekLinkClassifier.classify(linkText: "see Fig. 4")
        try verify(cFig.kind == .figure && cFig.targetNumber == "4", "Expected figure 4, got \(cFig)")
        let cZh = HoverPeekLinkClassifier.classify(linkText: "如图 4 所示")
        try verify(cZh.kind == .figure && cZh.targetNumber == "4" && cZh.displayLabel == "图 4", "Expected 图 4, got \(cZh)")
        let cTab = HoverPeekLinkClassifier.classify(linkText: "Table 2")
        try verify(cTab.kind == .table && cTab.targetNumber == "2", "Expected table 2, got \(cTab)")
        let cEq = HoverPeekLinkClassifier.classify(linkText: "Eq. (3)")
        try verify(cEq.kind == .equation && cEq.targetNumber == "3", "Expected eq 3, got \(cEq)")
        let cRef = HoverPeekLinkClassifier.classify(linkText: "[12]")
        try verify(cRef.kind == .reference && cRef.targetNumber == "12", "Expected ref 12, got \(cRef)")

        // Scope gating: only Figure, Table, and Equation enable Hover Peek
        try verify(HoverPeekTargetKind.figure.isHoverPeekEnabled, "Figure must enable Hover Peek")
        try verify(HoverPeekTargetKind.table.isHoverPeekEnabled, "Table must enable Hover Peek")
        try verify(HoverPeekTargetKind.equation.isHoverPeekEnabled, "Equation must enable Hover Peek")
        try verify(!HoverPeekTargetKind.reference.isHoverPeekEnabled, "Reference must suppress Hover Peek")
        try verify(!HoverPeekTargetKind.generic.isHoverPeekEnabled, "Generic link must suppress Hover Peek")

        // Extended Figure / Table (S-prefix & Roman) / Equation / Exact-text precedence
        let cSub = HoverPeekLinkClassifier.classify(linkText: "Fig. 4a")
        try verify(cSub.kind == .figure && cSub.baseNumber == "4", "Expected figure baseNumber 4 from Fig. 4a, got \(cSub)")
        let cRange = HoverPeekLinkClassifier.classify(linkText: "Figure 2a–c")
        try verify(cRange.kind == .figure && cRange.baseNumber == "2", "Expected figure baseNumber 2 from Figure 2a–c, got \(cRange)")
        let cTabS = HoverPeekLinkClassifier.classify(linkText: "Table S2")
        try verify(cTabS.kind == .table && cTabS.targetNumber == "S2", "Expected table S2, got \(cTabS)")
        let cTabRoman = HoverPeekLinkClassifier.classify(linkText: "Table II")
        try verify(cTabRoman.kind == .table && cTabRoman.targetNumber == "II", "Expected table II, got \(cTabRoman)")
        let cBareEq = HoverPeekLinkClassifier.classify(linkText: "(3)")
        try verify(cBareEq.kind == .equation && cBareEq.targetNumber == "3", "Expected eq 3 from (3), got \(cBareEq)")
        let cExact = HoverPeekLinkClassifier.classify(linkText: "TableS1,Figure1c", exactText: "Figure1")
        try verify(cExact.kind == .figure && cExact.targetNumber == "1", "Exact link text must take precedence over surrounding TableS1, got \(cExact)")


        // 2. Build realistic 2-column synthetic PDF page:
        //    - Left column (x: 40..280, y: 80..720): dense body text noise
        //    - Right column top (x: 320..560, y: 480..700): Figure 4
        //    - Right column bottom (x: 320..560, y: 80..430): body text noise separated by 50pt float gap
        let mediaBox = CGRect(x: 0, y: 0, width: 600, height: 800)
        func makePage(_ draw: (CGContext) -> Void) -> PDFPage {
            let data = NSMutableData()
            var box = mediaBox
            let consumer = CGDataConsumer(data: data as CFMutableData)!
            let ctx = CGContext(consumer: consumer, mediaBox: &box, nil)!
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(gray: 1.0, alpha: 1.0))
            ctx.fill(mediaBox)
            draw(ctx)
            ctx.endPDFPage()
            ctx.closePDF()
            return PDFDocument(data: data as Data)!.page(at: 0)!
        }

        let twoColPage = makePage { ctx in
            ctx.setFillColor(CGColor(gray: 0.15, alpha: 1.0))
            // Left column body text noise
            for i in 0..<45 {
                let y = CGFloat(710 - i * 14)
                ctx.fill(CGRect(x: 40, y: y, width: 240, height: 6))
            }
            // Right column top: Figure 4 graphic box (x: 320..560, y: 480..700)
            ctx.setStrokeColor(CGColor(red: 0.1, green: 0.3, blue: 0.7, alpha: 1.0))
            ctx.setLineWidth(3.0)
            ctx.stroke(CGRect(x: 320, y: 480, width: 240, height: 220))
            ctx.fill(CGRect(x: 350, y: 520, width: 180, height: 140))
            // Right column bottom body text noise (y: 80..430 -> 50pt gap below Figure 4)
            ctx.setFillColor(CGColor(gray: 0.2, alpha: 1.0))
            for i in 0..<24 {
                let y = CGFloat(424 - i * 14)
                ctx.fill(CGRect(x: 320, y: y, width: 240, height: 6))
            }
        }

        let t0 = CFAbsoluteTimeGetCurrent()
        let res = HoverPeekGeometry.computeSmartCrop(
            forPage: twoColPage,
            destinationPoint: CGPoint(x: 320, y: 700),
            linkText: "图 4"
        )
        let smartMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        print(String(format: "  [BENCHMARK] HoverPeek SmartCrop (2-col Figure 4 isolation): %.2fms, crop=(x:%.0f, y:%.0f, w:%.0f, h:%.0f)",
                     smartMs, res.cropRect.minX, res.cropRect.minY, res.cropRect.width, res.cropRect.height))

        // Must exclude Left Column completely (minX >= 300) and exclude Bottom Text completely (minY >= 460)
        try verify(res.cropRect.minX >= 300, "Leaked into left column noise! minX=\(res.cropRect.minX)")
        try verify(res.cropRect.minY >= 460, "Leaked into bottom body text noise! minY=\(res.cropRect.minY)")
        // Must fully contain Figure 4 (x: 320..560, y: 480..700)
        try verify(res.cropRect.minX <= 322 && res.cropRect.maxX >= 558, "Horizontal figure clipped: \(res.cropRect)")
        try verify(res.cropRect.minY <= 482 && res.cropRect.maxY >= 698, "Vertical figure clipped: \(res.cropRect)")
        try verify(res.targetKind == .figure && !res.targetKind.showsFocusBand, "Figure should disable focus band")
        try verify(smartMs < 15.0, "SmartCrop too slow: \(smartMs)ms >= 15ms")

        // 3. Full-width Figure spanning both columns (x: 50..550, y: 500..720) with 2-col text below (y: 80..440)
        let fullWidthPage = makePage { ctx in
            ctx.setStrokeColor(CGColor(red: 0.1, green: 0.4, blue: 0.2, alpha: 1.0))
            ctx.setLineWidth(3.0)
            ctx.stroke(CGRect(x: 50, y: 500, width: 500, height: 220))
            ctx.setFillColor(CGColor(gray: 0.2, alpha: 1.0))
            ctx.fill(CGRect(x: 120, y: 550, width: 360, height: 120))
            for i in 0..<24 {
                let y = CGFloat(430 - i * 14)
                ctx.fill(CGRect(x: 40, y: y, width: 240, height: 6))
                ctx.fill(CGRect(x: 320, y: y, width: 240, height: 6))
            }
        }
        let fullRes = HoverPeekGeometry.computeSmartCrop(
            forPage: fullWidthPage,
            destinationPoint: CGPoint(x: 50, y: 720),
            linkText: "Figure 4"
        )
        try verify(fullRes.cropRect.width >= 490, "Full-width figure was wrongly split into 1 column: \(fullRes.cropRect)")
        try verify(fullRes.cropRect.minY >= 475, "Full-width figure leaked into bottom body text: \(fullRes.cropRect)")

        // 4. Whole-float subpanel label normalization & plural/range link inheritance
        let cSubLabel = HoverPeekLinkClassifier.classify(linkText: "see Fig. 1a", exactText: "Fig. 1a")
        try verify(cSubLabel.kind == .figure && cSubLabel.baseNumber == "1" && cSubLabel.displayLabel == "Fig. 1",
                   "Subpanel link Fig. 1a must normalize to whole-float Fig. 1, got \(cSubLabel)")
        let cPluralFig = HoverPeekLinkClassifier.classify(linkText: "shown in Figs. 5e and 6d", exactText: "6d")
        try verify(cPluralFig.kind == .figure && cPluralFig.baseNumber == "6" && cPluralFig.displayLabel == "Fig. 6",
                   "Plural subfigure link 6d must resolve to whole-float Fig. 6, got \(cPluralFig)")
        let cRangeEq = HoverPeekLinkClassifier.classify(linkText: "Equations (19)–(21)", exactText: "(19)")
        try verify(cRangeEq.kind == .equation && cRangeEq.targetNumber == "19" && cRangeEq.displayLabel == "Eq. (19)",
                   "Range equation link (19) must resolve to Eq. (19), got \(cRangeEq)")
        let cBareCite = HoverPeekLinkClassifier.classify(linkText: "reported previously (5, 6).", exactText: "6")
        try verify(cBareCite.kind == .reference && !cBareCite.kind.isHoverPeekEnabled,
                   "Science-style bare numeric citation must suppress Hover Peek, got \(cBareCite)")
    }

    static func testDocLayoutCoreMLEngineBundledAndPreIndexSpeed() throws {
        try verify(DocLayoutCoreMLEngine.locateBundledModelURL() != nil,
                   "Bundled DocLayoutYOLO.mlmodelc was not found in app Resources or assets/")
        try verify(DocLayoutCoreMLEngine.shared.isAvailable,
                   "DocLayoutCoreMLEngine.shared.isAvailable must be true with bundled CoreML model")

        // Build a live PDFDocument page with real vector typography & table grid so page.document != nil
        let mediaBox = CGRect(x: 0, y: 0, width: 595, height: 794)
        let pdfData = NSMutableData()
        var box = mediaBox
        let consumer = CGDataConsumer(data: pdfData as CFMutableData)!
        let ctx = CGContext(consumer: consumer, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)

        NSColor.white.setFill()
        mediaBox.fill()

        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.boldSystemFont(ofSize: 10),
            .foregroundColor: NSColor.black
        ]
        let bodyAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 9.5),
            .foregroundColor: NSColor.black
        ]

        ("Table 1. Stoichiometric and kinetic model parameters." as NSString)
            .draw(at: NSPoint(x: 48, y: 706), withAttributes: titleAttrs)

        ctx.setStrokeColor(CGColor(gray: 0.1, alpha: 1.0))
        ctx.setLineWidth(1.0)
        ctx.move(to: CGPoint(x: 48, y: 698)); ctx.addLine(to: CGPoint(x: 545, y: 698)); ctx.strokePath()
        ("Parameter            Symbol            Value            Unit" as NSString)
            .draw(at: NSPoint(x: 52, y: 683), withAttributes: titleAttrs)
        ctx.move(to: CGPoint(x: 48, y: 678)); ctx.addLine(to: CGPoint(x: 545, y: 678)); ctx.strokePath()
        for row in 0..<5 {
            let y = CGFloat(660 - row * 16)
            ("Max growth rate      mu_max_\(row + 1)          \(1.25 + Double(row) * 0.4)            d^-1" as NSString)
                .draw(at: NSPoint(x: 52, y: y), withAttributes: bodyAttrs)
        }
        ctx.move(to: CGPoint(x: 48, y: 588)); ctx.addLine(to: CGPoint(x: 545, y: 588)); ctx.strokePath()

        for row in 0..<10 {
            let y = CGFloat(540 - row * 14)
            ("The experimental dynamic simulations confirm mass balance closure across operating regimes." as NSString)
                .draw(at: NSPoint(x: 48, y: y), withAttributes: bodyAttrs)
        }

        NSGraphicsContext.restoreGraphicsState()
        ctx.endPDFPage()
        ctx.closePDF()

        let liveDoc = PDFDocument(data: pdfData as Data)!
        let livePage = liveDoc.page(at: 0)!
        let idx = DocLayoutCoreMLEngine.shared.layoutIndex(for: livePage)
        try verify(idx != nil, "DocLayoutCoreMLEngine.layoutIndex returned nil on live PDFDocument page")

        let tWarm = CFAbsoluteTimeGetCurrent()
        let cachedHit = DocLayoutCoreMLEngine.shared.cachedLayout(for: livePage)
        let crop = HoverPeekGeometry.computeSmartCrop(
            forPage: livePage,
            destinationPoint: CGPoint(x: 60, y: 705),
            linkText: "summarized in Table 1",
            exactLinkText: "Table 1"
        )
        let warmMs = (CFAbsoluteTimeGetCurrent() - tWarm) * 1000.0
        print(String(format: "  [BENCHMARK] DocLayoutCoreMLEngine pre-index=%.1fms, warm lookup=%.3fms, crop=(x:%.0f, y:%.0f, w:%.0f, h:%.0f)",
                     idx?.inferenceMilliseconds ?? 0, warmMs,
                     crop.cropRect.minX, crop.cropRect.minY, crop.cropRect.width, crop.cropRect.height))

        try verify(cachedHit != nil, "Pre-indexed page must hit in-memory CoreML layout cache")
        try verify(warmMs < 2.0, "Pre-indexed Hover Peek lookup exceeded 2.0ms: \(warmMs)ms")
        try verify(crop.cropRect.minY >= 565, "Table 1 crop leaked into prose paragraphs below y=540: \(crop.cropRect)")
    }

    static func testCroppingTenUserRulesHeaderEquationAndLandscape() throws {
        // 1. Portrait page with top running header + top-of-page Table 2 + footnote + stacked multi-line Eq. (19) & Eq. (20) + `where` block
        let mediaBox = CGRect(x: 0, y: 0, width: 595, height: 794)
        let pdfData = NSMutableData()
        var box = mediaBox
        guard let consumer = CGDataConsumer(data: pdfData as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else {
            try verify(false, "Failed to allocate test PDF context")
            return
        }

        ctx.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSColor.white.setFill()
        mediaBox.fill()

        let headerAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 8.5),
            .foregroundColor: NSColor.black
        ]
        let boldAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.boldSystemFont(ofSize: 9.5),
            .foregroundColor: NSColor.black
        ]
        let bodyAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 9.5),
            .foregroundColor: NSColor.black
        ]
        let footAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 8.0),
            .foregroundColor: NSColor.black
        ]

        // Running header at y=762 [Q1: must NEVER appear inside Table 2 crop]
        ("G. Capson-Tojo et al.                                                                 Water Research 229 (2023) 11940" as NSString)
            .draw(at: NSPoint(x: 42, y: 762), withAttributes: headerAttrs)

        // Top-of-page Table 2 + caption + bottom footnote [Q1, Q2, Q8]
        ("Table 2" as NSString).draw(at: NSPoint(x: 42, y: 728), withAttributes: boldAttrs)
        ("Parameters calibrated to fit the experimental results from the demonstration-scale flat plate PBR." as NSString)
            .draw(at: NSPoint(x: 42, y: 714), withAttributes: bodyAttrs)

        ctx.setStrokeColor(CGColor(gray: 0.1, alpha: 1.0))
        ctx.setLineWidth(1.0)
        ctx.move(to: CGPoint(x: 42, y: 707)); ctx.addLine(to: CGPoint(x: 552, y: 707)); ctx.strokePath()
        ("Symbol        Parameter                                Value        Confidence interval        Units" as NSString)
            .draw(at: NSPoint(x: 46, y: 693), withAttributes: boldAttrs)
        ctx.move(to: CGPoint(x: 42, y: 688)); ctx.addLine(to: CGPoint(x: 552, y: 688)); ctx.strokePath()
        for row in 0..<4 {
            let y = CGFloat(671 - row * 15)
            ("k_M,ac_\(row)      Maximum photoheterotrophic uptake        2.735        (1.709-3.760)              mg COD d^-1" as NSString)
                .draw(at: NSPoint(x: 46, y: y), withAttributes: bodyAttrs)
        }
        ctx.move(to: CGPoint(x: 42, y: 616)); ctx.addLine(to: CGPoint(x: 552, y: 616)); ctx.strokePath()
        ("1 From the PAnM presented in Puyol et al. (2017)." as NSString)
            .draw(at: NSPoint(x: 44, y: 601), withAttributes: footAttrs)

        // Prose paragraph between Table 2 and stacked Equations (19)-(20)
        ("The global carbon and nitrogen mass balances across the reactor are calculated according to Equations (19) and (20):" as NSString)
            .draw(at: NSPoint(x: 42, y: 556), withAttributes: bodyAttrs)
        ("These conservation relationships hold across all dynamic simulation intervals during the batch cycle." as NSString)
            .draw(at: NSPoint(x: 42, y: 541), withAttributes: bodyAttrs)

        // Stacked multi-line Eq. (19) with bottom-right wrapped tag (19), followed immediately by Eq. (20), then `where` block [Q5, Q6, Q7]
        ("M_C,Global = ( S_ac · 24 + S_vfa · 48 + X_PB · 24 + X_B · 24" as NSString)
            .draw(at: NSPoint(x: 92, y: 504), withAttributes: bodyAttrs)
        ("+ S_ic · 44 ) · V_Global" as NSString)
            .draw(at: NSPoint(x: 138, y: 487), withAttributes: bodyAttrs)
        ("(19)" as NSString)
            .draw(at: NSPoint(x: 528, y: 473), withAttributes: bodyAttrs)

        ("M_N,Global = ( S_nh4 · 14 + X_PB · N_XB + X_B · N_XB ) · V_Global" as NSString)
            .draw(at: NSPoint(x: 92, y: 444), withAttributes: bodyAttrs)
        ("(20)" as NSString)
            .draw(at: NSPoint(x: 528, y: 444), withAttributes: bodyAttrs)

        ("where V_Global is the active liquid reactor volume and S_ic denotes dissolved inorganic carbon." as NSString)
            .draw(at: NSPoint(x: 42, y: 410), withAttributes: bodyAttrs)
        ("All concentrations are expressed in COD or molar equivalents across the control volume." as NSString)
            .draw(at: NSPoint(x: 42, y: 395), withAttributes: bodyAttrs)

        // Bottom page number [Q1]
        ("10" as NSString).draw(at: NSPoint(x: 292, y: 24), withAttributes: headerAttrs)

        NSGraphicsContext.restoreGraphicsState()
        ctx.endPDFPage()
        ctx.closePDF()

        let doc = PDFDocument(data: pdfData as Data)!
        let page = doc.page(at: 0)!

        let tab2 = HoverPeekGeometry.computeSmartCrop(
            forPage: page,
            destinationPoint: CGPoint(x: 50, y: 726),
            linkText: "see Table 2",
            exactLinkText: "Table 2"
        )
        // [Q1] Running header at y=762 must be 100% excluded; [Q2] Footnote at y=601 must be included!
        try verify(tab2.cropRect.maxY <= 760.5, "Table 2 leaked into running header at y=762: \(tab2.cropRect)")
        try verify(tab2.cropRect.maxY >= 734.0, "Table 2 chopped its own caption at y=728: \(tab2.cropRect)")
        try verify(tab2.cropRect.minY <= 604.0 && tab2.cropRect.minY >= 566.0, "Table 2 missed footnote or leaked into prose at y=556: \(tab2.cropRect)")

        let eq19 = HoverPeekGeometry.computeSmartCrop(
            forPage: page,
            destinationPoint: CGPoint(x: 530, y: 476),
            linkText: "Equations (19)–(20)",
            exactLinkText: "19"
        )
        let eq20 = HoverPeekGeometry.computeSmartCrop(
            forPage: page,
            destinationPoint: CGPoint(x: 530, y: 446),
            linkText: "Equations (19)–(20)",
            exactLinkText: "20"
        )
        // [Q6] Clean separation between Eq. (19) and Eq. (20), complete 2-line body of Eq. (19), [Q5] zero `where` bleed, [Q7] full column width
        try verify(eq19.cropRect.maxY >= 510.0 && eq19.cropRect.maxY <= 540.0, "Eq. (19) missed upper line at y=504 or bled into prose at y=541: \(eq19.cropRect)")
        try verify(eq19.cropRect.minY >= 455.0 && eq19.cropRect.minY <= 474.0, "Eq. (19) bled into Eq. (20) at y=444: \(eq19.cropRect)")
        try verify(eq20.cropRect.maxY <= 466.0 && eq20.cropRect.minY >= 421.0, "Eq. (20) bled into Eq. (19) or `where` line at y=410: \(eq20.cropRect)")
        try verify(eq19.cropRect.width >= 480.0 && eq20.cropRect.width >= 480.0, "Equations must span full active column width [Q7]: eq19=\(eq19.cropRect.width), eq20=\(eq20.cropRect.width)")
    }
}
