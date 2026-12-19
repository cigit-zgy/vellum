import AppKit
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
}
