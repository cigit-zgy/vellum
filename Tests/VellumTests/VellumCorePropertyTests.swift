import AppKit
import CoreGraphics
import Foundation
import PDFKit
import XCTest
@testable import VellumCore

/// Deterministic SplitMix64 PRNG so property-based tests are 100% reproducible across runs.
private struct SeededRNG: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { self.state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

final class VellumCorePropertyTests: XCTestCase {

    // MARK: - 1. Venn-Union Line Geometry Invariants + Undo Invertibility + O(N log N) Benchmark

    func testMergeLineRectsPropertyInvariants() {
        var rng = SeededRNG(seed: 0x20261213_0001)
        for trial in 0..<200 {
            let lineCount = Int.random(in: 1...8, using: &rng)
            let rectCount = Int.random(in: 1...35, using: &rng)
            var input: [CGRect] = []
            for _ in 0..<rectCount {
                let lineIdx = Int.random(in: 0..<lineCount, using: &rng)
                let baseY = CGFloat(600 - lineIdx * 24)
                let jitterY = CGFloat.random(in: -0.8...0.8, using: &rng)
                let x = CGFloat.random(in: 40...460, using: &rng)
                let w = CGFloat.random(in: 4...90, using: &rng)
                input.append(CGRect(x: x, y: baseY + jitterY, width: w, height: 12))
            }

            let merged = AnnotationEngine.mergeLineRects(input)
            XCTAssertFalse(merged.isEmpty, "Trial \(trial): non-empty valid input must produce non-empty output")

            // Invariant 1: Idempotency — merge(merge(R)) == merge(R)
            let remerged = AnnotationEngine.mergeLineRects(merged)
            XCTAssertEqual(merged.count, remerged.count, "Trial \(trial): idempotency count mismatch")
            for (a, b) in zip(merged, remerged) {
                XCTAssertEqual(a.minX, b.minX, accuracy: 1e-4)
                XCTAssertEqual(a.maxX, b.maxX, accuracy: 1e-4)
                XCTAssertEqual(a.minY, b.minY, accuracy: 1e-4)
                XCTAssertEqual(a.maxY, b.maxY, accuracy: 1e-4)
            }

            // Invariant 2: Commutativity — merge(shuffle(R)) == merge(R)
            let shuffled = input.shuffled(using: &rng)
            let mergedShuffled = AnnotationEngine.mergeLineRects(shuffled)
            XCTAssertEqual(merged, mergedShuffled, "Trial \(trial): commutativity violated")

            // Invariant 3: Coverage Conservation — every input rect is covered by some output rect
            for r in input {
                let covered = merged.contains { m in
                    m.minX <= r.minX + 1e-4 && m.maxX >= r.maxX - 1e-4
                        && m.minY <= r.minY + 1e-4 && m.maxY >= r.maxY - 1e-4
                }
                XCTAssertTrue(covered, "Trial \(trial): input rect \(r) lost coverage in \(merged)")
            }

            // Invariant 4: Disjointness — no two output rects overlap or touch within tolerance
            for i in 0..<merged.count {
                for j in (i + 1)..<merged.count {
                    XCTAssertFalse(
                        AnnotationEngine.lineRectsOverlapOrTouch(merged[i], merged[j]),
                        "Trial \(trial): output rects \(merged[i]) and \(merged[j]) still overlap"
                    )
                }
            }

            // Invariant 5: Reading-Order Monotonicity
            for i in 0..<(merged.count - 1) {
                let a = merged[i], b = merged[i + 1]
                if abs(a.midY - b.midY) > 3.0 {
                    XCTAssertGreaterThan(a.midY, b.midY, "Trial \(trial): top-to-bottom order violated")
                } else {
                    XCTAssertLessThanOrEqual(a.minX, b.minX, "Trial \(trial): left-to-right order violated")
                }
            }
        }
    }

