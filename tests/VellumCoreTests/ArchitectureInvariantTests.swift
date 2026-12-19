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
}
