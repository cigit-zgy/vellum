import AppKit
import CoreGraphics
import Foundation
import PDFKit
import VellumCore

/// Minimal strict assertion error for standalone CommandLineTools-compatible test execution.
private struct TestFailure: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}

private func check(_ condition: @autoclosure () -> Bool, _ message: String, file: StaticString = #file, line: UInt = #line) throws {
    if !condition() {
        throw TestFailure(message: "\(file):\(line): \(message)")
    }
}

/// Deterministic SplitMix64 PRNG so property tests are 100% reproducible across runs.
private struct SeededRNG {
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

/// Helper: Build synthetic N-page PDF with real vector content streams.
private func makeSyntheticPDF(pageCount: Int) -> PDFDocument {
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
        ctx.setFillColor(CGColor(gray: 0.95, alpha: 1.0))
        ctx.fill(mediaBox)
        ctx.setStrokeColor(CGColor(red: 0.1, green: 0.2, blue: 0.4, alpha: 1.0))
        ctx.setLineWidth(1.0)
        for line in 0..<24 {
            let y = CGFloat(720 - line * 26)
            ctx.move(to: CGPoint(x: 54, y: y))
            ctx.addLine(to: CGPoint(x: 558 - CGFloat((i + line) % 40), y: y))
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

@main
struct VellumTestRunner {
    static func main() {
        let suite: [(String, () throws -> Void)] = [
            ("Bug1/VennUnionProperties(200 trials)", testVennUnionProperties),
            ("Bug1/VennUnionDisjointAndTouchingBoundary", testVennUnionBoundary),
            ("Bug2/OutlineSyncMonotonicity(100 trees)", testOutlineSyncMonotonicity),
            ("Bug2/OutlineSyncEmptyAndOutOfOrderFallback", testOutlineSyncEdgeCases),
            ("Bug3/AnnotationPaletteSSOTAndHexCodec", testAnnotationPaletteSSOT),
            ("Bug4/FileSafetyFailClosedAtomicIO", testFileSafetyFailClosed),
            ("Bug5/StructuralUndoAndSpeedupBenchmark", testStructuralUndoAndSpeedupBenchmark),
            ("Feature1/HoverPeekGeometryInvariants(150 trials)", testHoverPeekGeometryInvariants),
            ("Feature1/HoverPeekSmartFigureIsolationAndSpeed", testHoverPeekSmartFigureIsolationAndSpeed),
            ("Feature4/VisualDiffSymmetryAndSpeedupBenchmark", testVisualDiffSymmetryAndBenchmark),
            ("Feature6/ScientificAssetInspectorAndSVGSanitizer", testScientificAssetInspectorAndSVGSanitizer),
            ("Feature7/ForwardSyncRouterFailClosedSecurity", testForwardSyncRouterFailClosed),
            ("Feature9/PDFPreflightAndAnonymizeRoundTrip", testPDFPreflightAndAnonymizeRoundTrip),
            ("Feature10/NavigationHistoryStackAndCommandPalette", testNavigationHistoryAndCommandPalette),
            ("Phase3/ResearchDocumentIndexerAccuracyAnd100PageSpeed", testResearchDocumentIndexerAccuracyAndSpeed),
            ("Phase4/DocLayoutCoreMLEngineBundledAndPreIndexSpeed", testDocLayoutCoreMLEngineBundledAndPreIndexSpeed),
            ("Phase5/CroppingTenUserRulesHeaderEquationAndLandscape", testCroppingTenUserRulesHeaderEquationAndLandscape),
            ("Phase6/MultiItemGridAndMinerUVectorSnap", testMultiItemGridAndMinerUVectorSnap),
            ("Phase7/UprightPageSpaceBijectionAndNonZeroCropBox(400 trials)", testUprightPageSpaceBijectionProperties),
            ("Phase7/HoverPeekConfigFailClosedValidation", testHoverPeekConfigFailClosedProperties),
            ("Phase7/GridPartitionBijectionAndClassifierIdempotency(300 trials)", testGridPartitionAndClassifierProperties),
            ("Phase7/SingleFlightConcurrencyAndRotationCacheCoherence(16 threads)", testLayoutEngineConcurrencyAndCacheCoherence),
            ("Phase7/CrossPageAnchorRouterO1SpeedupBenchmark", testCrossPageAnchorRouterSpeedupBenchmark),
            ("Phase8/PageAlgebraPermutationAndGroupHomomorphism(300 trials)", testPageAlgebraPermutationAndGroupHomomorphism),
            ("Phase8/UprightSliceExportCropBoxAndRotationInvariance", testUprightSliceExportCropBoxAndRotationInvariance),
            ("Phase8/FileSafetyAtomicExportsAndSyncTeXSandbox", testFileSafetyAtomicExportsAndSyncTeXSandbox),
            ("Phase8/ResearchIndexerFormalPrecedenceAndProperties(200 trials)", testResearchIndexerFormalPrecedenceAndProperties),
            ("Phase8/SinglePageTokenJumpO1SpeedupBenchmark", testSinglePageTokenJumpSpeedupBenchmark),
            ("Phase9/PageDragAlgebraAndLayoutIndexBijection(300 trials)", testPageDragAlgebraAndLayoutIndexProperties),
            ("Phase9/ViewportOverlayClampingAndScrollHysteresis(300 trials)", testViewportOverlayClampingAndScrollHysteresisProperties),
            ("Phase9/PreflightFlattenAndVisualDiffCropBoxRotationInvariance", testPreflightFlattenAndVisualDiffCropBoxRotationInvariance),
            ("Phase9/OutlineSyncAndPageDragIndexSpeedupBenchmarks", testOutlineSyncAndPageDragIndexSpeedupBenchmarks),
            ("Phase9/PreparedCommandPaletteCatalogEquivalenceAndSpeedup", testPreparedCommandPaletteCatalogEquivalenceAndSpeedup),
            ("Phase10/PSDDecodeNormalizeCMYKAlphaAndViewportFitInvariants", testPSDDecodeNormalizeCMYKAlphaAndViewportFitInvariants),
            ("Phase11/CompressionEnginePNG8QuantizeTIFFLZWSVGAndArchiveInvariants", testCompressionEnginePNG8TIFFLZWSVGAndArchiveInvariants),
        ]

        var passed = 0
        var failed = 0
        for (name, fn) in suite {
            do {
                try fn()
                print("[PASS] \(name)")
                passed += 1
            } catch {
                print("[FAIL] \(name): \(error)")
                failed += 1
            }
        }
        print("=== Summary: \(passed) passed, \(failed) failed ===")
        if failed > 0 {
            exit(1)
        }
    }

    static func testVennUnionProperties() throws {
        var rng = SeededRNG(seed: 0x2026_1218)
        let lines: [CGFloat] = [700, 680, 660, 640]

        for trial in 0..<200 {
            let count = rng.nextInt(in: 1...12)
            var rects: [CGRect] = []
            for _ in 0..<count {
                let baseY = lines[rng.nextInt(in: 0...(lines.count - 1))]
                let jitterY = rng.nextCGFloat(in: -1.5...1.5)
                let x = rng.nextCGFloat(in: 40...420)
                let w = rng.nextCGFloat(in: 12...140)
                rects.append(CGRect(x: x, y: baseY + jitterY, width: w, height: 14))
            }

            let mergedA = AnnotationGeometry.mergeLineRects(rects)
            let mergedB = AnnotationGeometry.mergeLineRects(rects.reversed())
            let mergedTwice = AnnotationGeometry.mergeLineRects(mergedA)

            try check(mergedA == mergedTwice, "Idempotency failed on trial \(trial)")
            try check(mergedA == mergedB, "Commutativity failed on trial \(trial)")
            for out in mergedA {
                try check(out.width > 0 && out.height > 0, "Non-positive output rect on trial \(trial)")
            }
            for input in rects {
                let covered = mergedA.contains { out in
                    out.insetBy(dx: -1e-4, dy: -1e-4).contains(input)
                }
                try check(covered, "Containment monotonicity violated on trial \(trial)")
            }
        }
    }

    static func testVennUnionBoundary() throws {
        let existingA = [CGRect(x: 50, y: 700, width: 80, height: 14)]   // [50, 130]
        let existingB = [CGRect(x: 300, y: 700, width: 80, height: 14)]  // [300, 380]
        let incoming = [CGRect(x: 131.5, y: 700, width: 60, height: 14)] // within 2pt gap of A

        let result = AnnotationGeometry.unionQuadSets(
            existingSets: [existingA, existingB],
            incoming: incoming
        )
        try check(result.matchedIndices == [0], "Expected only index 0 to merge, got \(result.matchedIndices)")
        try check(result.mergedRects.count == 1, "Expected 1 merged rect, got \(result.mergedRects.count)")
        try check(abs(result.mergedRects[0].minX - 50) < 1e-4, "minX mismatch")
        try check(abs(result.mergedRects[0].maxX - 191.5) < 1e-4, "maxX mismatch")
    }

    static func testOutlineSyncMonotonicity() throws {
        var rng = SeededRNG(seed: 0x00C0_FFEE)

        for trial in 0..<100 {
            let entryCount = rng.nextInt(in: 1...40)
            var entries: [OutlineSyncEntry] = []
            var currentPage = rng.nextInt(in: 0...5)
            for idx in 0..<entryCount {
                currentPage += rng.nextInt(in: 0...4)
                entries.append(OutlineSyncEntry(id: "node-\(idx)", pageIndex: currentPage, depth: idx % 3))
            }
            let index = OutlineSyncIndex(entries: entries)
            try check(index.isMonotonic, "Monotonic flag false on monotonic tree \(trial)")

            if let firstPage = entries.first?.pageIndex, firstPage > 0 {
                try check(index.activeNodeID(for: firstPage - 1) == nil, "Expected nil before first outline page")
            }
            try check(index.activeNodeID(for: -1) == nil, "Expected nil for negative page")

            let maxPage = (entries.last?.pageIndex ?? 0) + 5
            var prevResolvedIdx = -1
            for page in (entries.first!.pageIndex)...maxPage {
                let resolved = index.activeNodeID(for: page)
                let expected = entries.last(where: { $0.pageIndex <= page })?.id
                try check(resolved == expected, "Outline mismatch at page \(page) on trial \(trial)")
                if let r = resolved, let rIdx = entries.firstIndex(where: { $0.id == r }) {
                    try check(rIdx >= prevResolvedIdx, "Monotonicity violated on trial \(trial)")
                    prevResolvedIdx = rIdx
                }
            }
        }
    }

    static func testOutlineSyncEdgeCases() throws {
        try check(OutlineSyncIndex(entries: []).activeNodeID(for: 0) == nil, "Empty outline must return nil")

        let messy = OutlineSyncIndex(entries: [
            OutlineSyncEntry(id: "a", pageIndex: 5, depth: 0),
            OutlineSyncEntry(id: "b", pageIndex: 2, depth: 0),
            OutlineSyncEntry(id: "c", pageIndex: 10, depth: 0),
        ])
        try check(!messy.isMonotonic, "Messy outline should not be flagged monotonic")
        try check(messy.activeNodeID(for: 3) == "b", "Expected b for page 3")
        try check(messy.activeNodeID(for: 7) == "a", "Expected a for page 7")
        try check(messy.activeNodeID(for: 12) == "c", "Expected c for page 12")
        try check(OutlineSyncIndex.ancestorIDs(for: "0") == [], "Top-level node has no ancestors")
        try check(OutlineSyncIndex.ancestorIDs(for: "0/2/1") == ["0", "0/2"], "Nested node ancestor chain mismatch")
    }

    static func testAnnotationPaletteSSOT() throws {
        try check(
            AnnotationPaletteSlot.allCases.map(\.defaultHex) == ["73FDFF", "FFFC79", "04E472", "FF8AD8"],
            "Palette spec mismatch"
        )
        for slot in AnnotationPaletteSlot.allCases {
            try check(AnnotationPaletteCodec.formatHex(slot.defaultRGB) == slot.defaultHex, "HEX round-trip mismatch for \(slot)")
        }
        try check(AnnotationPaletteCodec.parseHex("") == nil, "Empty HEX must be rejected")
        try check(AnnotationPaletteCodec.parseHex("12345") == nil, "5-char HEX must be rejected")
        try check(AnnotationPaletteCodec.parseHex("ZZZZZZ") == nil, "Non-hex chars must be rejected")
        try check(AnnotationPaletteCodec.parseHex("#1234567") == nil, "7-char HEX must be rejected")
        try check(AnnotationPaletteCodec.parseHex("#73fdff") != nil, "Lowercase #HEX must be accepted")
    }

    static func testFileSafetyFailClosed() throws {
        let fm = FileManager.default
        let baseDir = fm.temporaryDirectory.appendingPathComponent("vellum-safety-\(UUID().uuidString)")
        let allowedRoot = baseDir.appendingPathComponent("workspace")
        let outsideDir = baseDir.appendingPathComponent("outside")
        try fm.createDirectory(at: allowedRoot, withIntermediateDirectories: true)
        try fm.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: baseDir) }

        // 1. Path traversal `..`
        let traversalURL = URL(fileURLWithPath: allowedRoot.path + "/../outside/secret.pdf")
        do {
            _ = try VellumFileSafety.validatePDFURL(traversalURL, allowedRoot: allowedRoot)
            throw TestFailure(message: "Path traversal should have thrown")
        } catch let err as VellumFileError {
            try check(err == .pathTraversalDetected(traversalURL.path), "Unexpected error: \(err)")
        }

        // 2. Non-PDF extension
        let nonPDF = allowedRoot.appendingPathComponent("notes.txt")
        do {
            _ = try VellumFileSafety.validatePDFURL(nonPDF, allowedRoot: allowedRoot)
            throw TestFailure(message: "Non-PDF extension should have thrown")
        } catch let err as VellumFileError {
            try check(err == .unsupportedExtension("txt"), "Unexpected error: \(err)")
        }

        // 3. Symlink escape
        let outsidePDF = outsideDir.appendingPathComponent("escape.pdf")
        let validDoc = makeSyntheticPDF(pageCount: 1)
        guard let validData = validDoc.dataRepresentation() else {
            throw TestFailure(message: "Failed to serialize synthetic PDF")
        }
        try validData.write(to: outsidePDF)
        let symlinkURL = allowedRoot.appendingPathComponent("link.pdf")
        try fm.createSymbolicLink(at: symlinkURL, withDestinationURL: outsidePDF)
        do {
            _ = try VellumFileSafety.validatePDFURL(symlinkURL, allowedRoot: allowedRoot)
            throw TestFailure(message: "Symlink escape should have thrown")
        } catch let err as VellumFileError {
            try check(err == .symlinkEscapeDetected("link.pdf"), "Unexpected error: \(err)")
        }

        // 4. Atomic write refuses corrupt PDF bytes and preserves original byte-for-byte
        let targetPDF = allowedRoot.appendingPathComponent("paper.pdf")
        try VellumFileSafety.atomicWriteValidatedPDF(data: validData, to: targetPDF, allowedRoot: allowedRoot)
        let originalBytes = try Data(contentsOf: targetPDF)
        try check(originalBytes == validData, "Written bytes do not match valid PDF")

        let corruptBytes = Data("NOT A REAL PDF".utf8)
        do {
            try VellumFileSafety.atomicWriteValidatedPDF(data: corruptBytes, to: targetPDF, allowedRoot: allowedRoot)
            throw TestFailure(message: "Corrupt PDF bytes should have thrown")
        } catch let err as VellumFileError {
            try check(err == .invalidPDFData, "Unexpected error: \(err)")
        }
        let afterFailedWriteBytes = try Data(contentsOf: targetPDF)
        try check(afterFailedWriteBytes == originalBytes, "Original PDF was modified on failed write!")
    }

    static func testStructuralUndoAndSpeedupBenchmark() throws {
        let doc = makeSyntheticPDF(pageCount: 60)
        try check(doc.pageCount == 60, "Expected 60 synthetic pages")

        // Property: rotation round-trip identity
        let origRotations = (0..<doc.pageCount).map { doc.page(at: $0)!.rotation }
        let rotated = PageStructuralOps.rotatePages(at: [0, 5, 10, 59], by: 90, in: doc)
        try check(rotated == [0, 5, 10, 59], "Rotated indices mismatch")
        PageStructuralOps.rotatePages(at: rotated, by: -90, in: doc)
        let restoredRotations = (0..<doc.pageCount).map { doc.page(at: $0)!.rotation }
        try check(origRotations == restoredRotations, "Rotation undo did not restore exact state")

        // Property: insert + undo preserves exact page count
        let pagesToCopy = (0..<10).compactMap { doc.page(at: $0) }
        let clones = PageStructuralOps.clonePagesInMemory(pagesToCopy)
        let inserted = PageStructuralOps.insertPages(clones, into: doc, at: 10)
        try check(doc.pageCount == 70, "Expected 70 pages after paste")
        PageStructuralOps.undoInsertedPages(inserted, in: doc)
        try check(doc.pageCount == 60, "Expected 60 pages after structural undo")

        // Benchmark 1: Legacy Copy/Paste (dataRepresentation + PDFDocument(data:)) vs In-Memory Cloning
        let iterations = 20
        let t0 = CFAbsoluteTimeGetCurrent()
        for _ in 0..<iterations {
            let temp = PDFDocument()
            for p in pagesToCopy {
                if let c = p.copy() as? PDFPage { temp.insert(c, at: temp.pageCount) }
            }
            if let d = temp.dataRepresentation(), let re = PDFDocument(data: d) {
                var pasted: [PDFPage] = []
                for i in 0..<re.pageCount {
                    if let p = re.page(at: i)?.copy() as? PDFPage { pasted.append(p) }
                }
                try check(pasted.count == pagesToCopy.count, "Legacy paste count mismatch")
            }
        }
        let legacyCopyPasteMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0

        let t1 = CFAbsoluteTimeGetCurrent()
        for _ in 0..<iterations {
            let pasted = PageStructuralOps.clonePagesInMemory(pagesToCopy)
            try check(pasted.count == pagesToCopy.count, "New paste count mismatch")
        }
        let newCopyPasteMs = max(0.001, (CFAbsoluteTimeGetCurrent() - t1) * 1000.0)
        let copySpeedup = legacyCopyPasteMs / newCopyPasteMs

        // Benchmark 2: Legacy Full-PDF Undo Snapshot vs Structural Undo
        let t2 = CFAbsoluteTimeGetCurrent()
        for _ in 0..<iterations {
            let snap = doc.dataRepresentation()
            try check(snap != nil, "Legacy snapshot failed")
        }
        let legacyUndoMs = (CFAbsoluteTimeGetCurrent() - t2) * 1000.0

        let t3 = CFAbsoluteTimeGetCurrent()
        for _ in 0..<iterations {
            let idx = PageStructuralOps.rotatePages(at: [0, 1, 2], by: 90, in: doc)
            PageStructuralOps.rotatePages(at: idx, by: -90, in: doc)
        }
        let newUndoMs = max(0.001, (CFAbsoluteTimeGetCurrent() - t3) * 1000.0)
        let undoSpeedup = legacyUndoMs / newUndoMs

        print(String(format: "  [BENCHMARK] Copy/Paste (10 pages x %d): legacy=%.2fms, new=%.3fms, speedup=%.1fx", iterations, legacyCopyPasteMs, newCopyPasteMs, copySpeedup))
        print(String(format: "  [BENCHMARK] Undo Snapshot (60-page PDF x %d): legacy=%.2fms, new=%.3fms, speedup=%.1fx", iterations, legacyUndoMs, newUndoMs, undoSpeedup))

        try check(copySpeedup >= 10.0, "Copy/Paste speedup \(copySpeedup)x < 10x")
        try check(undoSpeedup >= 10.0, "Undo speedup \(undoSpeedup)x < 10x")
    }
}