    func testRectangleTransitiveVennMergeAndUndoInvertibility() {
        guard let page = PDFPageOperations.makeBlankPage(matching: nil) else {
            XCTFail("Failed to create blank PDF page")
            return
        }
        let cyan = AnnotationColor.defaultPalette[0]
        let yellow = AnnotationColor.defaultPalette[1]

        // Two disjoint rectangles with distinct notes
        let m1 = AnnotationEngine.createOrMergeRectangle(
            on: page, rect: CGRect(x: 50, y: 100, width: 60, height: 40), color: cyan, highlightOpacity: 0.85
        )
        m1.added[0].contents = "Note A"
        let m2 = AnnotationEngine.createOrMergeRectangle(
            on: page, rect: CGRect(x: 150, y: 100, width: 60, height: 40), color: cyan, highlightOpacity: 0.85
        )
        m2.added[0].contents = "Note B"
        XCTAssertEqual(page.annotations.count, 2)

        // Bridge rect overlaps both -> transitive Venn-union collapses into 1 rect and combines notes
        let m3 = AnnotationEngine.createOrMergeRectangle(
            on: page, rect: CGRect(x: 100, y: 110, width: 60, height: 20), color: yellow, highlightOpacity: 0.85
        )
        XCTAssertEqual(page.annotations.count, 1)
        XCTAssertEqual(m3.removed.count, 2)
        XCTAssertEqual(m3.added.count, 1)
        XCTAssertEqual(m3.added[0].bounds, CGRect(x: 50, y: 100, width: 160, height: 40))
        XCTAssertEqual(m3.added[0].contents, "Note A\nNote B")

        // Algebraic Undo Invertibility: reverting m3 restores exact 2 prior annotations & notes
        m3.revert()
        XCTAssertEqual(page.annotations.count, 2)
        let notes = Set(page.annotations.compactMap(\.contents))
        XCTAssertEqual(notes, ["Note A", "Note B"])
    }

    func testMergeLineRectsSweepLinePerformance() {
        var rng = SeededRNG(seed: 0xBEEF)
        var rects: [CGRect] = []
        rects.reserveCapacity(5000)
        for i in 0..<5000 {
            let line = i % 200
            let x = CGFloat.random(in: 20...520, using: &rng)
            rects.append(CGRect(x: x, y: CGFloat(line * 20), width: CGFloat.random(in: 5...30, using: &rng), height: 11))
        }
        let start = CFAbsoluteTimeGetCurrent()
        let merged = AnnotationEngine.mergeLineRects(rects)
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        XCTAssertFalse(merged.isEmpty)
        XCTAssertLessThan(elapsedMs, 250.0, "O(N log N) sweep-line merge of 5,000 rects took \(elapsedMs)ms")
    }

    // MARK: - 2. Page Permutation & Drag-Reflow Invariants

    func testPageOrderMathBijectionAndConservation() {
        var rng = SeededRNG(seed: 0x20261213_0002)
        for trial in 0..<300 {
            let n = Int.random(in: 1...25, using: &rng)
            let k = Int.random(in: 1...n, using: &rng)
            let moving = Array((0..<n).shuffled(using: &rng).prefix(k))
            let validSorted = PageOrderMath.validSorted(moving, count: n)
            let slot = Int.random(in: -2...(n + 2), using: &rng)

            let order = PageOrderMath.previewOrder(pageCount: n, moving: moving, to: slot)

            // Invariant 1: Bijection of 0..<n
            XCTAssertEqual(order.count, n, "Trial \(trial)")
            XCTAssertEqual(Set(order), Set(0..<n), "Trial \(trial)")

            // Invariant 2: Relative order of moved pages preserved
            let positionsInOrder = validSorted.compactMap { order.firstIndex(of: $0) }
            XCTAssertEqual(positionsInOrder, positionsInOrder.sorted(), "Trial \(trial): moving relative order broken")

            // Invariant 3: moveChangesOrder exact equivalence
            XCTAssertEqual(
                PageOrderMath.moveChangesOrder(pageCount: n, selectedIndices: moving, to: slot),
                order != Array(0..<n),
                "Trial \(trial): moveChangesOrder mismatch"
            )

            // Invariant 4: Drop-at-end lands moving block at tail
            let tailOrder = PageOrderMath.previewOrder(pageCount: n, moving: validSorted, to: n)
            XCTAssertEqual(Array(tailOrder.suffix(validSorted.count)), validSorted, "Trial \(trial): drop-at-end failed")
        }
    }

    func testRealPDFDocumentReorderPreservesPages() {
        let doc = PDFDocument()
        for i in 0..<6 {
            guard let page = PDFPageOperations.makeBlankPage(matching: nil) else { return XCTFail() }
            page.rotation = (i % 4) * 90
            doc.insert(page, at: i)
        }
        let originalPages = (0..<6).compactMap { doc.page(at: $0) }
        let landed = PDFPageOperations.reorderPages(in: doc, selectedIndices: [1, 3], to: 6)
        XCTAssertEqual(doc.pageCount, 6)
        XCTAssertEqual(landed, [4, 5])
        XCTAssertTrue(doc.page(at: 4) === originalPages[1])
        XCTAssertTrue(doc.page(at: 5) === originalPages[3])
    }

