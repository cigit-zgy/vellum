import AppKit
import Compression
import CoreGraphics
import Foundation
@preconcurrency import PDFKit
import VellumCore

private struct InvariantFailure: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}

private func assertInv(_ condition: @autoclosure () -> Bool, _ message: String, file: StaticString = #file, line: UInt = #line) throws {
    if !condition() {
        throw InvariantFailure(message: "\(file):\(line): \(message)")
    }
}

private struct UncheckedSendableBox<Value>: @unchecked Sendable {
    let value: Value
}

private final class LockedCollector<Element>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Element] = []

    func append(_ element: Element) {
        lock.lock()
        storage.append(element)
        lock.unlock()
    }

    var values: [Element] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

private struct InvariantRNG {
    private var state: UInt64
    init(seed: UInt64) { self.state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    mutating func nextInt(in range: ClosedRange<Int>) -> Int {
        let span = UInt64(range.upperBound - range.lowerBound + 1)
        return range.lowerBound + Int(next() % span)
    }

    mutating func nextCGFloat(in range: ClosedRange<CGFloat>) -> CGFloat {
        let unit = CGFloat(next() & 0xFFFF) / CGFloat(0xFFFF)
        return range.lowerBound + unit * (range.upperBound - range.lowerBound)
    }
}

extension VellumTestRunner {
    // MARK: - P1: UprightPageSpace Bijection, Area Conservation & Non-Zero CropBox Regression