    func testDragHitTestBoundsInvariant() {
        var frames: [Int: CGRect] = [:]
        for i in 0..<10 {
            frames[i] = CGRect(x: CGFloat((i % 3) * 180), y: CGFloat((i / 3) * 240), width: 160, height: 220)
        }
        for y in stride(from: CGFloat(-50), through: 1100, by: 45) {
            for x in stride(from: CGFloat(-50), through: 700, by: 60) {
                if let v = PageDragHitTest.verticalSlot(at: CGPoint(x: x, y: y), frames: frames, pageCount: 10) {
                    XCTAssert((0...10).contains(v.slot))
                }
                if let g = PageDragHitTest.gridSlot(at: CGPoint(x: x, y: y), frames: frames, pageCount: 10) {
                    XCTAssert((0...10).contains(g.slot))
                }
                if let h = TabDragReflow.horizontalSlot(atX: x, frames: frames, count: 10) {
                    XCTAssert((0...10).contains(h))
                }
            }
        }
    }

    // MARK: - 3. Customizable Palette & HotReloadPolicy SSOT Invariants

    func testDefaultPaletteOrderAndHexRoundTrip() {
        XCTAssertEqual(AnnotationColor.defaultPalette.map(\.hex), ["#73FDFF", "#FFFC79", "#04E472", "#FF8AD8"])
        XCTAssertEqual(HotReloadPolicy.autoReload, true)
        XCTAssertEqual(HotReloadPolicy.debounceSeconds, 0.15)
        XCTAssertEqual(HotReloadPolicy.editor, .auto)

        // Fail-closed malformed hex rejection
        for bad in ["", "#", "#12", "#12345", "#1234567", "#GGGGGG", "not-a-color", "#12 456"] {
            XCTAssertNil(AnnotationColor.normalizedHex(bad), "Expected nil for malformed hex '\(bad)'")
        }
        XCTAssertEqual(AnnotationColor.normalizedHex("0f8"), "#00FF88")

        // Property test: 200 random 24-bit RGB hex round-trips
        var rng = SeededRNG(seed: 0x20261213_0003)
        for _ in 0..<200 {
            let r = Int.random(in: 0...255, using: &rng)
            let g = Int.random(in: 0...255, using: &rng)
            let b = Int.random(in: 0...255, using: &rng)
            let hex = String(format: "#%02X%02X%02X", r, g, b)
            let swatch = AnnotationColor(hex: hex)
            XCTAssertEqual(AnnotationColor.hex(from: swatch.nsColor()), hex)
        }
    }

    @MainActor
    func testAppSettingsPaletteMutationInvariants() {
        let suiteName = "local.vellum.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        var rng = SeededRNG(seed: 0x20261213_0004)
        for step in 0..<200 {
            switch Int.random(in: 0...4, using: &rng) {
            case 0:
                let hex = String(format: "#%06X", Int.random(in: 0...0xFFFFFF, using: &rng))
                _ = settings.addPaletteColor(hex: hex)
            case 1:
                let victim = settings.annotationPalette.randomElement(using: &rng)!
                settings.removePaletteColor(id: victim.id)
            case 2:
                let target = settings.annotationPalette.randomElement(using: &rng)!
                let hex = String(format: "#%06X", Int.random(in: 0...0xFFFFFF, using: &rng))
                settings.updatePaletteColor(id: target.id, hex: hex)
            case 3:
                let target = settings.annotationPalette.randomElement(using: &rng)!
                settings.movePaletteColor(id: target.id, by: Bool.random(using: &rng) ? 1 : -1)
            default:
                settings.restoreDefaultAnnotationPalette()
            }

            // Invariant: 1 <= count <= maxPaletteSize & defaultAnnotationColorID always valid
            XCTAssert((1...AppSettings.maxPaletteSize).contains(settings.annotationPalette.count), "Step \(step)")
            XCTAssertTrue(
                settings.annotationPalette.contains { $0.id == settings.defaultAnnotationColorID },
                "Step \(step): defaultAnnotationColorID dangling"
            )
        }
    }

    // MARK: - 4. External PDF URL Normalization & Dock Window Routing State Machine