    static func testUprightPageSpaceBijectionProperties() throws {
        var rng = InvariantRNG(seed: 0x2026_1220_01)
        let rotations = [0, 90, 180, 270, -90, 450, 720]

        for trial in 0..<400 {
            let ox = rng.nextCGFloat(in: -120.0...180.0)
            let oy = rng.nextCGFloat(in: -120.0...180.0)
            let pw = rng.nextCGFloat(in: 200.0...1200.0)
            let ph = rng.nextCGFloat(in: 240.0...1600.0)
            let rawBounds = CGRect(x: ox, y: oy, width: pw, height: ph)
            let rot = rotations[trial % rotations.count]
            let space = UprightPageSpace(rawBounds: rawBounds, rotation: rot)

            try assertInv(space.uprightBounds.origin == .zero, "Upright origin must be (0,0) on trial \(trial)")
            try assertInv([0, 90, 180, 270].contains(space.rotation), "Normalized rotation invalid on trial \(trial)")

            let rx = rng.nextCGFloat(in: ox...(ox + pw * 0.7))
            let ry = rng.nextCGFloat(in: oy...(oy + ph * 0.7))
            let rw = rng.nextCGFloat(in: 4.0...(ox + pw - rx))
            let rh = rng.nextCGFloat(in: 4.0...(oy + ph - ry))
            let subRaw = CGRect(x: rx, y: ry, width: rw, height: rh)

            let up = space.toUpright(subRaw)
            let roundTrip = space.toRaw(up)

            try assertInv(
                space.uprightBounds.insetBy(dx: -1e-4, dy: -1e-4).contains(up),
                "toUpright escaped uprightBounds on trial \(trial): \(up) vs \(space.uprightBounds)"
            )
            try assertInv(
                abs((subRaw.width * subRaw.height) - (up.width * up.height)) <= 1e-3,
                "Area conservation violated on trial \(trial)"
            )
            try assertInv(
                abs(roundTrip.minX - subRaw.minX) <= 1e-4 &&
                    abs(roundTrip.minY - subRaw.minY) <= 1e-4 &&
                    abs(roundTrip.width - subRaw.width) <= 1e-4 &&
                    abs(roundTrip.height - subRaw.height) <= 1e-4,
                "Bijection round-trip failed on trial \(trial): \(roundTrip) != \(subRaw)"
            )

            let ptRaw = CGPoint(x: rx + rw * 0.35, y: ry + rh * 0.65)
            let ptRoundTrip = space.pointToRaw(space.pointToUpright(ptRaw))
            try assertInv(
                hypot(ptRoundTrip.x - ptRaw.x, ptRoundTrip.y - ptRaw.y) <= 1e-4,
                "Point round-trip failed on trial \(trial)"
            )
        }

        // Regression test for Bug B1: non-zero cropBox.origin double-translation in PDFPage.draw(with: .cropBox)
        let media = CGRect(x: 0, y: 0, width: 500, height: 700)
        let data = NSMutableData()
        var box = media
        let consumer = CGDataConsumer(data: data as CFMutableData)!
        let ctx = CGContext(consumer: consumer, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        ctx.setFillColor(CGColor(gray: 1.0, alpha: 1.0))
        ctx.fill(media)
        ctx.setFillColor(CGColor(gray: 0.08, alpha: 1.0))
        // Paint target block at raw (110..350, 420..600) inside cropBox (50..450, 60..660) -> upright (60..300, 360..540)
        ctx.fill(CGRect(x: 110, y: 420, width: 240, height: 180))
        ctx.endPDFPage()
        ctx.closePDF()

        let doc = PDFDocument(data: data as Data)!
        let page = doc.page(at: 0)!
        page.setBounds(CGRect(x: 50, y: 60, width: 400, height: 600), for: .cropBox)
        DocLayoutCoreMLEngine.shared.invalidateCache()

        // Use `.generic` target to directly verify Upright Display Space rendering without double-shifting (-50, -60)
        let crop = HoverPeekGeometry.computeSmartCrop(
            forPage: page,
            destinationPoint: CGPoint(x: 120, y: 500),
            linkText: "Section 2"
        )
        try assertInv(crop.cropRect.minX >= 48 && crop.cropRect.minX <= 66,
                      "Non-zero cropBox X double-shift regression: \(crop.cropRect)")
        try assertInv(crop.cropRect.minY >= 348 && crop.cropRect.minY <= 366,
                      "Non-zero cropBox Y double-shift regression: \(crop.cropRect)")
    }

    // MARK: - P2: Fail-Closed External Configuration Validation

    static func testHoverPeekConfigFailClosedProperties() throws {
        let hostileEnv: [String: String] = [
            "VELLUM_HOVER_MAX_ITEMS": "-999",
            "VELLUM_HOVER_GRID_COLS": "9999",
            "VELLUM_FLOAT_MARGIN_PTS": "nan",
            "VELLUM_EQ_MARGIN_PTS": "-50.0",
            "VELLUM_HOVER_DPI": "999999",
            "VELLUM_LAYOUT_CACHE_LIMIT": "0",
            "VELLUM_COREML_UNITS": "cpuAndGPU",
        ]
        let tmpNonExistent = FileManager.default.temporaryDirectory
            .appendingPathComponent("vellum-nonexistent-\(UUID().uuidString).json")
        let cfg = HoverPeekConfig.loadFromEnvironmentAndDisk(environment: hostileEnv, configFileURL: tmpNonExistent)

        try assertInv(cfg.maxSimultaneousItems == 1, "Negative maxSimultaneousItems must clamp to 1, got \(cfg.maxSimultaneousItems)")
        try assertInv(cfg.maxGridColumns == 6, "Excessive maxGridColumns must clamp to 6, got \(cfg.maxGridColumns)")
        try assertInv(cfg.floatBreathingMarginPts == 12.5, "NaN floatBreathingMarginPts must fail-closed to 12.5, got \(cfg.floatBreathingMarginPts)")
        try assertInv(cfg.equationBreathingMarginPts == 0.0, "Negative equation margin must clamp to 0.0, got \(cfg.equationBreathingMarginPts)")
        try assertInv(cfg.renderDPI == 600.0, "Excessive DPI must clamp to 600.0, got \(cfg.renderDPI)")
        try assertInv(cfg.maxCachedPages == 16, "Zero cache limit must clamp to 16, got \(cfg.maxCachedPages)")
        try assertInv(cfg.computeUnitsPolicy == .cpuAndGPU, "Valid policy override must apply")

        let corruptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("vellum-corrupt-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: corruptURL) }
        try Data("{corrupt json!!!".utf8).write(to: corruptURL)
        let fallbackCfg = HoverPeekConfig.loadFromEnvironmentAndDisk(environment: [:], configFileURL: corruptURL)
        try assertInv(fallbackCfg == .default, "Corrupt config JSON must fail-closed to default config")
    }

    // MARK: - P3 & P4: Grid Partition Bijection & Classifier Idempotency / Deduplication Properties

    static func testGridPartitionAndClassifierProperties() throws {
        for cap in 1...6 {
            try assertInv(HoverPeekGeometry.partitionGridRows(count: 0, maxPerRow: cap).isEmpty, "Empty count must yield []")
            try assertInv(HoverPeekGeometry.partitionGridRows(count: -5, maxPerRow: cap).isEmpty, "Negative count must yield []")
            for n in 1...40 {
                let rows = HoverPeekGeometry.partitionGridRows(count: n, maxPerRow: cap)
                let flat = rows.flatMap { $0 }
                try assertInv(flat == Array(0..<n), "Order/completeness violated for n=\(n), cap=\(cap): \(rows)")
                try assertInv(rows.allSatisfy { $0.count >= 1 && $0.count <= cap }, "Row capacity violated for n=\(n), cap=\(cap): \(rows)")
            }
        }

        // Domain identity verification: figures collapse subpanels (`2a` + `2b` -> `Fig. 2`), sub-equations remain distinct (`3a` vs `3b`)
        let figSub = HoverPeekLinkClassifier.classifyMulti(linkText: "Figs. 2a and 2b", exactText: "2a").enabledItems
        try assertInv(figSub.count == 1 && figSub[0].baseNumber == "2", "Figure subpanels must deduplicate to single whole float: \(figSub)")
        let eqSub = HoverPeekLinkClassifier.classifyMulti(linkText: "Equations (3a) and (3b) and (3a)", exactText: "3a").enabledItems
        try assertInv(eqSub.count == 2 && eqSub.map(\.targetNumber) == ["3a", "3b"],
                      "Sub-equations must preserve distinct tags (3a, 3b) while deduplicating repeated 3a: \(eqSub)")

        var rng = InvariantRNG(seed: 0x2026_1220_04)
        let prefixes = ["", "S", "A."]
        let subpanels = ["", "a", "b", "c", "A", "a–c"]
        let kinds = ["Figs.", "Tables", "Equations"]

        for trial in 0..<300 {
            let pfx = prefixes[rng.nextInt(in: 0...(prefixes.count - 1))]
            let n1 = rng.nextInt(in: 1...8)
            let span = rng.nextInt(in: 0...14)
            let n2 = n1 + span
            let sub = subpanels[rng.nextInt(in: 0...(subpanels.count - 1))]
            let rawToken = "\(pfx)\(n1)\(sub)"

            let once = HoverPeekLinkClassifier.stripSubpanelSuffix(rawToken)
            let twice = HoverPeekLinkClassifier.stripSubpanelSuffix(once)
            try assertInv(once == twice, "stripSubpanelSuffix not idempotent for \(rawToken): \(once) != \(twice)")

            let kw = kinds[trial % kinds.count]
            let phrase = "As reported in \(kw) \(pfx)\(n1)–\(pfx)\(n2) and \(pfx)\(n1)\(sub) (Smith, 2023)"
            let multi = HoverPeekLinkClassifier.classifyMulti(linkText: phrase, exactText: "\(pfx)\(n1)")
            let enabled = multi.enabledItems

            try assertInv(!enabled.isEmpty, "Expected non-empty enabled items for \(phrase)")
            try assertInv(enabled.count <= HoverPeekMultiClassification.maxSimultaneousItems,
                          "Exceeded maxSimultaneousItems cap: \(enabled.count)")
            try assertInv(enabled.allSatisfy(\.kind.isHoverPeekEnabled), "Disabled kind leaked into enabledItems")

            var seen = Set<String>()
            for item in enabled {
                let key = HoverPeekLinkClassifier.canonicalDedupKey(item)
                try assertInv(seen.insert(key).inserted, "Duplicate canonical item \(key) in classifyMulti(\(phrase))")
                try assertInv(item.baseNumber != "2023" && item.targetNumber != "2023",
                              "Author-year 2023 leaked into figure/table/equation items: \(enabled)")
            }
        }
    }

    // MARK: - P5: Single-Flight Concurrency Equivalence & Rotation Cache Coherence

    static func testLayoutEngineConcurrencyAndCacheCoherence() throws {
        let media = CGRect(x: 0, y: 0, width: 595, height: 794)
        let data = NSMutableData()
        var box = media
        let cons = CGDataConsumer(data: data as CFMutableData)!
        let ctx = CGContext(consumer: cons, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSColor.white.setFill()
        media.fill()
        let bold: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 10), .foregroundColor: NSColor.black]
        NSColor(calibratedRed: 0.15, green: 0.35, blue: 0.65, alpha: 1.0).setFill()
        NSBezierPath(rect: CGRect(x: 70, y: 480, width: 450, height: 190)).fill()
        ("Fig. 7. Concurrent single-flight layout indexing stress test." as NSString)
            .draw(at: NSPoint(x: 70, y: 454), withAttributes: bold)
        NSGraphicsContext.restoreGraphicsState()
        ctx.endPDFPage()
        ctx.closePDF()

        let doc = PDFDocument(data: data as Data)!
        let page = doc.page(at: 0)!
        let boxedPage = UncheckedSendableBox(value: page)
        DocLayoutCoreMLEngine.shared.invalidateCache()

        let collector = LockedCollector<CGRect>()
        DispatchQueue.concurrentPerform(iterations: 16) { _ in
            if let crop = HoverPeekGeometry.computeSmartCropExactNumber(
                forPage: boxedPage.value,
                destinationPoint: nil,
                kind: .figure,
                baseNumber: "7",
                targetNumber: "7",
                displayLabel: "Fig. 7"
            ) {
                collector.append(crop.cropRect)
            }
        }
        let results = collector.values
        try assertInv(results.count == 16, "Expected 16 concurrent hits, got \(results.count)")
        let firstRect = results[0]
        try assertInv(results.allSatisfy { $0 == firstRect }, "Concurrency equivalence violated: \(results)")

        page.rotation = 90
        try assertInv(DocLayoutCoreMLEngine.shared.cachedLayout(for: page) == nil,
                      "Rotating page must miss stale 0° cache entry")
    }

    // MARK: - P6: O(1) DocumentAnchorRouter Cross-Page Speedup Benchmark

    static func testCrossPageAnchorRouterSpeedupBenchmark() throws {
        let media = CGRect(x: 0, y: 0, width: 595, height: 794)
        let doc = PDFDocument()
        let bold: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 10), .foregroundColor: NSColor.black]
        let body: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 9.5), .foregroundColor: NSColor.black]

        for p in 0..<12 {
            let data = NSMutableData()
            var box = media
            let cons = CGDataConsumer(data: data as CFMutableData)!
            let ctx = CGContext(consumer: cons, mediaBox: &box, nil)!
            ctx.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            NSColor.white.setFill()
            media.fill()
            if p == 8 {
                NSColor(calibratedRed: 0.1, green: 0.3, blue: 0.7, alpha: 1).setStroke()
                NSBezierPath(rect: CGRect(x: 56, y: 480, width: 480, height: 220)).stroke()
                NSColor(calibratedWhite: 0.2, alpha: 1).setFill()
                NSBezierPath(rect: CGRect(x: 90, y: 520, width: 410, height: 140)).fill()
                ("Fig. 4. Dynamic simulation of reactor effluent nitrogen across seasonal regimes." as NSString)
                    .draw(at: NSPoint(x: 56, y: 454), withAttributes: bold)
            } else {
                for r in 0..<32 {
                    let y = CGFloat(730 - r * 18)
                    let txt = r == 5
                        ? "As shown in Fig. 4, the hybrid mechanistic-neural predictions remain bounded across peaks."
                        : "Activated sludge state variables evolve smoothly under time-varying hydraulic loading regimes."
                    (txt as NSString).draw(at: NSPoint(x: 48, y: y), withAttributes: body)
                }
            }
            NSGraphicsContext.restoreGraphicsState()
            ctx.endPDFPage()
            ctx.closePDF()
            let sub = PDFDocument(data: data as Data)!
            doc.insert(sub.page(at: 0)!, at: doc.pageCount)
        }

        DocLayoutCoreMLEngine.shared.warmupModel()

        DocLayoutCoreMLEngine.shared.invalidateCache()
        let unanchoredRegex = try! NSRegularExpression(pattern: #"(?:Figures?|Figs?\.?)\s*4(?![0-9a-zA-Z])"#, options: [.caseInsensitive])
        let tLegacy = CFAbsoluteTimeGetCurrent()
        var legacyHitPage = -1
        for pIdx in 0..<doc.pageCount {
            guard let pg = doc.page(at: pIdx), let s = pg.string else { continue }
            if unanchoredRegex.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) == nil {
                continue
            }
            if HoverPeekGeometry.computeSmartCropExactNumber(
                forPage: pg, destinationPoint: nil, kind: .figure, baseNumber: "4", targetNumber: "4", displayLabel: "Fig. 4"
            ) != nil {
                legacyHitPage = pIdx
                break
            }
        }
        let legacyMs = (CFAbsoluteTimeGetCurrent() - tLegacy) * 1000.0
        let legacyEvaluatedPages = (0..<12).filter { DocLayoutCoreMLEngine.shared.cachedLayout(for: doc.page(at: $0)!) != nil }.count

        DocLayoutCoreMLEngine.shared.invalidateCache()
        let tNew = CFAbsoluteTimeGetCurrent()
        let newHit = DocLayoutCoreMLEngine.shared.resolveTargetAcrossDocument(
            in: doc,
            preferredPageIndex: 0,
            preferredPoint: nil,
            kind: .figure,
            baseNumber: "4",
            targetNumber: "4",
            displayLabel: "Fig. 4"
        )
        let newMs = max(0.01, (CFAbsoluteTimeGetCurrent() - tNew) * 1000.0)
        let newEvaluatedPages = (0..<12).filter { DocLayoutCoreMLEngine.shared.cachedLayout(for: doc.page(at: $0)!) != nil }.count
        let speedup = legacyMs / newMs

        print(String(format: "  [BENCHMARK] Cross-Page Resolve (12-page doc, 8 inline prose mentions): legacy=%.1fms (%d ML pages), new=%.1fms (%d ML page), speedup=%.1fx",
                     legacyMs, legacyEvaluatedPages, newMs, newEvaluatedPages, speedup))

        try assertInv(legacyHitPage == 8 && newHit?.pageIndex == 8, "Expected hit on page 8, got \(String(describing: newHit?.pageIndex))")
        try assertInv(newEvaluatedPages == 1, "O(1) AnchorRouter must evaluate strictly 1 CoreML page, evaluated \(newEvaluatedPages)")
        try assertInv(speedup >= 7.5, "Expected >=7.5x cross-page speedup on cold pages, got \(speedup)x")
    }

    // MARK: - Phase 8 (Wave 2): Page Structural Algebra, Permutation & Z_4 Rotation Homomorphism

    static func testPageAlgebraPermutationAndGroupHomomorphism() throws {
        var rng = InvariantRNG(seed: 0x2026_1220_08)

        for trial in 0..<300 {
            let n = rng.nextInt(in: 2...18)
            let doc = PDFDocument()
            var originalPages: [PDFPage] = []
            for _ in 0..<n {
                guard let blank = PageStructuralOps.makeBlankPage(matching: nil) else {
                    throw InvariantFailure(message: "makeBlankPage returned nil")
                }
                doc.insert(blank, at: doc.pageCount)
                originalPages.append(blank)
            }

            let pickCount = rng.nextInt(in: 1...n)
            var indicesSet = Set<Int>()
            while indicesSet.count < pickCount {
                indicesSet.insert(rng.nextInt(in: 0...(n - 1)))
            }
            let selected = indicesSet.sorted()
            let destSlot = rng.nextInt(in: -3...(n + 3))

            let predictedChanged = PageStructuralOps.moveChangesOrder(
                pageCount: n,
                selectedIndices: selected,
                to: destSlot
            )
            let landed = PageStructuralOps.reorderPages(in: doc, selectedIndices: selected, to: destSlot)
            let afterPages = (0..<doc.pageCount).compactMap(doc.page(at:))

            try assertInv(afterPages.count == n, "Page count conservation failed on trial \(trial)")
            try assertInv(
                Set(afterPages.map(ObjectIdentifier.init)) == Set(originalPages.map(ObjectIdentifier.init)),
                "Page identity multiset conservation failed on trial \(trial)"
            )

            let actuallyChanged = zip(originalPages, afterPages).contains { $0.0 !== $0.1 }
            try assertInv(
                predictedChanged == actuallyChanged,
                "moveChangesOrder (\(predictedChanged)) != actual order change (\(actuallyChanged)) on trial \(trial)"
            )

            let landedPages = landed.compactMap(doc.page(at:)).map(ObjectIdentifier.init)
            let expectedMoved = selected.map { ObjectIdentifier(originalPages[$0]) }
            try assertInv(landedPages == expectedMoved, "Moved subset relative order violated on trial \(trial)")

            let unmovedBefore = (0..<n).filter { !indicesSet.contains($0) }.map { ObjectIdentifier(originalPages[$0]) }
            let landedSet = Set(landed)
            let unmovedAfter = (0..<n).filter { !landedSet.contains($0) }.map { ObjectIdentifier(afterPages[$0]) }
            try assertInv(unmovedBefore == unmovedAfter, "Complement relative order violated on trial \(trial)")

            // Z_4 Rotation group homomorphism across arbitrary negative & multi-turn angles (e.g. -450°, +810°)
            let d1 = rng.nextInt(in: -12...12) * 90
            let d2 = rng.nextInt(in: -12...12) * 90
            let targetIdx = [rng.nextInt(in: 0...(n - 1))]
            let baseRot = doc.page(at: targetIdx[0])!.rotation

            PageStructuralOps.rotatePages(at: targetIdx, by: d1, in: doc)
            PageStructuralOps.rotatePages(at: targetIdx, by: d2, in: doc)
            let sequentialRot = doc.page(at: targetIdx[0])!.rotation
            try assertInv([0, 90, 180, 270].contains(sequentialRot), "Invalid normalized rotation \(sequentialRot)")

            PageStructuralOps.rotatePages(at: targetIdx, by: -(d1 + d2), in: doc)
            try assertInv(doc.page(at: targetIdx[0])!.rotation == baseRot,
                          "Rotation inverse failed for d1=\(d1), d2=\(d2) on trial \(trial)")

            PageStructuralOps.rotatePages(at: targetIdx, by: d1 + d2, in: doc)
            try assertInv(doc.page(at: targetIdx[0])!.rotation == sequentialRot,
                          "Rotation homomorphism failed for d1=\(d1), d2=\(d2) on trial \(trial)")
        }
    }

    // MARK: - Phase 8 (Wave 2): Upright Area-Slice PNG & Vector PDF Invariance (Bug W2-B1 Regression)

    static func testUprightSliceExportCropBoxAndRotationInvariance() throws {
        let media = CGRect(x: 0, y: 0, width: 520, height: 720)
        let data = NSMutableData()
        var box = media
        let consumer = CGDataConsumer(data: data as CFMutableData)!
        let ctx = CGContext(consumer: consumer, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        ctx.setFillColor(CGColor(gray: 1.0, alpha: 1.0))
        ctx.fill(media)
        let targetRaw = CGRect(x: 110, y: 420, width: 120, height: 80)
        ctx.setFillColor(CGColor(gray: 0.04, alpha: 1.0))
        ctx.fill(targetRaw)
        ctx.endPDFPage()
        ctx.closePDF()

        let doc = PDFDocument(data: data as Data)!
        let page = doc.page(at: 0)!
        page.setBounds(CGRect(x: 50, y: 60, width: 400, height: 600), for: .cropBox)

        func centerLuminance(_ cgImage: CGImage) -> UInt8 {
            var pixel: UInt8 = 255
            if let gCtx = CGContext(
                data: &pixel,
                width: 1,
                height: 1,
                bitsPerComponent: 8,
                bytesPerRow: 1,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) {
                gCtx.interpolationQuality = .medium
                gCtx.draw(
                    cgImage,
                    in: CGRect(
                        x: -CGFloat(cgImage.width) / 2.0 + 0.5,
                        y: -CGFloat(cgImage.height) / 2.0 + 0.5,
                        width: CGFloat(cgImage.width),
                        height: CGFloat(cgImage.height)
                    )
                )
            }
            return pixel
        }

        for rot in [0, 90, 180, 270] {
            page.rotation = rot
            let expectedSize = (rot == 90 || rot == 270) ? CGSize(width: 80, height: 120) : CGSize(width: 120, height: 80)

            guard let raster = PageStructuralOps.renderRawSliceCGImage(page: page, rawRect: targetRaw, dpi: 144.0) else {
                throw InvariantFailure(message: "renderRawSliceCGImage returned nil at rotation \(rot)°")
            }
            try assertInv(raster.pointSize == expectedSize, "Unexpected raster pointSize \(raster.pointSize) at \(rot)°")
            try assertInv(raster.image.width == Int(expectedSize.width * 2) && raster.image.height == Int(expectedSize.height * 2),
                          "Unexpected raster pixel dimensions at \(rot)°")
            let rasterLum = centerLuminance(raster.image)
            try assertInv(rasterLum < 45, "Raster slice missed dark target at \(rot)° (luminance=\(rasterLum), expected <45)")

            guard let pdfBytes = PageStructuralOps.renderRawSliceVectorPDF(page: page, rawRect: targetRaw),
                  let sliceDoc = PDFDocument(data: pdfBytes),
                  sliceDoc.pageCount == 1,
                  let slicePage = sliceDoc.page(at: 0) else {
                throw InvariantFailure(message: "renderRawSliceVectorPDF failed at rotation \(rot)°")
            }
            try assertInv(slicePage.bounds(for: .mediaBox).size == expectedSize,
                          "Vector PDF slice mediaBox mismatch at \(rot)°: \(slicePage.bounds(for: .mediaBox).size)")
            guard let sliceRaster = PageStructuralOps.renderUprightCGImage(page: slicePage, scale: 1.0) else {
                throw InvariantFailure(message: "Failed to rasterize vector PDF slice at \(rot)°")
            }
            let vectorLum = centerLuminance(sliceRaster.image)
            try assertInv(vectorLum < 45, "Vector PDF slice missed dark target at \(rot)° (luminance=\(vectorLum), expected <45)")
        }
    }

    // MARK: - Phase 8 (Wave 2): Atomic Document/Text Export & SyncTeX Sandbox Fail-Closed (Bugs W2-B2 & W2-B6)

    static func testFileSafetyAtomicExportsAndSyncTeXSandbox() throws {
        let fm = FileManager.default
        let baseDir = fm.temporaryDirectory.appendingPathComponent("vellum-wave2-safety-\(UUID().uuidString)")
        let allowedRoot = baseDir.appendingPathComponent("workspace")
        let outsideDir = baseDir.appendingPathComponent("outside")
        try fm.createDirectory(at: allowedRoot, withIntermediateDirectories: true)
        try fm.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: baseDir) }

        let notesURL = allowedRoot.appendingPathComponent("paper-notes.md")
        try VellumFileSafety.atomicWriteUTF8Text("# Reactor Notes\n- Peak NH4-N", to: notesURL, allowedRoot: allowedRoot)
        let writtenNotes = try String(contentsOf: notesURL, encoding: .utf8)
        try assertInv(writtenNotes.contains("Peak NH4-N"), "UTF-8 atomic write content mismatch")

        let badScriptURL = allowedRoot.appendingPathComponent("hook.sh")
        do {
            try VellumFileSafety.atomicWriteUTF8Text("echo pwn", to: badScriptURL, allowedRoot: allowedRoot)
            throw InvariantFailure(message: "Disallowed .sh extension must be rejected")
        } catch let err as VellumFileError {
            try assertInv(err == .unsupportedExtension("sh"), "Unexpected error for .sh: \(err)")
        }

        let escapeDirLink = allowedRoot.appendingPathComponent("linked-subdir")
        try fm.createSymbolicLink(at: escapeDirLink, withDestinationURL: outsideDir)
        let brandNewEscapingPDF = escapeDirLink.appendingPathComponent("brand-new.pdf")
        guard let onePage = PageStructuralOps.makeBlankPage(matching: nil) else {
            throw InvariantFailure(message: "Failed creating blank PDF page")
        }
        let validDoc = PDFDocument()
        validDoc.insert(onePage, at: 0)
        do {
            try VellumFileSafety.atomicWriteValidatedDocument(validDoc, to: brandNewEscapingPDF, allowedRoot: allowedRoot)
            throw InvariantFailure(message: "Parent-directory symlink escape must be rejected")
        } catch let err as VellumFileError {
            try assertInv(err == .symlinkEscapeDetected("brand-new.pdf"), "Unexpected error on parent symlink escape: \(err)")
        }
        try assertInv(!fm.fileExists(atPath: outsideDir.appendingPathComponent("brand-new.pdf").path),
                      "Escaping target must never be created outside allowedRoot")

        let outPDF = allowedRoot.appendingPathComponent("extracted.pdf")
        try VellumFileSafety.atomicWriteValidatedDocument(validDoc, to: outPDF, allowedRoot: allowedRoot)
        let savedBytes = try Data(contentsOf: outPDF)
        do {
            try VellumFileSafety.atomicWriteValidatedDocument(PDFDocument(), to: outPDF, allowedRoot: allowedRoot)
            throw InvariantFailure(message: "Empty PDFDocument must be rejected")
        } catch let err as VellumFileError {
            try assertInv(err == .invalidPDFData, "Expected invalidPDFData, got \(err)")
        }
        let afterBytes = try Data(contentsOf: outPDF)
        try assertInv(afterBytes == savedBytes, "Existing PDF modified after failed empty write")
        let leftovers = (try fm.contentsOfDirectory(atPath: allowedRoot.path)).filter { $0.hasPrefix(".vellum-stage-") }
        try assertInv(leftovers.isEmpty, "Leftover staging files detected: \(leftovers)")

        let sectionsDir = allowedRoot.appendingPathComponent("sections")
        try fm.createDirectory(at: sectionsDir, withIntermediateDirectories: true)
        let texFile = sectionsDir.appendingPathComponent("intro.tex")
        try Data("\\section{Introduction}".utf8).write(to: texFile)
        let fakeAppBundle = allowedRoot.appendingPathComponent("Payload.app")
        try fm.createDirectory(at: fakeAppBundle, withIntermediateDirectories: true)
        let fakeCommand = allowedRoot.appendingPathComponent("exploit.command")
        try Data("#!/bin/sh\nid".utf8).write(to: fakeCommand)
        let outsideTex = outsideDir.appendingPathComponent("secret.tex")
        try Data("% secret".utf8).write(to: outsideTex)

        try assertInv(
            VellumFileSafety.validateSyncTeXSourcePath("./sections/intro.tex", relativeTo: allowedRoot)?.path
                == texFile.standardizedFileURL.resolvingSymlinksInPath().path,
            "Valid relative .tex source should pass SyncTeX validation"
        )
        try assertInv(VellumFileSafety.validateSyncTeXSourcePath(fakeAppBundle.path, relativeTo: allowedRoot) == nil,
                      ".app bundle must be blocked by SyncTeX sandbox")
        try assertInv(VellumFileSafety.validateSyncTeXSourcePath(fakeCommand.path, relativeTo: allowedRoot) == nil,
                      ".command script must be blocked by SyncTeX sandbox")
        try assertInv(VellumFileSafety.validateSyncTeXSourcePath("../outside/secret.tex", relativeTo: allowedRoot) == nil,
                      "Path traversal `..` must be blocked by SyncTeX sandbox")

        let resolvedEnv = VellumFileSafety.resolveExecutable(
            named: "nonexistent-vellum-tool",
            envOverrideKey: "VELLUM_TEST_BIN",
            environment: ["VELLUM_TEST_BIN": "/bin/sh"]
        )
        try assertInv(resolvedEnv == "/bin/sh", "Expected /bin/sh from envOverrideKey, got \(String(describing: resolvedEnv))")
    }

    // MARK: - Phase 8 (Wave 2): ResearchDocumentIndexer Formal-Over-Inline Precedence & Properties (Bug W2-B4)

    static func testResearchIndexerFormalPrecedenceAndProperties() throws {
        let manuscript: [String] = [
            """
            1. Introduction
            Figure 2 shows that effluent ammonia spikes under winter shock loads.
            Table 1 lists the stoichiometric coefficients calibrated in prior work.
            As derived in Eq. (5), the nitrification rate saturates monotonically, whereas Eq. (9) defines auxiliary flux.
            """,
            """
            2. Model Formulation & Validation
            Figure 2: Dynamic effluent ammonia prediction under winter shock load regimes.
            Table 1: Calibrated ASM3-NODE stoichiometric and kinetic parameters.
            Table II: Cross-plant generalization metrics across four municipal WWTPs.
            r_N = mu_max * S_NH / (K_NH + S_NH)    (5)
            """
        ]

        let idx = ResearchDocumentIndexer.buildIndex(pageTexts: manuscript)
        let fig2 = idx.assets.first { $0.kind == .figure && $0.label == "Figure 2" }
        let tab1 = idx.assets.first { $0.kind == .table && $0.label == "Table 1" }
        let tabII = idx.assets.first { $0.kind == .table && $0.label == "Table II" }
        let eq5 = idx.assets.first { $0.kind == .equation && $0.label == "Eq. (5)" }
        let eq9 = idx.assets.first { $0.kind == .equation && $0.label == "Eq. (9)" }

        try assertInv(fig2?.pageIndex == 1, "Wrapped prose 'Figure 2 shows...' hijacked formal Figure 2 caption: \(String(describing: fig2))")
        try assertInv(tab1?.pageIndex == 1, "Wrapped prose 'Table 1 lists...' hijacked formal Table 1 caption: \(String(describing: tab1))")
        try assertInv(tabII?.pageIndex == 1, "Roman numeral Table II must be indexed on page 1: \(String(describing: tabII))")
        try assertInv(eq5?.pageIndex == 1, "Inline 'Eq. (5)' mention on page 0 hijacked displayed tag (5) on page 1: \(String(describing: eq5))")
        try assertInv(eq9?.pageIndex == 0, "Standalone 'Eq. (9)' with no displayed tag must survive as fallback on page 0")

        try assertInv(
            ResearchDocumentIndexer.matchesExactBoundaries(
                leadingText: "Measured DO concentration",
                leadingRange: NSRange(location: 9, length: 2),
                trailingText: "Measured DO concentration",
                trailingRange: NSRange(location: 9, length: 2),
                query: "DO"
            ),
            "Whole-word ASCII 'DO' must match"
        )
        try assertInv(
            !ResearchDocumentIndexer.matchesExactBoundaries(
                leadingText: "Hybrid MODEL calibration",
                leadingRange: NSRange(location: 9, length: 2),
                trailingText: "Hybrid MODEL calibration",
                trailingRange: NSRange(location: 9, length: 2),
                query: "DE"
            ),
            "Substring 'DE' inside 'MODEL' must fail exact boundary check"
        )
        try assertInv(
            ResearchDocumentIndexer.matchesExactBoundaries(
                leadingText: "冬季出水DO浓度曲线",
                leadingRange: NSRange(location: 4, length: 2),
                trailingText: "冬季出水DO浓度曲线",
                trailingRange: NSRange(location: 4, length: 2),
                query: "DO"
            ),
            "ASCII acronym adjacent to CJK characters must pass exact boundary check"
        )

        var rng = InvariantRNG(seed: 0x2026_1220_84)
        for trial in 0..<200 {
            let a = rng.nextInt(in: 0...40)
            let b = rng.nextInt(in: 0...80)
            let expanded = ResearchDocumentIndexer.expandCitationNumbers("\(a)-\(b), 999, 1005")
            if a >= 1 && b >= a && (b - a) <= 25 {
                try assertInv(expanded == Array(a...b) + [999], "Valid span expansion mismatch on trial \(trial): \(expanded)")
            } else {
                try assertInv(expanded == [999], "Out-of-bounds citation span \(a)-\(b) must be rejected fail-closed, got \(expanded)")
            }

            let tag = "SYS\(trial % 17)"
            let p0 = "We introduce System Dynamics Model \(trial) (\(tag)) and Portable Document Format (PDF) [1-3]."
            let p1 = "Later Alternative System Meaning \(trial) (\(tag)) reappears with Hypertext Transfer Protocol (HTTP)."
            let subIdx = ResearchDocumentIndexer.buildIndex(pageTexts: [p0, p1])
            let matchingAcros = subIdx.acronyms.filter { $0.acronym == tag }
            try assertInv(matchingAcros.count == 1 && matchingAcros[0].pageIndex == 0,
                          "Acronym first-definition uniqueness violated on trial \(trial): \(matchingAcros)")
            try assertInv(!subIdx.acronyms.contains { $0.acronym == "PDF" || $0.acronym == "HTTP" },
                          "Stop-word leaked into acronyms on trial \(trial)")
        }
    }

    // MARK: - Phase 8 (Wave 2): Single-Page O(1) Token Jump Speedup Benchmark (Bottleneck W2-B3)

    static func testSinglePageTokenJumpSpeedupBenchmark() throws {
        let pageCount = 120
        let media = CGRect(x: 0, y: 0, width: 595, height: 794)
        let doc = PDFDocument()
        let fontAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10),
            .foregroundColor: NSColor.black
        ]

        for p in 0..<pageCount {
            let data = NSMutableData()
            var box = media
            let cons = CGDataConsumer(data: data as CFMutableData)!
            let ctx = CGContext(consumer: cons, mediaBox: &box, nil)!
            ctx.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            for row in 0..<28 {
                let y = CGFloat(740 - row * 22)
                let line = row == 10
                    ? "Figure \(p + 1): Dynamic ASM3 reactor state trajectory [1] and governing balance (\(p + 1))."
                    : "Continuous activated sludge mass-balance integration under hydraulic loading regime [1] (1)."
                (line as NSString).draw(at: NSPoint(x: 48, y: y), withAttributes: fontAttrs)
            }
            NSGraphicsContext.restoreGraphicsState()
            ctx.endPDFPage()
            ctx.closePDF()
            doc.insert(PDFDocument(data: data as Data)!.page(at: 0)!, at: doc.pageCount)
        }

        let queries: [(page: Int, token: String)] = (0..<24).map { k in
            let p = (k * 5) % pageCount
            let tok = (k % 2 == 0) ? "[1]" : "Figure \(p + 1)"
            return (p, tok)
        }

        let tLegacy = CFAbsoluteTimeGetCurrent()
        var legacyHits = 0
        for q in queries {
            let page = doc.page(at: q.page)!
            if let hit = doc.findString(q.token, withOptions: [.caseInsensitive]).first(where: { $0.pages.contains(page) }) {
                try assertInv(hit.pages.contains(page), "Legacy hit landed on wrong page")
                legacyHits += 1
            }
        }
        let legacyMs = (CFAbsoluteTimeGetCurrent() - tLegacy) * 1000.0

        let tFast = CFAbsoluteTimeGetCurrent()
        var fastHits = 0
        for q in queries {
            let page = doc.page(at: q.page)!
            if let hit = ResearchDocumentIndexer.findFirstSelectionOnPage(in: doc, pageIndex: q.page, token: q.token) {
                try assertInv(hit.pages.contains(page), "O(1) single-page selection landed on wrong page")
                try assertInv((hit.string ?? "").localizedCaseInsensitiveContains(q.token),
                              "Selected text '\(hit.string ?? "")' does not match token '\(q.token)'")
                fastHits += 1
            }
        }
        let fastMs = max(0.005, (CFAbsoluteTimeGetCurrent() - tFast) * 1000.0)
        let speedup = legacyMs / fastMs

        print(String(format: "  [BENCHMARK] Single-Page Token Jump (120-page PDF x %d lookups): legacy=%.2fms, O(1)-page=%.3fms, speedup=%.1fx",
                     queries.count, legacyMs, fastMs, speedup))

        try assertInv(legacyHits == queries.count && fastHits == queries.count,
                      "Expected \(queries.count) hits, got legacy=\(legacyHits), fast=\(fastHits)")
        try assertInv(speedup >= 15.0, "Expected >=15x single-page jump speedup, got \(speedup)x")
    }

    // MARK: - Phase 9 (Wave 3): Page Drag Algebra, Binary-Search Layout Index & Scroll Cancellation (300 trials)

    static func testPageDragAlgebraAndLayoutIndexProperties() throws {
        var rng = InvariantRNG(seed: 0x2026_1220_91)

        // Linear reference implementation for vertical & 2D grid hit-testing with shifted frames dictionary.
        func legacyVerticalSlot(at point: CGPoint, frames: [Int: CGRect], pageCount: Int) -> VerticalDropTarget? {
            let sorted = frames.filter { $0.key >= 0 && $0.key < pageCount && $0.value.height > 1 }.sorted { $0.key < $1.key }
            guard let first = sorted.first, let last = sorted.last else { return nil }
            if point.y < first.value.midY { return VerticalDropTarget(slot: first.key, indicatorY: first.value.minY) }
            for i in 0..<(sorted.count - 1) where point.y < sorted[i + 1].value.midY {
                return VerticalDropTarget(slot: sorted[i].key + 1, indicatorY: (sorted[i].value.maxY + sorted[i + 1].value.minY) * 0.5)
            }
            return VerticalDropTarget(slot: min(pageCount, last.key + 1), indicatorY: last.value.maxY)
        }

        for trial in 0..<300 {
            // 1. Sidebar width clamping idempotency & bounds
            let reqW = rng.nextCGFloat(in: -50...600)
            let availW = rng.nextCGFloat(in: -20...800)
            let clamped1 = ReaderSidebarMetrics.width(for: reqW, availableWidth: availW)
            let clamped2 = ReaderSidebarMetrics.width(for: clamped1, availableWidth: availW)
            try assertInv(abs(clamped1 - clamped2) < 1e-6, "Sidebar clamping not idempotent on trial \(trial)")
            try assertInv(clamped1 >= ReaderSidebarMetrics.minimumWidth && clamped1 <= ReaderSidebarMetrics.maximumWidth,
                          "Sidebar width \(clamped1) escaped [min, max] on trial \(trial)")

            // 2. Permutation bijection & exact SSOT equivalence between PageDragReflow.previewOrder and PageStructuralOps
            let n = rng.nextInt(in: 1...45)
            var moving: [Int] = []
            for idx in 0..<n where rng.nextInt(in: 0...3) == 0 {
                moving.append(idx)
            }
            let slot = rng.nextInt(in: -5...(n + 5))
            let preview = PageDragReflow.previewOrder(pageCount: n, moving: moving, to: slot)
            try assertInv(preview.count == n && Set(preview) == Set(0..<n),
                          "previewOrder is not a bijection on 0..<\(n) on trial \(trial)")
            let changes = PageStructuralOps.moveChangesOrder(pageCount: n, selectedIndices: moving, to: slot)
            try assertInv(changes == (preview != Array(0..<n)),
                          "moveChangesOrder diverged from previewOrder on trial \(trial)")

            // 3. 1D Vertical binary-search layout index & scroll-delta cancellation equivalence
            var vFrames: [Int: CGRect] = [:]
            var curY: CGFloat = 16
            for idx in 0..<n {
                let h = rng.nextCGFloat(in: 140...220)
                vFrames[idx] = CGRect(x: 10, y: curY, width: 132, height: h)
                curY += h + 12
            }
            let deltaY = rng.nextCGFloat(in: -600...600)
            let queryPt = CGPoint(x: 66, y: rng.nextCGFloat(in: -120...(curY + 120)))
            let shiftedFrames = vFrames.mapValues { $0.offsetBy(dx: 0, dy: -deltaY) }

            let vIndex = PageDragLayoutIndex(pageCount: n, frames: vFrames, isGrid: false)
            let fastV = vIndex.verticalSlot(at: queryPt, scrollDeltaY: deltaY)
            let refV = legacyVerticalSlot(at: queryPt, frames: shiftedFrames, pageCount: n)
            try assertInv(fastV?.slot == refV?.slot,
                          "Vertical binary-search slot \(String(describing: fastV)) != ref \(String(describing: refV)) on trial \(trial)")
            if let fv = fastV, let rv = refV {
                try assertInv(abs(fv.indicatorY - rv.indicatorY) < 1e-4, "Vertical indicatorY mismatch on trial \(trial)")
            }

            let offsetsUnshifted = PageDragReflow.liveOffsets(pageCount: n, moving: moving, to: slot, baseFrames: vFrames, isGrid: false)
            let offsetsShifted = PageDragReflow.liveOffsets(pageCount: n, moving: moving, to: slot, baseFrames: shiftedFrames, isGrid: false)
            try assertInv(offsetsUnshifted.keys == offsetsShifted.keys, "Scroll-delta keys mismatch on trial \(trial)")
            for (k, u) in offsetsUnshifted {
                let s = offsetsShifted[k]!
                try assertInv(abs(u.width - s.width) < 1e-4 && abs(u.height - s.height) < 1e-4,
                              "Scroll-delta cancellation violated in liveOffsets on trial \(trial): \(u) vs \(s)")
            }

            // 4. 2D Grid binary-search slot monotonicity across X within each row
            let cols = rng.nextInt(in: 2...5)
            var gFrames: [Int: CGRect] = [:]
            for idx in 0..<n {
                let r = idx / cols
                let c = idx % cols
                gFrames[idx] = CGRect(x: 24 + CGFloat(c) * 184, y: 24 + CGFloat(r) * 244, width: 164, height: 220)
            }
            let gIndex = PageDragLayoutIndex(pageCount: n, frames: gFrames, isGrid: true)
            let testRowY = 24 + CGFloat(rng.nextInt(in: 0...max(0, (n - 1) / cols))) * 244 + 90 - deltaY
            var prevGridSlot = -1
            for stepX in stride(from: CGFloat(0), through: CGFloat(cols * 190 + 40), by: 45) {
                if let gs = gIndex.gridSlot(at: CGPoint(x: stepX, y: testRowY), scrollDeltaY: deltaY) {
                    try assertInv(gs.slot >= 0 && gs.slot <= n, "Grid slot \(gs.slot) out of bounds 0...\(n)")
                    try assertInv(gs.slot >= prevGridSlot, "Grid horizontal slot monotonicity violated: \(gs.slot) < \(prevGridSlot)")
                    prevGridSlot = gs.slot
                }
            }
        }
    }

    // MARK: - Phase 9 (Wave 3): Viewport Overlay Clamping, Narrow Split Symmetry & Scroll Hysteresis (300 trials)

    static func testViewportOverlayClampingAndScrollHysteresisProperties() throws {
        var rng = InvariantRNG(seed: 0x2026_1220_92)

        // Regression W3-BUG4: 340pt/360pt annotation bubble inside a 280pt Split View pane must center symmetrically at 140pt (not clip right at 182pt/194pt!).
        let narrowPane = CGSize(width: 280, height: 620)
        let selCenter = ViewportOverlayGeometry.clampOverlayCenter(
            anchor: CGPoint(x: 20, y: 300),
            overlaySize: CGSize(width: 340, height: 46),
            containerSize: narrowPane,
            edgeMargin: 12
        )
        try assertInv(abs(selCenter.x - 140.0) < 1e-5,
                      "Expected symmetric centering x=140 in 280pt narrow Split View pane, got \(selCenter.x)")

        for trial in 0..<300 {
            let container = CGSize(width: rng.nextCGFloat(in: 220...1600), height: rng.nextCGFloat(in: 200...1100))
            let overlay = CGSize(width: rng.nextCGFloat(in: 120...720), height: rng.nextCGFloat(in: 44...520))
            let topInset = rng.nextCGFloat(in: 0...42)
            let margin: CGFloat = 12
            let anchor = CGPoint(x: rng.nextCGFloat(in: -100...1700), y: rng.nextCGFloat(in: -100...1200))

            let center = ViewportOverlayGeometry.clampOverlayCenter(
                anchor: anchor,
                overlaySize: overlay,
                containerSize: container,
                topInset: topInset,
                edgeMargin: margin
            )

            if overlay.width + 2 * margin <= container.width {
                try assertInv(center.x - overlay.width * 0.5 >= margin - 1e-4,
                              "Left edge overflowed margin on trial \(trial)")
                try assertInv(center.x + overlay.width * 0.5 <= container.width - margin + 1e-4,
                              "Right edge overflowed container on trial \(trial)")
            } else {
                try assertInv(abs(center.x - container.width * 0.5) < 1e-4,
                              "Oversized overlay must center horizontally on trial \(trial)")
            }

            if overlay.height + 2 * margin <= container.height - topInset {
                try assertInv(center.y - overlay.height * 0.5 >= topInset + margin - 1e-4,
                              "Top edge invaded topInset chrome on trial \(trial)")
                try assertInv(center.y + overlay.height * 0.5 <= container.height - margin + 1e-4,
                              "Bottom edge overflowed container on trial \(trial)")
            } else {
                try assertInv(abs(center.y - (topInset + container.height) * 0.5) < 1e-4,
                              "Oversized vertical overlay must center inside [topInset, height] on trial \(trial)")
            }

            // Destination point sanitizer fail-closed bounds under non-zero cropBox.origin & NaN/Inf
            let cropBox = CGRect(
                x: rng.nextCGFloat(in: -40...80),
                y: rng.nextCGFloat(in: -40...80),
                width: rng.nextCGFloat(in: 200...800),
                height: rng.nextCGFloat(in: 200...1000)
            )
            let nanDest = ViewportOverlayGeometry.sanitizeDestinationPoint(
                rawPoint: CGPoint(x: CGFloat.nan, y: CGFloat.infinity),
                pageBounds: cropBox
            )
            try assertInv(nanDest.x == cropBox.minX && nanDest.y == cropBox.maxY,
                          "/XYZ null NaN/Inf destination must land at top-left (minX, maxY) of cropBox")
            let arbPt = CGPoint(x: rng.nextCGFloat(in: -500...1500), y: rng.nextCGFloat(in: -500...1500))
            let cleanPt = ViewportOverlayGeometry.sanitizeDestinationPoint(rawPoint: arbPt, pageBounds: cropBox)
            try assertInv(cropBox.insetBy(dx: -1e-5, dy: -1e-5).contains(cleanPt),
                          "Sanitized destination escaped cropBox on trial \(trial)")

            // LinkPhraseWindowGeometry translation covariance under cropBox.origin shift
            let shift = CGPoint(x: rng.nextCGFloat(in: 15...65), y: rng.nextCGFloat(in: 15...65))
            let basePage = CGRect(x: 0, y: 0, width: 595, height: 842)
            let linkRect = CGRect(x: rng.nextCGFloat(in: 36...520), y: rng.nextCGFloat(in: 60...760), width: 32, height: 11)
            let emptyMid = (trial % 2 == 0)
            let w0 = LinkPhraseWindowGeometry.compute(linkBounds: linkRect, pageBounds: basePage, hasEmptyMidGutter: emptyMid)
            let wShift = LinkPhraseWindowGeometry.compute(
                linkBounds: linkRect.offsetBy(dx: shift.x, dy: shift.y),
                pageBounds: basePage.offsetBy(dx: shift.x, dy: shift.y),
                hasEmptyMidGutter: emptyMid
            )
            try assertInv(abs((wShift.expandedPhraseRect.minX - shift.x) - w0.expandedPhraseRect.minX) < 1e-4
                          && abs((wShift.expandedPhraseRect.width) - w0.expandedPhraseRect.width) < 1e-4,
                          "LinkPhraseWindowGeometry violated cropBox translation covariance on trial \(trial)")
        }

        // ScrollChromeTracker flipped vs unflipped equivalence & hysteresis verification
        var flipped = ScrollChromeTracker()
        var unflipped = ScrollChromeTracker()
        let docH: CGFloat = 2400
        let visH: CGFloat = 800
        let topIn: CGFloat = 38
        let span = docH - visH + topIn
        let distances: [CGFloat] = [0, 30, 55, 85, 95, 82, 70, 15]
        var states: [Bool?] = []
        for d in distances {
            let fOut = flipped.update(docHeight: docH, visHeight: visH, topInset: topIn, isFlipped: true, originY: d - topIn)
            let uOut = unflipped.update(docHeight: docH, visHeight: visH, topInset: topIn, isFlipped: false, originY: span - d)
            try assertInv(fOut == uOut, "Flipped (\(String(describing: fOut))) != unflipped (\(String(describing: uOut))) at distance \(d)")
            states.append(fOut)
        }
        try assertInv(states.first == false, "Near top (d=0) must force reveal (false)")
        try assertInv(states.contains(true), "Sustained downward scroll past 64pt must hide chrome (true)")
        try assertInv(states.last == false, "Upward scroll / top return must reveal chrome (false)")
    }

    // MARK: - Phase 9 (Wave 3): Preflight Flatten & VisualDiff Non-Zero CropBox / Rotation Invariance (Bug W3-BUG7)

    static func testPreflightFlattenAndVisualDiffCropBoxRotationInvariance() throws {
        // Build two visually identical upright pages:
        // - Page A: standard origin (0, 0), cropBox 500x700, rotation 0, dark corner block near upright bottom-left (20, 20, 60, 60).
        // - Page B: shifted mediaBox/cropBox origin (48, 64, 500, 700), dark corner block at (48+20, 64+20, 60, 60).
        func makeCroppedPage(origin: CGPoint, addRevisionInk: Bool) -> PDFPage {
            let media = CGRect(x: 0, y: 0, width: origin.x + 540, height: origin.y + 740)
            let data = NSMutableData()
            var box = media
            let cons = CGDataConsumer(data: data as CFMutableData)!
            let ctx = CGContext(consumer: cons, mediaBox: &box, nil)!
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(media)
            // Corner fiducial inside cropBox at local (+20, +20)
            ctx.setFillColor(CGColor(red: 0.08, green: 0.12, blue: 0.20, alpha: 1))
            ctx.fill(CGRect(x: origin.x + 20, y: origin.y + 20, width: 64, height: 64))
            if addRevisionInk {
                ctx.setFillColor(CGColor(red: 0.05, green: 0.05, blue: 0.05, alpha: 1))
                ctx.fill(CGRect(x: origin.x + 220, y: origin.y + 340, width: 120, height: 48))
            }
            ctx.endPDFPage()
            ctx.closePDF()
            let p = PDFDocument(data: data as Data)!.page(at: 0)!
            p.setBounds(CGRect(x: origin.x, y: origin.y, width: 500, height: 700), for: .cropBox)
            return p
        }

        let cleanOriginPage = makeCroppedPage(origin: .zero, addRevisionInk: false)
        let shiftedCleanPage = makeCroppedPage(origin: CGPoint(x: 48, y: 64), addRevisionInk: false)
        let shiftedRevisedPage = makeCroppedPage(origin: CGPoint(x: 48, y: 64), addRevisionInk: true)

        // 1. VisualDiffEngine must NOT produce double-translation ghost diffs when cropBox.origin != (0, 0)!
        let identicalDiff = VisualDiffEngine.computePageDiff(leftPage: cleanOriginPage, rightPage: shiftedCleanPage)
        try assertInv(identicalDiff.changedRatio < 0.002,
                      "Non-zero cropBox.origin caused false double-translation diff ratio \(identicalDiff.changedRatio)")
        let revisionDiff = VisualDiffEngine.computePageDiff(leftPage: cleanOriginPage, rightPage: shiftedRevisedPage)
        try assertInv(revisionDiff.changedPixelCount > 400 && revisionDiff.diffImage != nil,
                      "Expected localized revision diff pixels, got \(revisionDiff.changedPixelCount)")

        // 2. PDFPreflightEngine rotated paper classification & lossless non-zero cropBox flattening
        let doc = PDFDocument()
        doc.insert(shiftedCleanPage, at: 0)
        let rotA4 = PageStructuralOps.makeBlankPage(matching: nil)!
        rotA4.rotation = 90
        doc.insert(rotA4, at: 1)
        doc.documentAttributes = [
            PDFDocumentAttribute.authorAttribute: "Author Name",
            PDFDocumentAttribute.creatorAttribute: "LaTeX",
        ]
        let annot = PDFAnnotation(bounds: CGRect(x: 70, y: 90, width: 80, height: 20), forType: .highlight, withProperties: nil)
        shiftedCleanPage.addAnnotation(annot)

        let reportBefore = PDFPreflightEngine.inspect(document: doc)
        try assertInv(reportBefore.pageSizeGroups.contains { $0.paperLabel == "A4 (Landscape)" },
                      "90-degree rotated A4 page must classify as A4 (Landscape), got \(reportBefore.pageSizeGroups.map(\.paperLabel))")
        try assertInv(reportBefore.annotationCount == 1 && reportBefore.metadata.hasIdentifyingMetadata,
                      "Expected pre-flatten warnings")

        let flatData = PDFPreflightEngine.buildAnonymizedFlattenedPDFData(from: doc)
        try assertInv(flatData != nil, "Failed to build flattened anonymized PDF")
        let flatDoc = PDFDocument(data: flatData!)!
        let reportAfter = PDFPreflightEngine.inspect(document: flatDoc)
        try assertInv(reportAfter.pageCount == 2 && reportAfter.annotationCount == 0 && !reportAfter.metadata.hasIdentifyingMetadata,
                      "Flattened PDF leaked annotations or metadata: \(reportAfter)")

        // Verify the flattened page 0 preserved the fiducial block at local (20, 20) without non-zero cropBox clipping!
        let flatPage0 = flatDoc.page(at: 0)!
        let flatDiff = VisualDiffEngine.computePageDiff(leftPage: cleanOriginPage, rightPage: flatPage0)
        // Only the yellow highlight annotation differs slightly if drawn; disable annotations check by comparing fiducial dimensions:
        try assertInv(abs(flatPage0.bounds(for: .cropBox).width - 500) < 1 && abs(flatPage0.bounds(for: .cropBox).height - 700) < 1,
                      "Flattened page 0 dimensions corrupted: \(flatPage0.bounds(for: .cropBox))")
        try assertInv(flatDiff.changedRatio < 0.05, "Flattened cropped page shifted or clipped content (diff=\(flatDiff.changedRatio))")

        let flatPage1 = flatDoc.page(at: 1)!
        try assertInv(flatPage1.bounds(for: .cropBox).width > flatPage1.bounds(for: .cropBox).height,
                      "Flattened 90-degree rotated page lost landscape orientation: \(flatPage1.bounds(for: .cropBox))")
    }

    // MARK: - Phase 9 (Wave 3): O(log N) Outline Sync & PageDragLayoutIndex Speedup Benchmarks (W3-B1 & W3-B2)

    static func testOutlineSyncAndPageDragIndexSpeedupBenchmarks() throws {
        // 1. W3-B1: 180-page PDF with 120 TOC nodes across 200 scroll ticks
        let pageCount = 180
        let doc = PDFDocument()
        let blankTemplate = PageStructuralOps.makeBlankPage(matching: nil)!
        for _ in 0..<pageCount {
            doc.insert(blankTemplate.copy() as! PDFPage, at: doc.pageCount)
        }

        var tocDestinations: [(id: String, dest: PDFDestination, pageIdx: Int, depth: Int)] = []
        for k in 0..<120 {
            let pIdx = min(pageCount - 1, (k * pageCount) / 120)
            let dest = PDFDestination(page: doc.page(at: pIdx)!, at: CGPoint(x: 0, y: 800))
            tocDestinations.append(("sec-\(k / 4)/\(k % 4)", dest, pIdx, k % 3))
        }

        // Legacy per-scroll-tick flatten + doc.index(for: page) + OutlineSyncIndex rebuild
        let tLegacyTOC = CFAbsoluteTimeGetCurrent()
        var legacyIDs: [String?] = []
        legacyIDs.reserveCapacity(200)
        for tick in 0..<200 {
            let curPage = tick % pageCount
            var entries: [OutlineSyncEntry] = []
            entries.reserveCapacity(tocDestinations.count)
            for node in tocDestinations {
                if let p = node.dest.page {
                    let idx = doc.index(for: p)
                    if idx != NSNotFound {
                        entries.append(OutlineSyncEntry(id: node.id, pageIndex: idx, depth: node.depth))
                    }
                }
            }
            legacyIDs.append(OutlineSyncIndex(entries: entries).activeNodeID(for: curPage))
        }
        let legacyTOCMs = (CFAbsoluteTimeGetCurrent() - tLegacyTOC) * 1000.0

        // Wave 3 pre-indexed O(1) pageMap + cached OutlineSyncIndex O(log |T|) binary search
        let tFastTOC = CFAbsoluteTimeGetCurrent()
        var pageMap: [ObjectIdentifier: Int] = [:]
        pageMap.reserveCapacity(doc.pageCount)
        for i in 0..<doc.pageCount {
            if let p = doc.page(at: i) { pageMap[ObjectIdentifier(p)] = i }
        }
        let cachedEntries = tocDestinations.compactMap { node -> OutlineSyncEntry? in
            guard let p = node.dest.page, let idx = pageMap[ObjectIdentifier(p)] else { return nil }
            return OutlineSyncEntry(id: node.id, pageIndex: idx, depth: node.depth)
        }
        let cachedIndex = OutlineSyncIndex(entries: cachedEntries)
        var fastIDs: [String?] = []
        fastIDs.reserveCapacity(200)
        for tick in 0..<200 {
            fastIDs.append(cachedIndex.activeNodeID(for: tick % pageCount))
        }
        let fastTOCMs = max(0.002, (CFAbsoluteTimeGetCurrent() - tFastTOC) * 1000.0)
        let tocSpeedup = legacyTOCMs / fastTOCMs

        print(String(format: "  [BENCHMARK] Scroll-to-TOC Sync (180p, 120 nodes x 200 ticks): legacy=%.2fms, pre-indexed O(log N)=%.3fms, speedup=%.1fx",
                     legacyTOCMs, fastTOCMs, tocSpeedup))
        try assertInv(legacyIDs == fastIDs, "Pre-indexed TOC sync diverged from legacy resolution")
        try assertInv(tocSpeedup >= 25.0, "Expected >=25x TOC sync speedup, got \(tocSpeedup)x")

        // 2. W3-B2: 240-page Contact Sheet 2D grid across 400 drag ticks with edge auto-scroll
        let gridPageCount = 240
        let cols = 5
        var baseFrames: [Int: CGRect] = [:]
        for idx in 0..<gridPageCount {
            baseFrames[idx] = CGRect(
                x: 24 + CGFloat(idx % cols) * 184,
                y: 24 + CGFloat(idx / cols) * 244,
                width: 164,
                height: 220
            )
        }

        func legacyGridSlot(at point: CGPoint, shifted: [Int: CGRect], count: Int) -> Int? {
            let items = shifted
                .filter { $0.key >= 0 && $0.key < count && $0.value.width > 1 && $0.value.height > 1 }
                .map { (index: $0.key, rect: $0.value) }
                .sorted { $0.index < $1.index }
            guard !items.isEmpty else { return nil }
            var rows: [[(index: Int, rect: CGRect)]] = []
            for item in items {
                if var last = rows.last, let ref = last.first, abs(item.rect.midY - ref.rect.midY) < max(28, ref.rect.height * 0.45) {
                    last.append(item)
                    rows[rows.count - 1] = last
                } else {
                    rows.append([item])
                }
            }
            for r in rows.indices { rows[r].sort { $0.rect.minX < $1.rect.minX } }
            rows.sort { ($0.first?.rect.midY ?? 0) < ($1.first?.rect.midY ?? 0) }
            let sel = rows.min { a, b in
                let ay = a.reduce(CGFloat(0)) { $0 + $1.rect.midY } / CGFloat(a.count)
                let by = b.reduce(CGFloat(0)) { $0 + $1.rect.midY } / CGFloat(b.count)
                return abs(point.y - ay) < abs(point.y - by)
            } ?? rows[0]
            for item in sel where point.x < item.rect.midX { return item.index }
            return min(count, (sel.last?.index ?? 0) + 1)
        }

        let tLegacyDrag = CFAbsoluteTimeGetCurrent()
        var legacySlots: [Int?] = []
        legacySlots.reserveCapacity(400)
        for tick in 0..<400 {
            let scrollDelta = CGFloat(tick * 18)
            let pt = CGPoint(x: CGFloat(40 + (tick * 73) % 880), y: CGFloat(80 + (tick * 41) % 640))
            let shifted = baseFrames.mapValues { $0.offsetBy(dx: 0, dy: -scrollDelta) }
            legacySlots.append(legacyGridSlot(at: pt, shifted: shifted, count: gridPageCount))
        }
        let legacyDragMs = (CFAbsoluteTimeGetCurrent() - tLegacyDrag) * 1000.0

        let tFastDrag = CFAbsoluteTimeGetCurrent()
        let layoutIdx = PageDragLayoutIndex(pageCount: gridPageCount, frames: baseFrames, isGrid: true)
        var fastSlots: [Int?] = []
        fastSlots.reserveCapacity(400)
        for tick in 0..<400 {
            let scrollDelta = CGFloat(tick * 18)
            let pt = CGPoint(x: CGFloat(40 + (tick * 73) % 880), y: CGFloat(80 + (tick * 41) % 640))
            fastSlots.append(layoutIdx.gridSlot(at: pt, scrollDeltaY: scrollDelta)?.slot)
        }
        let fastDragMs = max(0.002, (CFAbsoluteTimeGetCurrent() - tFastDrag) * 1000.0)
        let dragSpeedup = legacyDragMs / fastDragMs

        print(String(format: "  [BENCHMARK] 2D Contact Sheet Drag Hit-Test (240p x 400 ticks): legacy=%.2fms, PageDragLayoutIndex=%.3fms, speedup=%.1fx",
                     legacyDragMs, fastDragMs, dragSpeedup))
        try assertInv(legacySlots == fastSlots, "PageDragLayoutIndex 2D slots diverged from legacy reference")
        try assertInv(dragSpeedup >= 20.0, "Expected >=20x 2D drag hit-test speedup, got \(dragSpeedup)x")
    }

    // MARK: - Phase 9 (Wave 3): PreparedCommandPaletteCatalog Equivalence & Keystroke Speedup Benchmark (W3-B3)

    static func testPreparedCommandPaletteCatalogEquivalenceAndSpeedup() throws {
        let pageCount = 120
        let doc = PDFDocument()
        let blank = PageStructuralOps.makeBlankPage(matching: nil)!
        for _ in 0..<pageCount {
            doc.insert(blank.copy() as! PDFPage, at: doc.pageCount)
        }
        let tocNodes: [(id: String, title: String, dest: PDFDestination)] = (0..<120).map { i in
            ("toc:\(i)", "Section \(i + 1): Activated Sludge Nitrification & Neural ODE Coupling", PDFDestination(page: doc.page(at: i)!, at: .zero))
        }

        let staticCommands: [CommandPaletteItem] = [
            CommandPaletteItem(id: "cmd:split", title: "Same-Document Split View", subtitle: "Split current PDF", keywords: ["split", "分屏"], category: .view),
            CommandPaletteItem(id: "cmd:diff", title: "Enable Split Visual Diff", subtitle: "Highlight pixel differences", keywords: ["diff", "对比", "差异"], category: .research),
            CommandPaletteItem(id: "cmd:preflight", title: "Pre-Submission Preflight & Anonymize", subtitle: "Strip metadata", keywords: ["preflight", "预检", "匿名"], category: .research),
            CommandPaletteItem(id: "cmd:area", title: "Toggle Area Box Selection", subtitle: "Copy 300 DPI PNG", keywords: ["formula", "公式", "框选"], category: .research),
        ]

        let queries = ["", "s", "sp", "spl", "split", "diff", "nitr", "neural", "ode", "sec 4", "公式", "分屏", "匿名", "s12a", "coupling"]

        func legacyFilter(query rawQuery: String, items: [CommandPaletteItem], limit: Int) -> [CommandPaletteItem] {
            let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !query.isEmpty else { return Array(items.prefix(limit)) }
            var scored: [(item: CommandPaletteItem, score: Int, idx: Int)] = []
            for (index, item) in items.enumerated() {
                let title = item.title.lowercased()
                let subtitle = item.subtitle.lowercased()
                var matchedScore: Int?
                if title == query { matchedScore = 1200 }
                else if title.hasPrefix(query) { matchedScore = 1000 - min(200, title.count - query.count) }
                else if title.contains(" \(query)") || title.contains("-\(query)") || title.contains("/\(query)") { matchedScore = 750 }
                else if title.contains(query) { matchedScore = 550 }
                else {
                    for kw in item.keywords {
                        let lkw = kw.lowercased()
                        if lkw == query { matchedScore = 500; break }
                        if lkw.hasPrefix(query) { matchedScore = 420; break }
                        if lkw.contains(query) { matchedScore = 320; break }
                    }
                    if matchedScore == nil, !subtitle.isEmpty, subtitle.contains(query) { matchedScore = 260 }
                    if matchedScore == nil {
                        var qIdx = query.startIndex
                        var tIdx = title.startIndex
                        var gaps = 0
                        var matchedAny = false
                        while qIdx < query.endIndex && tIdx < title.endIndex {
                            if query[qIdx] == title[tIdx] {
                                matchedAny = true
                                qIdx = query.index(after: qIdx)
                            } else if matchedAny {
                                gaps += 1
                            }
                            tIdx = title.index(after: tIdx)
                        }
                        if qIdx == query.endIndex { matchedScore = max(10, 180 - gaps * 3) }
                    }
                }
                if let s = matchedScore { scored.append((item, s, index)) }
            }
            scored.sort { $0.score != $1.score ? ($0.score > $1.score) : ($0.idx < $1.idx) }
            return scored.prefix(limit).map(\.item)
        }

        // Legacy per-keystroke catalog rebuild (doc.index(for:)) + Foundation String.contains lowercasing
        let tLegacy = CFAbsoluteTimeGetCurrent()
        var legacyResults: [[String]] = []
        for round in 0..<16 {
            let q = queries[round % queries.count]
            var all = staticCommands
            for n in tocNodes {
                let pIdx = n.dest.page.map { doc.index(for: $0) } ?? -1
                let sub = pIdx >= 0 ? "Page \(pIdx + 1)" : ""
                all.append(CommandPaletteItem(id: n.id, title: n.title, subtitle: sub, keywords: ["toc", "section", "目录"], category: .outline))
            }
            legacyResults.append(legacyFilter(query: q, items: all, limit: 16).map(\.id))
        }
        let legacyMs = (CFAbsoluteTimeGetCurrent() - tLegacy) * 1000.0

        // Wave 3 one-time PreparedCommandPaletteCatalog + pre-resolved O(1) page indices across 16 keystrokes
        let tFast = CFAbsoluteTimeGetCurrent()
        var pageMap: [ObjectIdentifier: Int] = [:]
        for i in 0..<doc.pageCount {
            if let p = doc.page(at: i) { pageMap[ObjectIdentifier(p)] = i }
        }
        var built = staticCommands
        for n in tocNodes {
            let pIdx = n.dest.page.flatMap { pageMap[ObjectIdentifier($0)] } ?? -1
            let sub = pIdx >= 0 ? "Page \(pIdx + 1)" : ""
            built.append(CommandPaletteItem(id: n.id, title: n.title, subtitle: sub, keywords: ["toc", "section", "目录"], category: .outline))
        }
        let catalog = PreparedCommandPaletteCatalog(items: built)
        var fastResults: [[String]] = []
        for round in 0..<16 {
            let q = queries[round % queries.count]
            fastResults.append(catalog.filterAndRank(query: q, limit: 16).map(\.id))
        }
        let fastMs = max(0.002, (CFAbsoluteTimeGetCurrent() - tFast) * 1000.0)
        let speedup = legacyMs / fastMs

        print(String(format: "  [BENCHMARK] Command Palette Keystrokes (124 items x 16 keystrokes): legacy=%.2fms, PreparedCatalog=%.3fms, speedup=%.1fx",
                     legacyMs, fastMs, speedup))
        try assertInv(legacyResults == fastResults, "PreparedCommandPaletteCatalog ranking diverged from legacy reference")
        try assertInv(speedup >= 15.0, "Expected >=15x Command Palette keystroke speedup, got \(speedup)x")
    }

    // MARK: - Phase 10: PSD Header/DPI Inspection, CMYK/RGBA sRGB Normalization & Viewport Fit Invariants

    static func testPSDDecodeNormalizeCMYKAlphaAndViewportFitInvariants() throws {
        func makeSyntheticPSD(width: Int, height: Int, channels: Int, bitDepth: Int, colorMode: UInt16, dpi: Double) -> Data {
            var out = Data()
            func appendU16(_ v: UInt16) {
                var be = v.bigEndian
                withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
            }
            func appendU32(_ v: UInt32) {
                var be = v.bigEndian
                withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
            }
            // 1. Header: "8BPS", v1, 6x0, channels, height, width, depth, mode
            out.append(contentsOf: [0x38, 0x42, 0x50, 0x53])
            appendU16(1)
            out.append(Data(repeating: 0, count: 6))
            appendU16(UInt16(channels))
            appendU32(UInt32(height))
            appendU32(UInt32(width))
            appendU16(UInt16(bitDepth))
            appendU16(colorMode)
            // 2. Empty Color Mode Data
            appendU32(0)
            // 3. Image Resources: 8BIM 0x03ED ResolutionInfo
            var res = Data()
            func appendResU16(_ v: UInt16) {
                var be = v.bigEndian
                withUnsafeBytes(of: &be) { res.append(contentsOf: $0) }
            }
            func appendResU32(_ v: UInt32) {
                var be = v.bigEndian
                withUnsafeBytes(of: &be) { res.append(contentsOf: $0) }
            }
            res.append(contentsOf: [0x38, 0x42, 0x49, 0x4D]) // "8BIM"
            appendResU16(0x03ED)
            res.append(contentsOf: [0, 0]) // empty pascal string padded to even
            appendResU32(16)
            let fixedDPI = UInt32((dpi * 65536.0).rounded())
            appendResU32(fixedDPI)
            appendResU16(1) // px/inch
            appendResU16(1)
            appendResU32(fixedDPI)
            appendResU16(1)
            appendResU16(1)
            appendU32(UInt32(res.count))
            out.append(res)
            // 4. Empty Layer and Mask Info
            appendU32(0)
            // 5. Uncompressed planar Image Data (compression = 0)
            appendU16(0)
            let pixelsPerPlane = width * height
            for ch in 0..<channels {
                let sample: UInt8 = (colorMode == 4)
                    ? (ch == 0 ? 0 : (ch == 1 ? 220 : (ch == 2 ? 220 : 0))) // CMYK vivid red
                    : (ch == 0 ? 220 : (ch == 1 ? 45 : (ch == 2 ? 60 : 255))) // RGB(A) vivid crimson
                out.append(Data(repeating: sample, count: pixelsPerPlane * max(1, bitDepth / 8)))
            }
            return out
        }

        let fm = FileManager.default
        let tmpDir = fm.temporaryDirectory.appendingPathComponent("vellum-psd-invariants-\(UUID().uuidString)")
        try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpDir) }

        // 1. RGBA 300 DPI PSD inspection & sRGB normalization
        let rgbaURL = tmpDir.appendingPathComponent("figure_rgba.psd")
        try makeSyntheticPSD(width: 120, height: 80, channels: 4, bitDepth: 8, colorMode: 3, dpi: 300.0).write(to: rgbaURL)
        let rgbaMeta = try ScientificAssetInspector.inspect(url: rgbaURL, allowedRoot: tmpDir)
        try assertInv(rgbaMeta.kind == .psd && rgbaMeta.pixelWidth == 120 && rgbaMeta.pixelHeight == 80, "RGBA PSD dims mismatch: \(rgbaMeta)")
        try assertInv(rgbaMeta.isJournalPrintReady, "300 DPI PSD must be print ready: \(rgbaMeta)")
        try assertInv(rgbaMeta.hasAlpha == true, "4-channel RGB PSD must report hasAlpha == true")

        guard let rgbaCG = try ScientificAssetInspector.loadRasterCGImage(from: rgbaURL, allowedRoot: tmpDir) else {
            throw InvariantFailure(message: "Failed to decode synthetic RGBA PSD")
        }
        try assertInv(rgbaCG.width == 120 && rgbaCG.height == 80, "Decoded RGBA PSD size mismatch")
        try assertInv(rgbaCG.bitsPerComponent == 8 && rgbaCG.colorSpace?.name == CGColorSpace.sRGB,
                      "Decoded PSD must be normalized to 8-bit sRGB, got bpc=\(rgbaCG.bitsPerComponent), cs=\(String(describing: rgbaCG.colorSpace?.name))")

        // 2. CMYK 300 DPI PSD must normalize to 8-bit sRGB (never leak raw CMYK texture to SwiftUI/Metal!)
        let cmykURL = tmpDir.appendingPathComponent("journal_cmyk.psd")
        try makeSyntheticPSD(width: 96, height: 64, channels: 4, bitDepth: 8, colorMode: 4, dpi: 300.0).write(to: cmykURL)
        let cmykMeta = try ScientificAssetInspector.inspect(url: cmykURL, allowedRoot: tmpDir)
        try assertInv(cmykMeta.colorModel == "CMYK" && cmykMeta.isJournalPrintReady, "CMYK PSD metadata mismatch: \(cmykMeta)")
        guard let cmykCG = try ScientificAssetInspector.loadRasterCGImage(from: cmykURL, allowedRoot: tmpDir) else {
            throw InvariantFailure(message: "Failed to decode synthetic CMYK PSD")
        }
        try assertInv(cmykCG.bitsPerComponent == 8 && cmykCG.colorSpace?.name == CGColorSpace.sRGB,
                      "CMYK PSD must be normalized to 8-bit sRGB for Metal/SwiftUI rendering")

        // 3. Regression: 4-channel RGB PSD with POSITIVE layerCount (+1) and inverted saved-selection mask in Ch4
        // (Ch4 == 0 on crimson subject, Ch4 == 255 on background). macOS ImageIO erroneously erases the subject
        // into alpha=0; VellumCore must honor Adobe's signed layerCount spec and render the subject opaque!
        func makeMaskChannelPSD(signedLayerCount: Int16) -> Data {
            let w = 64, h = 64
            var out = Data()
            func u16(_ v: UInt16) { var be = v.bigEndian; withUnsafeBytes(of: &be) { out.append(contentsOf: $0) } }
            func u32(_ v: UInt32) { var be = v.bigEndian; withUnsafeBytes(of: &be) { out.append(contentsOf: $0) } }
            out.append(contentsOf: [0x38, 0x42, 0x50, 0x53]) // 8BPS
            u16(1); out.append(Data(repeating: 0, count: 6))
            u16(4); u32(UInt32(h)); u32(UInt32(w)); u16(8); u16(3)
            u32(0) // color mode data
            u32(0) // image resources
            // Minimal Layer & Mask Info section containing signed layerCount
            u32(6) // layerSectionLen
            u32(2) // layerInfoLen
            u16(UInt16(bitPattern: signedLayerCount))
            // Raw uncompressed planar image data (compression = 0)
            u16(0)
            out.append(Data(repeating: 215, count: w * h)) // R
            out.append(Data(repeating: 40, count: w * h))  // G
            out.append(Data(repeating: 50, count: w * h))  // B
            out.append(Data(repeating: 0, count: w * h))   // Ch4: 0 everywhere (inverted mask or transparent)
            return out
        }

        func readCenterRGBA(_ cg: CGImage) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
            var px = [UInt8](repeating: 0, count: 4)
            let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
            if let ctx = CGContext(
                data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ) {
                ctx.draw(cg, in: CGRect(x: -CGFloat(cg.width / 2), y: -CGFloat(cg.height / 2), width: CGFloat(cg.width), height: CGFloat(cg.height)))
            }
            return (px[0], px[1], px[2], px[3])
        }

        let maskPSDURL = tmpDir.appendingPathComponent("id_photo_mask_channel.psd")
        let maskPSDData = makeMaskChannelPSD(signedLayerCount: 1)
        try maskPSDData.write(to: maskPSDURL)
        let maskHeader = PSDHeaderInfo.parse(from: maskPSDData)
        try assertInv(maskHeader?.signedLayerCount == 1 && maskHeader?.compositeHasTransparency == false && maskHeader?.hasOpaqueCompositeWithExtraChannels == true,
                      "Positive layerCount PSD must report opaque composite with extra channels: \(String(describing: maskHeader))")
        let maskMeta = try ScientificAssetInspector.inspect(url: maskPSDURL, allowedRoot: tmpDir)
        try assertInv(maskMeta.hasAlpha == false, "Positive layerCount PSD must report hasAlpha == false")
        guard let maskCG = try ScientificAssetInspector.loadRasterCGImage(from: maskPSDURL, allowedRoot: tmpDir) else {
            throw InvariantFailure(message: "Failed to decode positive-layerCount PSD with extra selection channel")
        }
        let centerOpaque = readCenterRGBA(maskCG)
        try assertInv(centerOpaque.r >= 200 && centerOpaque.g <= 55 && centerOpaque.a == 255,
                      "Extra selection channel erased opaque subject! Got RGBA=\(centerOpaque)")

        // Negative layerCount (-1) MUST preserve genuine transparency (A == 0 when Ch4 == 0)
        let transPSDURL = tmpDir.appendingPathComponent("true_alpha_negative_layers.psd")
        let transPSDData = makeMaskChannelPSD(signedLayerCount: -1)
        try transPSDData.write(to: transPSDURL)
        let transHeader = PSDHeaderInfo.parse(from: transPSDData)
        try assertInv(transHeader?.compositeHasTransparency == true && transHeader?.hasOpaqueCompositeWithExtraChannels == false,
                      "Negative layerCount PSD must report compositeHasTransparency == true")
        if let transCG = PSDCompositeDecoder.decode(data: transPSDData, header: transHeader!) {
            let centerTrans = readCenterRGBA(transCG)
            try assertInv(centerTrans.a == 0, "Negative layerCount PSD must preserve alpha=0, got \(centerTrans)")
        } else {
            throw InvariantFailure(message: "PSDCompositeDecoder failed on negative-layerCount PSD")
        }

        // 4. Corrupt PSD must fail closed (nil, zero crash)
        let corruptURL = tmpDir.appendingPathComponent("corrupt.psd")
        try Data("NOT_A_PSD_HEADER".utf8).write(to: corruptURL)
        try assertInv(PSDHeaderInfo.parse(from: Data("NOT_A_PSD_HEADER".utf8)) == nil, "Corrupt header must return nil")
        let corruptCG = try ScientificAssetInspector.loadRasterCGImage(from: corruptURL, allowedRoot: tmpDir)
        try assertInv(corruptCG == nil, "Corrupt PSD must fail closed to nil")

        // 5. 200-trial property test for ScientificAssetViewportGeometry.fitScale & clampedZoom
        var rng = InvariantRNG(seed: 0x2026_1221_10)
        for trial in 0..<200 {
            let iw = rng.nextCGFloat(in: 32...9000)
            let ih = rng.nextCGFloat(in: 32...9000)
            let vw = rng.nextCGFloat(in: 240...2560)
            let vh = rng.nextCGFloat(in: 200...1600)
            let fit = ScientificAssetViewportGeometry.fitScale(imageSize: CGSize(width: iw, height: ih), viewportSize: CGSize(width: vw, height: vh))
            try assertInv(fit.isFinite && fit >= ScientificAssetViewportGeometry.minZoom && fit <= 1.0,
                          "fitScale out of [minZoom, 1.0] on trial \(trial): \(fit)")
            let disp = ScientificAssetViewportGeometry.displaySize(imageSize: CGSize(width: iw, height: ih), scale: fit)
            try assertInv(disp.width.isFinite && disp.height.isFinite && disp.width >= 32 && disp.height >= 32,
                          "displaySize invalid on trial \(trial): \(disp)")
        }
        try assertInv(ScientificAssetViewportGeometry.clampedZoom(.nan) == 1.0, "NaN zoom must fail closed to 1.0")
        try assertInv(ScientificAssetViewportGeometry.clampedZoom(-5.0) == 1.0, "Negative zoom must fail closed to 1.0")

        // 6. Quick Look Preview & Finder Thumbnail renderer invariants (valid PNG header, opaque mask preservation & aspectFit bounds)
        guard let qlPreview = PSDQuickLookRenderer.renderPreviewPNG(for: maskPSDURL, allowedRoot: tmpDir) else {
            throw InvariantFailure(message: "PSDQuickLookRenderer.renderPreviewPNG returned nil on selection-mask PSD")
        }
        let pngMagic = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        try assertInv(qlPreview.pngData.prefix(8) == pngMagic, "Quick Look preview output must be valid PNG")
        try assertInv(qlPreview.pixelSize == CGSize(width: 64, height: 64), "Quick Look preview size mismatch: \(qlPreview.pixelSize)")
        try assertInv(qlPreview.title.contains("64×64") && qlPreview.title.contains("RGB"), "Quick Look title missing metadata: \(qlPreview.title)")

        guard let qlThumb = PSDQuickLookRenderer.renderThumbnailCGImage(
            for: maskPSDURL,
            allowedRoot: tmpDir,
            maximumSize: CGSize(width: 128, height: 96),
            scale: 2.0
        ) else {
            throw InvariantFailure(message: "PSDQuickLookRenderer.renderThumbnailCGImage returned nil")
        }
        try assertInv(qlThumb.hasAlpha == false && qlThumb.contextSize.width <= 128 && qlThumb.contextSize.height <= 96,
                      "Quick Look thumbnail bounds/alpha mismatch: \(qlThumb)")
        let thumbCenter = readCenterRGBA(qlThumb.image)
        try assertInv(thumbCenter.r >= 200 && thumbCenter.a == 255, "Quick Look thumbnail lost opaque subject: \(thumbCenter)")
    }

    // MARK: - Phase 11: Unified Compression & Archive Engine Invariants (PDF, PNG8, LZW-TIFF, SVG, ZIP/TAR.GZ/TAR.XZ)

    static func testCompressionEnginePNG8TIFFLZWSVGAndArchiveInvariants() throws {
        // 1. PDF Tiered Compression: non-expansion, page-count conservation & optional metadata stripping
        let pdfDoc = PDFDocument()
        let media = CGRect(x: 0, y: 0, width: 595, height: 842)
        for p in 0..<2 {
            let pageData = NSMutableData()
            var box = media
            let cons = CGDataConsumer(data: pageData as CFMutableData)!
            let ctx = CGContext(consumer: cons, mediaBox: &box, nil)!
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(media)
            // Embed a 400x400 synthetic raster figure on page 0
            if p == 0, let srgb = CGColorSpace(name: CGColorSpace.sRGB),
               let bmp = CGContext(
                   data: nil, width: 400, height: 400, bitsPerComponent: 8, bytesPerRow: 1600,
                   space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
               ) {
                for band in 0..<16 {
                    bmp.setFillColor(CGColor(srgbRed: CGFloat(band) / 16.0, green: 0.35, blue: 0.72, alpha: 1.0))
                    bmp.fill(CGRect(x: 0, y: band * 25, width: 400, height: 25))
                }
                if let embedded = bmp.makeImage() {
                    ctx.draw(embedded, in: CGRect(x: 100, y: 300, width: 200, height: 200))
                }
            }
            ctx.endPDFPage()
            ctx.closePDF()
            pdfDoc.insert(PDFDocument(data: pageData as Data)!.page(at: 0)!, at: pdfDoc.pageCount)
        }
        pdfDoc.documentAttributes = [
            PDFDocumentAttribute.authorAttribute: "Dr. Researcher",
            PDFDocumentAttribute.creatorAttribute: "LaTeX",
        ]
        guard let rawPDF = pdfDoc.dataRepresentation() else {
            throw InvariantFailure(message: "Failed serializing synthetic 2-page PDF")
        }

        for tier in PDFCompressionTier.allCases {
            guard let comp = VellumCompressionEngine.compressPDF(data: rawPDF, tier: tier, stripIdentifyingMetadata: false),
                  let parsed = PDFDocument(data: comp) else {
                throw InvariantFailure(message: "compressPDF returned invalid PDF for tier \(tier)")
            }
            try assertInv(parsed.pageCount == 2, "Page count changed under tier \(tier)")
            try assertInv(comp.count <= rawPDF.count, "Monotonic non-expansion violated under tier \(tier): \(comp.count) > \(rawPDF.count)")
        }

        guard let strippedPDF = VellumCompressionEngine.compressPDF(data: rawPDF, tier: .losslessStructure, stripIdentifyingMetadata: true),
              let strippedDoc = PDFDocument(data: strippedPDF) else {
            throw InvariantFailure(message: "Metadata-stripped PDF compression failed")
        }
        let authorAfter = (strippedDoc.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        try assertInv(authorAfter.isEmpty, "Expected stripped Author metadata, got '\(authorAfter)'")

        // 2. Scientific Figure Compression: PNG8 256-color RGBA Median-Cut Quantizer + LZW-TIFF + Single-Page 300 DPI PDF
        let figW = 320, figH = 240
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let figCtx = CGContext(
            data: nil, width: figW, height: figH, bitsPerComponent: 8, bytesPerRow: figW * 4,
            space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            throw InvariantFailure(message: "Failed creating figure CGContext")
        }
        // Leave outer 20px border transparent (alpha=0), draw 8 colored scientific series bars inside
        figCtx.clear(CGRect(x: 0, y: 0, width: figW, height: figH))
        for k in 0..<8 {
            figCtx.setFillColor(CGColor(
                srgbRed: CGFloat((k * 31) % 255) / 255.0,
                green: CGFloat((90 + k * 23) % 255) / 255.0,
                blue: CGFloat((180 - k * 19) % 255) / 255.0,
                alpha: k == 0 ? 0.5 : 1.0
            ))
            figCtx.fill(CGRect(x: 20 + k * 35, y: 20, width: 30, height: 200))
        }
        let figCG = figCtx.makeImage()!

        guard let png8 = VellumCompressionEngine.encodeCompressedCGImage(figCG, format: .pngQuantized8Bit, dpi: 300.0, hasAlpha: true),
              let png32 = VellumCompressionEngine.encodeCompressedCGImage(figCG, format: .pngLossless, dpi: 300.0, hasAlpha: true),
              let tiffLZW = VellumCompressionEngine.encodeCompressedCGImage(figCG, format: .tiffLZW, dpi: 300.0, hasAlpha: true),
              let jpgData = VellumCompressionEngine.encodeCompressedCGImage(figCG, format: .jpeg, dpi: 300.0, quality: 0.80, hasAlpha: true),
              let figPDF = VellumCompressionEngine.encodeCompressedCGImage(figCG, format: .pdfFigure, dpi: 300.0, hasAlpha: true) else {
            throw InvariantFailure(message: "One or more raster figure encoders returned nil")
        }

        // Verify ImageIO decodes PNG8 cleanly with exact dimensions, semi-transparency, and 300 DPI pHYs
        guard let png8Src = CGImageSourceCreateWithData(png8 as CFData, nil),
              let png8Decoded = CGImageSourceCreateImageAtIndex(png8Src, 0, nil) else {
            throw InvariantFailure(message: "ImageIO failed decoding quantized PNG8 output")
        }
        let png8Props = CGImageSourceCopyPropertiesAtIndex(png8Src, 0, nil) as? [CFString: Any]
        let png8DPI = (png8Props?[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue ?? 0
        try assertInv(png8Decoded.width == figW && png8Decoded.height == figH, "PNG8 dimensions mismatch")
        try assertInv(abs(png8DPI - 300.0) <= 1.0, "PNG8 300 DPI pHYs lost, got \(png8DPI)")
        try assertInv(png8.count < png32.count || png8.count < (figW * figH), "PNG8 size unexpectedly bloated: \(png8.count)")

        // Verify LZW-TIFF lossless compression ratio vs raw uncompressed RGBA (320*240*4 = 307,200 bytes)
        let rawUncompressedBytes = figW * figH * 4
        try assertInv(tiffLZW.count < rawUncompressedBytes / 4,
                      "LZW-TIFF failed to compress uniform scientific figure (\(tiffLZW.count) vs \(rawUncompressedBytes))")
        try assertInv(CGImageSourceCreateWithData(tiffLZW as CFData, nil) != nil, "Invalid LZW-TIFF output")
        try assertInv(CGImageSourceCreateWithData(jpgData as CFData, nil) != nil, "Invalid JPEG output")
        try assertInv(VellumFileSafety.isValidPDFData(figPDF), "Invalid single-page figure PDF output")

        // 3. SVG Lossless Vector Minifier: strips editor bloat, folds decimals, strictly preserves <text>
        let bloatedSVG = """
        <!-- Exported from Inkscape 1.3 -->
        <svg xmlns="http://www.w3.org/2000/svg" xmlns:inkscape="http://www.inkscape.org/namespaces/inkscape" xmlns:sodipodi="http://sodipodi.sourceforge.net/DTD/sodipodi-0.dtd" width="600" height="400" viewBox="0 0 600.000000 400.000000" inkscape:version="1.3">
          <metadata><rdf:RDF> bloated author metadata </rdf:RDF></metadata>
          <sodipodi:namedview inkscape:zoom="1.41421356" />
          <g inkscape:label="Layer 1">
            <path d="M 12.3456789 45.6789123 L 298.7654321 199.9999999" stroke="#1f77b4" stroke-width="1.500000" />
            <text x="40.1234567" y="80.9876543">R2 = 0.99876543 (ASM3-NODE)</text>
          </g>
        </svg>
        """
        let minSVG = VellumCompressionEngine.minifySVG(bloatedSVG, coordinateDecimals: 2)
        try assertInv(minSVG.utf8.count < bloatedSVG.utf8.count * 7 / 10,
                      "SVG minifier achieved insufficient reduction: \(minSVG.utf8.count) vs \(bloatedSVG.utf8.count)")
        try assertInv(!minSVG.contains("<!--") && !minSVG.contains("<metadata") && !minSVG.contains("sodipodi:namedview"),
                      "SVG minifier leaked comments or editor metadata: \(minSVG)")
        try assertInv(minSVG.contains("R2 = 0.99876543 (ASM3-NODE)"),
                      "SVG minifier corrupted scientific <text> literal! Got: \(minSVG)")

        // 4. Multi-Format Archive Packager (.zip, .tar.gz, .tar.xz) & Zip-Slip Fail-Closed Security
        var usedNames: Set<String> = []
        let safe1 = VellumCompressionEngine.sanitizeArchiveEntryName("../../../etc/passwd", usedNames: &usedNames)
        let safe2 = VellumCompressionEngine.sanitizeArchiveEntryName("/var/tmp/passwd", usedNames: &usedNames)
        let safe3 = VellumCompressionEngine.sanitizeArchiveEntryName("一寸-董荣录.png", usedNames: &usedNames)
        try assertInv(safe1 == "passwd" && safe2 == "passwd-2" && safe3 == "一寸-董荣录.png",
                      "Zip-Slip sanitization or collision deduplication failed: \(safe1), \(safe2), \(safe3)")

        let entries: [ArchiveEntryItem] = [
            ArchiveEntryItem(filename: "../manuscript.pdf", data: strippedPDF),
            ArchiveEntryItem(filename: "一寸-Figure1.png", data: png8),
            ArchiveEntryItem(filename: "notes.md", data: Data(repeating: 0x41, count: 4096)),
        ]

        guard let zipBytes = VellumCompressionEngine.buildArchive(entries: entries, format: .zip),
              let tgzBytes = VellumCompressionEngine.buildArchive(entries: entries, format: .tarGz),
              let txzBytes = VellumCompressionEngine.buildArchive(entries: entries, format: .tarXz) else {
            throw InvariantFailure(message: "buildArchive returned nil for .zip / .tar.gz / .tar.xz")
        }

        // PKZIP signature `PK\x03\x04`, GZIP signature `\x1F\x8B\x08`, XZ signature `\xFD7zXZ\x00`
        try assertInv(zipBytes.prefix(4) == Data([0x50, 0x4B, 0x03, 0x04]), "Invalid ZIP magic header")
        try assertInv(tgzBytes.prefix(3) == Data([0x1F, 0x8B, 0x08]), "Invalid GZIP (.tar.gz) magic header")
        try assertInv(txzBytes.prefix(6) == Data([0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]), "Invalid XZ (.tar.xz) magic header")

        // Verify real round-trip decompression of .tar.xz via Apple's native COMPRESSION_LZMA decoder
        var decodedTar = Data(count: strippedPDF.count + png8.count + 16_384)
        let decodedTarLen = txzBytes.withUnsafeBytes { srcBuf in
            decodedTar.withUnsafeMutableBytes { dstBuf in
                compression_decode_buffer(
                    dstBuf.baseAddress!.assumingMemoryBound(to: UInt8.self),
                    dstBuf.count,
                    srcBuf.baseAddress!.assumingMemoryBound(to: UInt8.self),
                    srcBuf.count,
                    nil,
                    COMPRESSION_LZMA
                )
            }
        }
        try assertInv(decodedTarLen > strippedPDF.count + png8.count && decodedTarLen % 512 == 0,
                      "Decoded USTAR from .tar.xz invalid length: \(decodedTarLen)")
        let ustarTag = String(data: decodedTar.subdata(in: 257..<262), encoding: .ascii)
        try assertInv(ustarTag == "ustar", "Decoded USTAR magic mismatch: \(String(describing: ustarTag))")
    }
}