    func testExternalPDFURLNormalizationAndFileReferenceResolution() throws {
        // Fail-closed non-PDF and non-file rejection
        XCTAssertNil(ExternalPDFURL.normalize(URL(string: "https://example.com/a.pdf")!))
        XCTAssertNil(ExternalPDFURL.normalize(URL(fileURLWithPath: "/tmp/notes.txt")))
        XCTAssertNil(ExternalPDFURL.normalize(URL(fileURLWithPath: "/tmp/image.png")))

        // Real file-reference URL (`file:///.file/id=...`) regression test for macOS Dock Recent Items!
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("vellum-url-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let pdfFile = tmpDir.appendingPathComponent("Sample.PDF")
        try Data("%PDF-1.4\n%%EOF\n".utf8).write(to: pdfFile)
        let refURL = (pdfFile as NSURL).fileReferenceURL()!
        let normalized = ExternalPDFURL.normalize(refURL)
        XCTAssertNotNil(normalized, "File reference URL must resolve back to .pdf")
        XCTAssertEqual(normalized?.lastPathComponent, "Sample.PDF")

        // Symlink resolution preserves canonical path equivalence
        let symlink = tmpDir.appendingPathComponent("link.pdf")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: pdfFile)
        XCTAssertEqual(ExternalPDFURL.canonicalPath(of: symlink), ExternalPDFURL.canonicalPath(of: pdfFile))
    }

    func testWindowRoutePlannerTruthTable() {
        // Missing file ALWAYS fail-closed regardless of window state
        for already in [false, true] {
            for active in [false, true] {
                for spawn in [false, true] {
                    XCTAssertEqual(
                        WindowRoutePlanner.decideOpen(fileExists: false, alreadyOpen: already, hasActiveWindow: active, canSpawnWindow: spawn),
                        .missingFile
                    )
                }
            }
        }
        // Existing file already open -> focus existing tab
        XCTAssertEqual(
            WindowRoutePlanner.decideOpen(fileExists: true, alreadyOpen: true, hasActiveWindow: true, canSpawnWindow: true),
            .focusExisting
        )
        // Warm launch (window open, new file) -> open as new tab in current window
        XCTAssertEqual(
            WindowRoutePlanner.decideOpen(fileExists: true, alreadyOpen: false, hasActiveWindow: true, canSpawnWindow: true),
            .openInCurrentWindow
        )
        // Cold launch (no window open, opener bound) -> spawn new window
        XCTAssertEqual(
            WindowRoutePlanner.decideOpen(fileExists: true, alreadyOpen: false, hasActiveWindow: false, canSpawnWindow: true),
            .openNewWindow
        )
        // Cold launch before opener bound -> defer cleanly
        XCTAssertEqual(
            WindowRoutePlanner.decideOpen(fileExists: true, alreadyOpen: false, hasActiveWindow: false, canSpawnWindow: false),
            .deferUntilReady
        )

        // Stray restored blank window dismissal invariant (cold launch regression)
        XCTAssertTrue(WindowRoutePlanner.shouldDismissStrayRestoredWindow(
            hasRequestID: false, hasDocument: false, hasPendingURLs: false, hasOtherWindowOrPendingDocumentRequest: true
        ))
        // Explicit Cmd+N (`hasRequestID == true`) must NEVER be dismissed
        XCTAssertFalse(WindowRoutePlanner.shouldDismissStrayRestoredWindow(
            hasRequestID: true, hasDocument: false, hasPendingURLs: false, hasOtherWindowOrPendingDocumentRequest: true
        ))
        // Normal single blank launch (`hasOtherWindow == false`) must NEVER be dismissed
        XCTAssertFalse(WindowRoutePlanner.shouldDismissStrayRestoredWindow(
            hasRequestID: false, hasDocument: false, hasPendingURLs: false, hasOtherWindowOrPendingDocumentRequest: false
        ))
    }

    // MARK: - 5. Exact Search, PDF Completeness, SyncTeX & Atomic Stores

    func testExactSearchBoundaryMatcher() {
        let text = "the cat and catalog and bobcat and cat_1"
        let ns = text as NSString
        func check(_ word: String, at pos: Int) -> Bool {
            let r = NSRange(location: pos, length: (word as NSString).length)
            return ExactSearchMatcher.matchesExactBoundaries(
                leadingText: text, leadingRange: r, trailingText: text, trailingRange: r, query: word
            )
        }
        XCTAssertTrue(check("cat", at: ns.range(of: "the cat").location + 4))
        XCTAssertFalse(check("cat", at: ns.range(of: "catalog").location))
        XCTAssertFalse(check("cat", at: ns.range(of: "bobcat").location + 3))
        XCTAssertFalse(check("cat", at: ns.range(of: "cat_1").location))

        let cjk = "生物脱氮动力学仿真"
        let cjkRange = NSRange(location: 2, length: 2)
        XCTAssertTrue(ExactSearchMatcher.matchesExactBoundaries(
            leadingText: cjk, leadingRange: cjkRange, trailingText: cjk, trailingRange: cjkRange, query: "脱氮"
        ))
    }

    func testPDFFileWatcherCompletenessFailClosed() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("vellum-pdf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // Missing file
        XCTAssertFalse(PDFFileWatcher.isCompletePDF(at: tmpDir.appendingPathComponent("missing.pdf")))

        // Truncated header without %%EOF
        let truncated = tmpDir.appendingPathComponent("truncated.pdf")
        try Data("%PDF-1.7\n1 0 obj\n<<>>\nendobj\n".utf8).write(to: truncated)
        XCTAssertFalse(PDFFileWatcher.isCompletePDF(at: truncated))

        // Corrupt body with fake %%EOF (caught by CGPDFDocument check!)
        let corrupt = tmpDir.appendingPathComponent("corrupt.pdf")
        try Data(("%PDF-1.7\n" + String(repeating: "X", count: 120) + "\n%%EOF\n").utf8).write(to: corrupt)
        XCTAssertFalse(PDFFileWatcher.isCompletePDF(at: corrupt))

        // Real valid generated PDF passes
        let valid = tmpDir.appendingPathComponent("valid.pdf")
        let doc = PDFDocument()
        doc.insert(PDFPageOperations.makeBlankPage(matching: nil)!, at: 0)
        XCTAssertTrue(doc.write(to: valid))
        XCTAssertTrue(PDFFileWatcher.isCompletePDF(at: valid))
    }

    func testSyncTeXOutputParser() {
        let base = URL(fileURLWithPath: "/Users/test/paper/out")
        let rel = """
        SyncTeX result begin
        Output:/Users/test/paper/out/main.pdf
        Input:../chapters/intro.tex
        Line:42
        Column:7
        SyncTeX result end
        """
        let parsed = SyncTeXService.parseOutput(rel, relativeTo: base)
        XCTAssertEqual(parsed, SyncTeXLocation(file: "/Users/test/paper/chapters/intro.tex", line: 42, column: 7))

        // Malformed output fails closed
        XCTAssertNil(SyncTeXService.parseOutput("Output:foo.pdf\nLine:0\n", relativeTo: base))
        XCTAssertNil(SyncTeXService.parseOutput("Input:\nLine:10\n", relativeTo: base))
    }

    @MainActor
    func testAtomicJSONStoreAndBookmarkInvariants() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("vellum-store-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let storeFile = tmpDir.appendingPathComponent("bookmarks.json")
        let store = BookmarkStore(fileURL: storeFile)
        let pdf = tmpDir.appendingPathComponent("paper.pdf")
        try Data("x".utf8).write(to: pdf)

        // Reject negative page index & duplicate page
        XCTAssertNil(store.add(for: pdf, pageIndex: -1))
        let b5 = store.add(for: pdf, pageIndex: 5, title: "Results")
        XCTAssertNotNil(b5)
        XCTAssertNil(store.add(for: pdf, pageIndex: 5, title: "Duplicate"))
        let b1 = store.add(for: pdf, pageIndex: 1, title: "Intro")
        XCTAssertNotNil(b1)

        // Sorted by pageIndex invariant
        XCTAssertEqual(store.bookmarks(for: pdf).map(\.pageIndex), [1, 5])
        store.saveNow()

        // Reload from disk verifies atomic persistence round-trip
        let reloaded = BookmarkStore(fileURL: storeFile)
        XCTAssertEqual(reloaded.bookmarks(for: pdf).map(\.pageIndex), [1, 5])
        XCTAssertEqual(reloaded.bookmarks(for: pdf).first?.displayTitle(defaultLabel: "Page 2"), "Intro")

        // Bounded eviction invariant on AtomicJSONDocumentStore
        let boundedFile = tmpDir.appendingPathComponent("bounded.json")
        let bounded = AtomicJSONDocumentStore<SavedPosition>(
            fileURL: boundedFile, maxEntries: 5, debounceInterval: 0, recencyDate: \.updatedAt
        )
        for i in 0..<12 {
            let u = tmpDir.appendingPathComponent("doc-\(i).pdf")
            bounded.set(
                SavedPosition(pageIndex: i, pointX: 0, pointY: 0, scaleFactor: 1, autoScales: true, displayModeRaw: 1,
                              updatedAt: Date(timeIntervalSince1970: TimeInterval(1000 + i))),
                for: u,
                immediate: true
            )
        }
        XCTAssertEqual(bounded.count, 5)
        XCTAssertNotNil(bounded.value(for: tmpDir.appendingPathComponent("doc-11.pdf")))
        XCTAssertNil(bounded.value(for: tmpDir.appendingPathComponent("doc-0.pdf")))
    }
}
