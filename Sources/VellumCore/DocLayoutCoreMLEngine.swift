import Accelerate
import CoreGraphics
import CoreML
import CoreVideo
import Foundation
import PDFKit

/// Unified Apple Neural Engine / GPU CoreML + MinerU (`magic-pdf`) Vector-Snap document layout engine.
/// Combines `DocLayout-YOLO (DocStructBench, 1024×1024)` region proposals with `CGPDFScanner` vector
/// primitives, column-pure `PDFSelection` spans, `1024×1024` grayscale ink-band equation segmentation,
/// and an $O(1)$ document-wide formal anchor router.
public final class DocLayoutCoreMLEngine: @unchecked Sendable {
    public static let shared = DocLayoutCoreMLEngine()

    public enum RegionClass: Int, Sendable, CaseIterable {
        case title = 0
        case plainText = 1
        case abandon = 2
        case figure = 3
        case figureCaption = 4
        case table = 5
        case tableCaption = 6
        case tableFootnote = 7
        case isolateFormula = 8
        case formulaCaption = 9

        var minConfidence: Float {
            switch self {
            case .plainText, .title: return 0.24
            case .figure, .table: return 0.22
            case .figureCaption, .tableCaption, .abandon: return 0.17
            case .tableFootnote, .isolateFormula, .formulaCaption: return 0.16
            }
        }

        var isCaptionLike: Bool {
            switch self {
            case .figureCaption, .tableCaption, .tableFootnote, .formulaCaption: return true
            default: return false
            }
        }
    }

    public struct DetectedBox: Sendable, Equatable {
        public let regionClass: RegionClass
        public let confidence: Float
        public let rect: CGRect
        public let extractedText: String

        public init(regionClass: RegionClass, confidence: Float, rect: CGRect, extractedText: String = "") {
            self.regionClass = regionClass
            self.confidence = confidence
            self.rect = rect
            self.extractedText = extractedText
        }
    }

    public struct SemanticUnit: Sendable, Equatable {
        public let kind: HoverPeekTargetKind
        public let numberToken: String?
        public let unionRect: CGRect
        public let primaryRect: CGRect
        public let captionRect: CGRect?
        public let confidence: Float
        public let displayRotationDegrees: Int
    }

    public struct PageLayoutIndex: Sendable {
        public let pageBounds: CGRect
        public let rawPageBounds: CGRect
        public let pageRotation: Int
        public let boxes: [DetectedBox]
        public let semanticUnits: [SemanticUnit]
        public let inferenceMilliseconds: Double
    }

    private struct PDFTextLine {
        let text: String
        let rect: CGRect
        let rawRect: CGRect
    }

    private struct InkBand {
        var topRow: Int
        var botRow: Int
        var minCol: Int
        var maxCol: Int
        var totalInk: Int
    }

    private struct LetterboxGrayscale {
        let pixels: [UInt8]
        let uprightSize: CGSize
        let scale: CGFloat
        let padX: CGFloat
        let padY: CGFloat

        @inline(__always) func uprightXToCol(_ ux: CGFloat) -> Int {
            max(0, min(1023, Int((padX + ux * scale).rounded(.down))))
        }
        @inline(__always) func colToUprightX(_ col: Int) -> CGFloat {
            (CGFloat(col) - padX) / scale
        }
        @inline(__always) func uprightYToRow(_ uy: CGFloat) -> Int {
            max(0, min(1023, Int((padY + (uprightSize.height - uy) * scale).rounded(.down))))
        }
        @inline(__always) func rowTopToUprightY(_ row: Int) -> CGFloat {
            uprightSize.height - (CGFloat(row) - padY) / scale
        }
        @inline(__always) func rowBottomToUprightY(_ row: Int) -> CGFloat {
            uprightSize.height - (CGFloat(row + 1) - padY) / scale
        }
    }

    private final class InflightLock {
        let lock = NSLock()
        var waiters: Int = 0
    }

    private struct DocumentAnchorIndex {
        let pageCount: Int
        let formalPagesByKey: [String: [Int]]
    }

    private static let inputDimension: Int = 1024
    private static let inputSize: CGFloat = 1024.0
    public static var floatBreathingMarginPts: CGFloat { HoverPeekConfig.shared.floatBreathingMarginPts }
    public static var equationBreathingMarginPts: CGFloat { HoverPeekConfig.shared.equationBreathingMarginPts }

    private let modelLock = NSLock()
    private var loadedModel: MLModel?
    private var didAttemptLoad = false

    private let cacheLock = NSLock()
    private var pageCache: [String: PageLayoutIndex] = [:]
    private var pageOrder: [String] = []
    private var pageComputeLocks: [String: InflightLock] = [:]
    private var docAnchorCache: [ObjectIdentifier: DocumentAnchorIndex] = [:]
    private var docAnchorOrder: [ObjectIdentifier] = []

    private init() {}

    public var isAvailable: Bool { resolveModel() != nil }

    // MARK: - Fail-Closed Atomic Model Discovery & Loading

    public static func locateBundledModelURL() -> URL? {
        let fm = FileManager.default
        func isValidCompiledModel(_ url: URL) -> Bool {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { return false }
            return fm.fileExists(atPath: url.appendingPathComponent("metadata.json").path)
                || fm.fileExists(atPath: url.appendingPathComponent("coremldata.bin").path)
                || fm.fileExists(atPath: url.appendingPathComponent("model.mil").path)
        }

        if let bundled = Bundle.main.url(forResource: "DocLayoutYOLO", withExtension: "mlmodelc"),
           isValidCompiledModel(bundled) { return bundled }

        let bundleResource = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/DocLayoutYOLO.mlmodelc")
        if isValidCompiledModel(bundleResource) { return bundleResource }

        func resolveFromRepoRoot(_ root: URL) -> URL? {
            for rel in ["assets/DocLayoutYOLO.mlmodelc", "tmp/DocLayoutYOLO.mlmodelc", "Resources/DocLayoutYOLO.mlmodelc"] {
                let candidate = root.appendingPathComponent(rel)
                if isValidCompiledModel(candidate) { return candidate }
            }
            let archive = root.appendingPathComponent("assets/DocLayoutYOLO.mlmodelc.tar.gz")
            guard fm.fileExists(atPath: archive.path) else { return nil }

            let tmpRoot = root.appendingPathComponent("tmp")
            let targetModel = tmpRoot.appendingPathComponent("DocLayoutYOLO.mlmodelc")
            if isValidCompiledModel(targetModel) { return targetModel }

            let stageDir = tmpRoot.appendingPathComponent(".DocLayoutYOLO.staging.\(UUID().uuidString)")
            defer { try? fm.removeItem(at: stageDir) }
            guard (try? fm.createDirectory(at: stageDir, withIntermediateDirectories: true)) != nil else { return nil }

            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            proc.arguments = ["-xzf", archive.path, "-C", stageDir.path]
            guard (try? proc.run()) != nil else { return nil }
            proc.waitUntilExit()

            let stagedModel = stageDir.appendingPathComponent("DocLayoutYOLO.mlmodelc")
            guard proc.terminationStatus == 0, isValidCompiledModel(stagedModel) else { return nil }
            if isValidCompiledModel(targetModel) { return targetModel }
            try? fm.removeItem(at: targetModel)
            if (try? fm.moveItem(at: stagedModel, to: targetModel)) != nil, isValidCompiledModel(targetModel) {
                return targetModel
            }
            return isValidCompiledModel(targetModel) ? targetModel : nil
        }

        if let execURL = Bundle.main.executableURL ?? CommandLine.arguments.first.map({ URL(fileURLWithPath: $0) }) {
            var dir = execURL.standardizedFileURL.deletingLastPathComponent()
            for _ in 0..<7 {
                if let hit = resolveFromRepoRoot(dir) { return hit }
                let parent = dir.deletingLastPathComponent()
                if parent.path == dir.path { break }
                dir = parent
            }
        }
        return resolveFromRepoRoot(URL(fileURLWithPath: fm.currentDirectoryPath))
    }

    private func resolveModel() -> MLModel? {
        modelLock.lock()
        defer { modelLock.unlock() }
        if didAttemptLoad { return loadedModel }
        didAttemptLoad = true
        guard let url = Self.locateBundledModelURL() else { return nil }

        let unitsOrder: [MLComputeUnits] = {
            switch HoverPeekConfig.shared.computeUnitsPolicy {
            case .cpuOnly: return [.cpuOnly]
            case .cpuAndGPU: return [.cpuAndGPU, .cpuOnly]
            case .all: return [.all, .cpuAndGPU]
            case .auto:
                let isAppBundle = Bundle.main.bundleURL.pathExtension == "app"
                let isSandboxed = ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
                return (isAppBundle && !isSandboxed) ? [.all, .cpuAndGPU] : [.cpuAndGPU, .cpuOnly]
            }
        }()

        for units in unitsOrder {
            let cfg = MLModelConfiguration()
            cfg.computeUnits = units
            if let model = try? MLModel(contentsOf: url, configuration: cfg) {
                loadedModel = model
                return model
            }
        }
        return nil
    }

    public func warmupModel() { _ = resolveModel() }

    // MARK: - Ref-Counted Single-Flight Cache & LRU Management

    private func cacheKey(for page: PDFPage) -> String {
        let pagePtr = Int(bitPattern: Unmanaged.passUnretained(page).toOpaque())
        let box = page.bounds(for: .cropBox)
        let rot = UprightPageSpace.normalizeRotation(page.rotation)
        let geomSig = "\(Int(box.minX.rounded())):\(Int(box.minY.rounded())):\(Int(box.width.rounded()))x\(Int(box.height.rounded()))#\(page.numberOfCharacters)#\(rot)"
        if let doc = page.document {
            let idx = doc.index(for: page)
            let docPtr = Int(bitPattern: Unmanaged.passUnretained(doc).toOpaque())
            let prefix = doc.documentURL?.path ?? "mem"
            return "\(prefix)#\(docPtr)#\(pagePtr)#\(idx)#\(geomSig)"
        }
        return "page_\(pagePtr)#\(geomSig)"
    }

    public func cachedLayout(for page: PDFPage) -> PageLayoutIndex? {
        let key = cacheKey(for: page)
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard let hit = pageCache[key] else { return nil }
        if pageOrder.last != key, let pos = pageOrder.firstIndex(of: key) {
            pageOrder.remove(at: pos)
            pageOrder.append(key)
        }
        return hit
    }

    public func invalidateCache(for documentURL: URL? = nil) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        docAnchorCache.removeAll()
        docAnchorOrder.removeAll()
        if let url = documentURL {
            let prefix = "\(url.path)#"
            pageCache = pageCache.filter { !$0.key.hasPrefix(prefix) }
            pageOrder.removeAll { $0.hasPrefix(prefix) }
        } else {
            pageCache.removeAll()
            pageOrder.removeAll()
        }
    }

    static func isBibliographicReferenceTarget(on page: PDFPage, eqNumber: String?) -> Bool {
        guard let num = eqNumber?.trimmingCharacters(in: .whitespacesAndNewlines), !num.isEmpty,
              let raw = page.string, !raw.isEmpty else { return false }
        var hasHeading = false, hasRefLine = false
        for sub in raw.split(whereSeparator: \.isNewline) {
            let line = sub.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            if let eqTok = AcademicLayoutGrammar.extractEquationNumber(from: line),
               eqTok.caseInsensitiveCompare(num) == .orderedSame { return false }
            if AcademicLayoutGrammar.matches(AcademicLayoutGrammar.referencesHeadingRegex, in: line) {
                hasHeading = true
            }
            if !hasRefLine && AcademicLayoutGrammar.matches(AcademicLayoutGrammar.numberedRefLineRegex, in: line),
               line.hasPrefix("[\(num)]") || line.hasPrefix("(\(num))") || line.hasPrefix("\(num).") {
                hasRefLine = true
            }
        }
        return hasHeading || hasRefLine
    }

    // MARK: - MinerU CGPDFScanner Vector Path & XObject Stream Extractor

    private final class VectorStreamCollector {
        let space: UprightPageSpace
        var ctmStack: [CGAffineTransform] = [.identity]
        var currentPath = CGMutablePath()
        var hasOpenSubpath = false
        var xObjectRects: [CGRect] = []
        var vectorBoxes: [CGRect] = []
        var xObjectResources: CGPDFDictionaryRef?

        init(space: UprightPageSpace, xObjectResources: CGPDFDictionaryRef?) {
            self.space = space
            self.xObjectResources = xObjectResources
        }

        var ctm: CGAffineTransform {
            get { ctmStack.last ?? .identity }
            set { if ctmStack.isEmpty { ctmStack = [newValue] } else { ctmStack[ctmStack.count - 1] = newValue } }
        }

        func recordRawBox(_ rawBox: CGRect, isXObject: Bool) {
            guard rawBox.minX.isFinite, rawBox.minY.isFinite, rawBox.width.isFinite, rawBox.height.isFinite,
                  rawBox.width >= 0.4 || rawBox.height >= 0.4 else { return }
            let clippedRaw = rawBox.insetBy(dx: -0.4, dy: -0.4).intersection(space.rawBounds)
            guard !clippedRaw.isNull, clippedRaw.width >= 0.5, clippedRaw.height >= 0.5,
                  clippedRaw.width < space.rawBounds.width * 0.93 || clippedRaw.height < space.rawBounds.height * 0.93 else { return }
            let up = space.toUpright(clippedRaw).intersection(space.uprightBounds)
            guard !up.isNull, up.width >= 0.5, up.height >= 0.5 else { return }
            if isXObject { xObjectRects.append(up) } else { vectorBoxes.append(up) }
        }

        func flushPath(painted: Bool) {
            if painted && hasOpenSubpath && !currentPath.isEmpty {
                recordRawBox(currentPath.boundingBoxOfPath, isXObject: false)
            }
            currentPath = CGMutablePath()
            hasOpenSubpath = false
        }
    }

    nonisolated(unsafe) private static let pdfOperatorTable: CGPDFOperatorTableRef = {
        let tbl = CGPDFOperatorTableCreate()!
        @inline(__always) func popReal(_ s: CGPDFScannerRef) -> CGFloat? {
            var v: CGPDFReal = 0
            return CGPDFScannerPopNumber(s, &v) ? CGFloat(v) : nil
        }
        @inline(__always) func colOf(_ info: UnsafeMutableRawPointer?) -> VectorStreamCollector? {
            info.map { Unmanaged<VectorStreamCollector>.fromOpaque($0).takeUnretainedValue() }
        }
        CGPDFOperatorTableSetCallback(tbl, "q") { _, info in if let c = colOf(info) { c.ctmStack.append(c.ctm) } }
        CGPDFOperatorTableSetCallback(tbl, "Q") { _, info in if let c = colOf(info), c.ctmStack.count > 1 { c.ctmStack.removeLast() } }
        CGPDFOperatorTableSetCallback(tbl, "cm") { s, info in
            if let c = colOf(info), let f = popReal(s), let e = popReal(s), let d = popReal(s),
               let cc = popReal(s), let b = popReal(s), let a = popReal(s) {
                c.ctm = CGAffineTransform(a: a, b: b, c: cc, d: d, tx: e, ty: f).concatenating(c.ctm)
            }
        }
        CGPDFOperatorTableSetCallback(tbl, "m") { s, info in
            if let c = colOf(info), let y = popReal(s), let x = popReal(s) {
                c.currentPath.move(to: CGPoint(x: x, y: y), transform: c.ctm); c.hasOpenSubpath = true
            }
        }
        CGPDFOperatorTableSetCallback(tbl, "l") { s, info in
            if let c = colOf(info), let y = popReal(s), let x = popReal(s) {
                if !c.hasOpenSubpath { c.currentPath.move(to: CGPoint(x: x, y: y), transform: c.ctm); c.hasOpenSubpath = true }
                else { c.currentPath.addLine(to: CGPoint(x: x, y: y), transform: c.ctm) }
            }
        }
        CGPDFOperatorTableSetCallback(tbl, "c") { s, info in
            if let c = colOf(info), c.hasOpenSubpath, let y3 = popReal(s), let x3 = popReal(s),
               let y2 = popReal(s), let x2 = popReal(s), let y1 = popReal(s), let x1 = popReal(s) {
                c.currentPath.addCurve(to: CGPoint(x: x3, y: y3), control1: CGPoint(x: x1, y: y1), control2: CGPoint(x: x2, y: y2), transform: c.ctm)
            }
        }
        CGPDFOperatorTableSetCallback(tbl, "re") { s, info in
            if let c = colOf(info), let h = popReal(s), let w = popReal(s), let y = popReal(s), let x = popReal(s) {
                c.currentPath.addRect(CGRect(x: x, y: y, width: w, height: h), transform: c.ctm); c.hasOpenSubpath = true
            }
        }
        for op in ["S", "s", "f", "F", "f*", "B", "B*", "b", "b*"] {
            CGPDFOperatorTableSetCallback(tbl, op) { _, info in colOf(info)?.flushPath(painted: true) }
        }
        CGPDFOperatorTableSetCallback(tbl, "n") { _, info in colOf(info)?.flushPath(painted: false) }
        CGPDFOperatorTableSetCallback(tbl, "Do") { s, info in
            guard let info else { return }
            var namePtr: UnsafePointer<CChar>?
            guard CGPDFScannerPopName(s, &namePtr), let namePtr else { return }
            let col = Unmanaged<VectorStreamCollector>.fromOpaque(info).takeUnretainedValue()
            guard let xObjs = col.xObjectResources else { return }
            var streamRef: CGPDFStreamRef?
            guard CGPDFDictionaryGetStream(xObjs, namePtr, &streamRef), let streamRef,
                  let dict = CGPDFStreamGetDictionary(streamRef) else { return }
            var subtypePtr: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(dict, "Subtype", &subtypePtr), let subtypePtr else { return }
            let subtype = String(cString: subtypePtr)
            if subtype == "Image" {
                col.recordRawBox(CGRect(x: 0, y: 0, width: 1, height: 1).applying(col.ctm), isXObject: true)
            } else if subtype == "Form" {
                var bboxArr: CGPDFArrayRef?
                if CGPDFDictionaryGetArray(dict, "BBox", &bboxArr), let bboxArr, CGPDFArrayGetCount(bboxArr) == 4 {
                    var x0: CGPDFReal = 0, y0: CGPDFReal = 0, x1: CGPDFReal = 0, y1: CGPDFReal = 0
                    if CGPDFArrayGetNumber(bboxArr, 0, &x0), CGPDFArrayGetNumber(bboxArr, 1, &y0),
                       CGPDFArrayGetNumber(bboxArr, 2, &x1), CGPDFArrayGetNumber(bboxArr, 3, &y1) {
                        let transformed = CGRect(x: min(x0, x1), y: min(y0, y1), width: abs(x1 - x0), height: abs(y1 - y0)).applying(col.ctm)
                        if transformed.width < col.space.rawBounds.width * 0.90 || transformed.height < col.space.rawBounds.height * 0.90 {
                            col.recordRawBox(transformed, isXObject: true)
                        }
                    }
                }
            }
        }
        return tbl
    }()

    private func extractPDFStreamPrimitives(
        from page: PDFPage,
        space: UprightPageSpace,
        hardExclusions: [CGRect]
    ) -> (xObjects: [CGRect], vectorPaths: [CGRect]) {
        guard let cgPage = page.pageRef else { return ([], []) }
        var xObjectDict: CGPDFDictionaryRef?
        if let pageDict = cgPage.dictionary {
            var resDict: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(pageDict, "Resources", &resDict), let resDict {
                _ = CGPDFDictionaryGetDictionary(resDict, "XObject", &xObjectDict)
            }
        }
        let collector = VectorStreamCollector(space: space, xObjectResources: xObjectDict)
        let contentStream = CGPDFContentStreamCreateWithPage(cgPage)
        defer { CGPDFContentStreamRelease(contentStream) }
        let scanner = CGPDFScannerCreate(contentStream, Self.pdfOperatorTable, Unmanaged.passUnretained(collector).toOpaque())
        defer { CGPDFScannerRelease(scanner) }
        _ = CGPDFScannerScan(scanner)

        let upBounds = space.uprightBounds
        let cleanXObjs = collector.xObjectRects.filter {
            $0.width >= 8.0 && $0.height >= 8.0 && !Self.overlapsAny($0, zones: hardExclusions, minRatio: 0.25)
        }
        let cleanVectors = collector.vectorBoxes.filter {
            ($0.width >= 2.0 || $0.height >= 2.0) && $0.width <= upBounds.width * 0.94
                && $0.height <= upBounds.height * 0.90 && !Self.overlapsAny($0, zones: hardExclusions, minRatio: 0.25)
        }
        return (cleanXObjs, cleanVectors)
    }

    // MARK: - Main Page Layout Indexing

    public func layoutIndex(for page: PDFPage, allowDetachedVectorFallback: Bool = false) -> PageLayoutIndex? {
        if page.document == nil {
            guard allowDetachedVectorFallback && page.numberOfCharacters > 0 else { return nil }
        }
        if let hit = cachedLayout(for: page) { return hit }
        let model = resolveModel()
        if model == nil && page.numberOfCharacters == 0 { return nil }

        let key = cacheKey(for: page)
        let inflight: InflightLock = {
            cacheLock.lock()
            defer { cacheLock.unlock() }
            if let existing = pageComputeLocks[key] {
                existing.waiters += 1
                return existing
            }
            let created = InflightLock()
            created.waiters = 1
            pageComputeLocks[key] = created
            return created
        }()

        inflight.lock.lock()
        defer {
            inflight.lock.unlock()
            cacheLock.lock()
            inflight.waiters -= 1
            if inflight.waiters <= 0 { pageComputeLocks.removeValue(forKey: key) }
            cacheLock.unlock()
        }

        if let hit = cachedLayout(for: page) { return hit }

        let t0 = CFAbsoluteTimeGetCurrent()
        let space = UprightPageSpace(page: page)
        let upBounds = space.uprightBounds
        guard upBounds.width > 30, upBounds.height > 30 else { return nil }

        let scale = min(Self.inputSize / upBounds.width, Self.inputSize / upBounds.height)
        let padX = (Self.inputSize - upBounds.width * scale) * 0.5
        let padY = (Self.inputSize - upBounds.height * scale) * 0.5

        let computed: ([DetectedBox], [SemanticUnit])? = autoreleasepool {
            guard let (pixelBuffer, grayMap) = renderLetterboxedPixelBufferAndGray(
                page: page, upSize: upBounds.size, scale: scale, padX: padX, padY: padY
            ) else { return nil }

            let rawBoxes: [DetectedBox] = {
                guard let model else { return [] }
                let out: MLFeatureProvider? = {
                    modelLock.lock()
                    defer { modelLock.unlock() }
                    guard let provider = try? MLDictionaryFeatureProvider(
                        dictionary: ["image": MLFeatureValue(pixelBuffer: pixelBuffer)]
                    ) else { return nil }
                    return try? model.prediction(from: provider)
                }()
                guard let multiArray = out?.featureValue(for: "predictions")?.multiArrayValue else { return [] }
                return decodePredictions(multiArray: multiArray, upBounds: upBounds, scale: scale, padX: padX, padY: padY)
            }()

            let allLines = extractPDFTextLines(from: page, space: space, gray: grayMap)
            let hardExclusions = buildHardNoiseExclusions(boxes: rawBoxes, lines: allLines, space: space)
            let cleanLines = allLines.filter { !Self.overlapsAny($0.rect, zones: hardExclusions, minRatio: 0.25) }

            let textAttached = attachPDFText(to: rawBoxes, page: page, space: space, cleanLines: cleanLines, hardExclusions: hardExclusions)
            let enrichedBoxes = synthesizeMissingVectorCaptions(existingBoxes: textAttached, cleanLines: cleanLines, upBounds: upBounds)
            let streamPrims = extractPDFStreamPrimitives(from: page, space: space, hardExclusions: hardExclusions)
            let units = assembleSemanticUnits(
                boxes: enrichedBoxes, cleanLines: cleanLines, allLines: allLines,
                hardExclusions: hardExclusions, xObjectRects: streamPrims.xObjects,
                vectorPathRects: streamPrims.vectorPaths, gray: grayMap, space: space
            )
            return (enrichedBoxes, units)
        }

        guard let (enrichedBoxes, units) = computed else { return nil }
        let index = PageLayoutIndex(
            pageBounds: upBounds,
            rawPageBounds: space.rawBounds,
            pageRotation: space.rotation,
            boxes: enrichedBoxes,
            semanticUnits: units,
            inferenceMilliseconds: (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        )

        let maxPages = HoverPeekConfig.shared.maxCachedPages
        cacheLock.lock()
        if let pos = pageOrder.firstIndex(of: key) { pageOrder.remove(at: pos) }
        pageOrder.append(key)
        pageCache[key] = index
        while pageOrder.count > maxPages {
            pageCache.removeValue(forKey: pageOrder.removeFirst())
        }
        cacheLock.unlock()
        return index
    }

    // MARK: - 1. Upright Letterbox Rendering + SIMD BGRA -> Grayscale

    private func renderLetterboxedPixelBufferAndGray(
        page: PDFPage,
        upSize: CGSize,
        scale: CGFloat,
        padX: CGFloat,
        padY: CGFloat
    ) -> (CVPixelBuffer, LetterboxGrayscale)? {
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ]
        var pbOut: CVPixelBuffer?
        var status = CVPixelBufferCreate(kCFAllocatorDefault, Self.inputDimension, Self.inputDimension, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pbOut)
        if status != kCVReturnSuccess || pbOut == nil {
            status = CVPixelBufferCreate(kCFAllocatorDefault, Self.inputDimension, Self.inputDimension, kCVPixelFormatType_32BGRA, nil, &pbOut)
        }
        guard status == kCVReturnSuccess, let pb = pbOut else { return nil }

        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }

        guard let baseAddr = CVPixelBufferGetBaseAddress(pb) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pb)
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(
            data: baseAddr, width: Self.inputDimension, height: Self.inputDimension,
            bitsPerComponent: 8, bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmapInfo
        ) else { return nil }

        let grayFill: CGFloat = 114.0 / 255.0
        ctx.setFillColor(red: grayFill, green: grayFill, blue: grayFill, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: Self.inputSize, height: Self.inputSize))
        ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        ctx.fill(CGRect(x: padX, y: padY, width: upSize.width * scale, height: upSize.height * scale))

        ctx.saveGState()
        ctx.interpolationQuality = .high
        ctx.translateBy(x: padX, y: padY)
        ctx.scaleBy(x: scale, y: scale)
        let prevAnnot = page.displaysAnnotations
        page.displaysAnnotations = false
        page.draw(with: .cropBox, to: ctx)
        page.displaysAnnotations = prevAnnot
        ctx.restoreGState()

        let pixelCount = Self.inputDimension * Self.inputDimension
        var vImageOK = false
        let grayPixels = [UInt8](unsafeUninitializedCapacity: pixelCount) { dstBuf, initializedCount in
            var srcV = vImage_Buffer(data: baseAddr, height: vImagePixelCount(Self.inputDimension), width: vImagePixelCount(Self.inputDimension), rowBytes: bytesPerRow)
            var dstV = vImage_Buffer(data: dstBuf.baseAddress!, height: vImagePixelCount(Self.inputDimension), width: vImagePixelCount(Self.inputDimension), rowBytes: Self.inputDimension)
            vImageOK = [Int16]([29, 150, 77, 0]).withUnsafeBufferPointer { cPtr in
                vImageMatrixMultiply_ARGB8888ToPlanar8(&srcV, &dstV, cPtr.baseAddress!, 256, nil, 0, vImage_Flags(kvImageNoFlags)) == kvImageNoError
            }
            initializedCount = vImageOK ? pixelCount : 0
        }
        guard vImageOK else { return nil }
        return (pb, LetterboxGrayscale(pixels: grayPixels, uprightSize: upSize, scale: scale, padX: padX, padY: padY))
    }

    // MARK: - 2. Generic Pointer Tensor Decoding & Class-Aware NMS

    private func decodePredictions(
        multiArray: MLMultiArray,
        upBounds: CGRect,
        scale: CGFloat,
        padX: CGFloat,
        padY: CGFloat
    ) -> [DetectedBox] {
        let shape = multiArray.shape.map(\.intValue)
        let strides = multiArray.strides.map(\.intValue)
        guard shape.count == 3, shape[1] >= 14 else { return [] }

        let numAnchors = shape[2], strideC = strides[1], strideN = strides[2]
        let maxClasses = min(10, shape[1] - 4)
        var candidates: [DetectedBox] = []
        candidates.reserveCapacity(36)

        @inline(__always)
        func scanTyped<T>(_ type: T.Type, _ toFloat: (T) -> Float) {
            let ptr = multiArray.dataPointer.assumingMemoryBound(to: T.self)
            for i in 0..<numAnchors {
                let off = i * strideN
                var bestClass = -1
                var bestScore: Float = 0.16
                for c in 0..<maxClasses {
                    let s = toFloat(ptr[(4 + c) * strideC + off])
                    if s > bestScore { bestScore = s; bestClass = c }
                }
                guard bestClass >= 0,
                      let regionClass = RegionClass(rawValue: bestClass),
                      bestScore >= regionClass.minConfidence else { continue }
                let x1 = CGFloat(toFloat(ptr[off]))
                let y1 = CGFloat(toFloat(ptr[strideC + off]))
                let x2 = CGFloat(toFloat(ptr[2 * strideC + off]))
                let y2 = CGFloat(toFloat(ptr[3 * strideC + off]))
                guard x2 > x1 + 4.0, y2 > y1 + 4.0 else { continue }
                let uMinX = (x1 - padX) / scale, uMaxX = (x2 - padX) / scale
                let uMaxY = upBounds.maxY - (y1 - padY) / scale, uMinY = upBounds.maxY - (y2 - padY) / scale
                let clamped = CGRect(x: uMinX, y: uMinY, width: uMaxX - uMinX, height: uMaxY - uMinY).intersection(upBounds)
                if !clamped.isNull && clamped.width >= 5.0 && clamped.height >= 4.5 {
                    candidates.append(DetectedBox(regionClass: regionClass, confidence: bestScore, rect: clamped))
                }
            }
        }

        switch multiArray.dataType {
        case .float32: scanTyped(Float32.self) { $0 }
        case .float16: scanTyped(Float16.self) { Float($0) }
        case .double:  scanTyped(Double.self) { Float($0) }
        default: return []
        }

        guard candidates.count > 1 else { return candidates }
        let sorted = candidates.sorted { $0.confidence > $1.confidence }
        var kept: [DetectedBox] = []
        for box in sorted {
            var merged = false
            for idx in kept.indices where kept[idx].regionClass == box.regionClass {
                let existing = kept[idx]
                let inter = existing.rect.intersection(box.rect)
                guard !inter.isNull else { continue }
                let interArea = inter.width * inter.height
                let areaA = existing.rect.width * existing.rect.height
                let areaB = box.rect.width * box.rect.height
                if interArea / max(1.0, areaA + areaB - interArea) > 0.48 || interArea / max(1.0, min(areaA, areaB)) > 0.76 {
                    if box.confidence >= existing.confidence * 0.62 {
                        kept[idx] = DetectedBox(regionClass: existing.regionClass, confidence: existing.confidence, rect: existing.rect.union(box.rect))
                    }
                    merged = true
                    break
                }
            }
            if !merged { kept.append(box) }
        }
        return kept
    }

    // MARK: - 3. Column-Pure Text Extraction, Caption Synthesis & Noise Exclusion

    private static func findVerticalWhiteGutterX(
        yMin: CGFloat, yMax: CGFloat, xMin: CGFloat, xMax: CGFloat,
        minWhitePts: CGFloat, inkThreshold: UInt8, gray: LetterboxGrayscale
    ) -> CGFloat? {
        guard yMax > yMin + 1.5, xMax > xMin + 2.0 else { return nil }
        let rTop = gray.uprightYToRow(yMax), rBot = max(rTop, gray.uprightYToRow(yMin))
        let cStart = gray.uprightXToCol(xMin), cEnd = max(cStart + 1, gray.uprightXToCol(xMax))
        let minWhiteCols = max(2, Int((minWhitePts * gray.scale).rounded(.down)))
        guard let run = HoverPeekGeometry.findLongestWhiteGutterRun(
            pixels: gray.pixels, stride: 1024, rows: rTop...rBot, cols: cStart...cEnd, maxInkPerCol: 0, threshold: inkThreshold
        ), run.length >= minWhiteCols else { return nil }
        return (CGFloat(run.start) + CGFloat(run.length) * 0.5 - gray.padX) / gray.scale
    }

    private func extractPDFTextLines(from page: PDFPage, space: UprightPageSpace, gray: LetterboxGrayscale) -> [PDFTextLine] {
        let upBounds = space.uprightBounds
        guard let rawSelections = page.selection(for: space.rawBounds)?.selectionsByLine(), !rawSelections.isEmpty else { return [] }

        func cleanString(_ raw: String?) -> String {
            (raw ?? "").replacingOccurrences(of: "\u{00A0}", with: " ")
                .components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        }

        let canHaveTwoCols = upBounds.width >= 380 && upBounds.width <= upBounds.height * 1.05
        var rawFragments: [PDFTextLine] = []
        rawFragments.reserveCapacity(rawSelections.count + 16)

        for sel in rawSelections {
            let rawRect = sel.bounds(for: page).intersection(space.rawBounds)
            guard !rawRect.isNull, rawRect.width > 0.6, rawRect.height > 0.6 else { continue }
            let uRect = space.toUpright(rawRect).intersection(upBounds)
            guard !uRect.isNull, uRect.width > 0.6, uRect.height > 1.0 else { continue }
            let cleaned = cleanString(sel.string)
            guard !cleaned.isEmpty else { continue }

            if space.rotation == 0 && canHaveTwoCols,
               uRect.minX < upBounds.midX - 22.0, uRect.maxX > upBounds.midX + 22.0,
               let gutterX = Self.findVerticalWhiteGutterX(
                   yMin: max(upBounds.minY + 10.0, uRect.minY - 10.0), yMax: min(upBounds.maxY - 10.0, uRect.maxY + 10.0),
                   xMin: upBounds.width * 0.43, xMax: upBounds.width * 0.57, minWhitePts: 5.0, inkThreshold: 248, gray: gray
               ),
               uRect.minX < gutterX - 6.0, uRect.maxX > gutterX + 6.0 {
                let leftSlice = space.toRaw(CGRect(x: uRect.minX - 1.0, y: uRect.minY - 0.5, width: max(2.0, gutterX - uRect.minX), height: uRect.height + 1.0)).intersection(space.rawBounds)
                let rightSlice = space.toRaw(CGRect(x: gutterX + 1.0, y: uRect.minY - 0.5, width: max(2.0, uRect.maxX - gutterX), height: uRect.height + 1.0)).intersection(space.rawBounds)
                var didSplit = false
                for (sliceRaw, isLeft) in [(leftSlice, true), (rightSlice, false)] {
                    guard let subSel = page.selection(for: sliceRaw) else { continue }
                    let subStr = cleanString(subSel.string)
                    let subRaw = subSel.bounds(for: page).intersection(space.rawBounds)
                    let subUp = space.toUpright(subRaw).intersection(upBounds)
                    let withinSide = isLeft ? (subUp.maxX <= gutterX + 4.5) : (subUp.minX >= gutterX - 4.5)
                    if !subStr.isEmpty && !subUp.isNull && subUp.width > 0.6 && withinSide {
                        rawFragments.append(PDFTextLine(text: subStr, rect: subUp, rawRect: subRaw))
                        didSplit = true
                    }
                }
                if didSplit { continue }
            }
            rawFragments.append(PDFTextLine(text: cleaned, rect: uRect, rawRect: rawRect))
        }

        guard rawFragments.count > 1 else { return rawFragments }
        let sorted = rawFragments.sorted { abs($0.rect.midY - $1.rect.midY) > 3.8 ? ($0.rect.midY > $1.rect.midY) : ($0.rect.minX < $1.rect.minX) }
        var merged: [PDFTextLine] = []
        merged.reserveCapacity(sorted.count)
        for frag in sorted {
            if let last = merged.last {
                let sameBaseline = abs(last.rect.midY - frag.rect.midY) <= max(3.4, max(last.rect.height, frag.rect.height) * 0.46)
                let hGap = frag.rect.minX - last.rect.maxX
                let crossesGutter = canHaveTwoCols && last.rect.maxX <= upBounds.midX + 6.0 && frag.rect.minX >= upBounds.midX - 6.0
                    && Self.findVerticalWhiteGutterX(
                        yMin: max(upBounds.minY + 8.0, min(last.rect.minY, frag.rect.minY) - 8.0),
                        yMax: min(upBounds.maxY - 8.0, max(last.rect.maxY, frag.rect.maxY) + 8.0),
                        xMin: upBounds.width * 0.43, xMax: upBounds.width * 0.57, minWhitePts: 5.0, inkThreshold: 248, gray: gray
                    ) != nil
                if sameBaseline && hGap >= -3.5 && hGap <= 10.5 && !crossesGutter {
                    merged[merged.count - 1] = PDFTextLine(
                        text: hGap > 1.1 ? (last.text + " " + frag.text) : (last.text + frag.text),
                        rect: last.rect.union(frag.rect),
                        rawRect: last.rawRect.union(frag.rawRect)
                    )
                    continue
                }
            }
            merged.append(frag)
        }
        return merged
    }

    private func buildHardNoiseExclusions(boxes: [DetectedBox], lines: [PDFTextLine], space: UprightPageSpace) -> [CGRect] {
        let upBounds = space.uprightBounds
        var hard: [CGRect] = boxes.filter { $0.regionClass == .abandon }.map(\.rect)
        let isLandscapeRotated = (space.rotation == 90 || space.rotation == 270)
        let topHeaderFloorY = upBounds.maxY - 58.0, bottomFooterCeilY = upBounds.minY + 45.0, pageNumberCeilY = upBounds.minY + 78.0
        var leftMarginNumbers: [CGRect] = [], rightMarginNumbers: [CGRect] = []

        for line in lines {
            let r = line.rect, t = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let isOuterSideMargin = r.maxX <= 56.0 || r.minX >= upBounds.maxX - 56.0
            let isSidePageNum = AcademicLayoutGrammar.matches(AcademicLayoutGrammar.sidePageNumRegex, in: t)
            if isOuterSideMargin && r.width < 19.5 && (r.height > 22.0 || (isSidePageNum && (r.maxX <= 46.0 || r.minX >= upBounds.maxX - 46.0))) {
                hard.append(r); continue
            }
            if !isLandscapeRotated {
                let isCaptionHead = AcademicLayoutGrammar.formalCaptionHeader(t, kind: .figure) != nil
                    || AcademicLayoutGrammar.formalCaptionHeader(t, kind: .table) != nil
                if !isCaptionHead && r.minY >= topHeaderFloorY && r.height < 19.5 { hard.append(r); continue }
                let isFootnoteStart = AcademicLayoutGrammar.matches(AcademicLayoutGrammar.footnotePrefixRegex, in: t)
                let isStandalonePageNum = r.maxY <= pageNumberCeilY && r.height < 20.0
                    && AcademicLayoutGrammar.matches(AcademicLayoutGrammar.standalonePageNumRegex, in: t)
                if !isCaptionHead && !isFootnoteStart && (isStandalonePageNum || (r.maxY <= bottomFooterCeilY && r.height < 19.5)) {
                    hard.append(r); continue
                }
            }
            if r.width < 22.0 && r.height < 16.0 && AcademicLayoutGrammar.matches(AcademicLayoutGrammar.pureDigitsShortRegex, in: t) {
                if r.maxX <= 52.0 { leftMarginNumbers.append(r) }
                else if r.minX >= upBounds.maxX - 52.0 { rightMarginNumbers.append(r) }
            }
        }
        if leftMarginNumbers.count >= 4 { hard.append(contentsOf: leftMarginNumbers) }
        if rightMarginNumbers.count >= 4 { hard.append(contentsOf: rightMarginNumbers) }
        return hard
    }

    private static func overlapsAny(_ rect: CGRect, zones: [CGRect], minRatio: CGFloat) -> Bool {
        let area = max(1.0, rect.width * rect.height)
        return zones.contains { z in
            let inter = rect.intersection(z)
            return !inter.isNull && (inter.width * inter.height) / area >= minRatio
        }
    }

    /// Unified caption chain grower shared across vector caption synthesis, YOLO caption expansion, and fallback search.
    private func growCaptionChain(
        seedRect: CGRect,
        seedText: String? = nil,
        kind: HoverPeekTargetKind? = nil,
        number: String? = nil,
        cleanLines: [PDFTextLine],
        stopBelowAt barriers: [CGRect]
    ) -> (rect: CGRect, text: String) {
        var grown = seedRect
        let seedMatched = cleanLines.filter { line in
            let vInter = min(grown.maxY + 2.0, line.rect.maxY) - max(grown.minY - 2.0, line.rect.minY)
            guard vInter >= min(grown.height, line.rect.height) * 0.42 else { return false }
            return horizontalOverlapRatio(line.rect, grown) >= 0.35 || abs(line.rect.minX - grown.minX) <= 24.0
        }.sorted { $0.rect.maxY > $1.rect.maxY }

        for m in seedMatched { grown = grown.union(m.rect) }
        var collectedTexts = seedMatched.isEmpty ? (seedText.map { [$0] } ?? []) : seedMatched.map(\.text)
        let isBareHeader = (seedText ?? collectedTexts.first ?? "").count <= 16 && collectedTexts.count <= 1

        let refLines = seedMatched.isEmpty ? cleanLines.filter { !$0.rect.intersection(seedRect).isNull } : seedMatched
        var refHeight = refLines.map(\.rect.height).sorted().dropFirst(refLines.count / 2).first ?? seedRect.height
        var lastMinY = grown.minY

        let candidates = cleanLines
            .filter {
                $0.rect.maxY < grown.maxY - 0.8 && $0.rect.maxY <= grown.minY + 3.5
                    && (horizontalOverlapRatio($0.rect, grown) >= 0.30
                        || abs($0.rect.minX - grown.minX) <= 42.0
                        || abs($0.rect.midX - grown.midX) <= 46.0)
            }
            .sorted { $0.rect.maxY > $1.rect.maxY }

        for (idx, cand) in candidates.enumerated() {
            if seedMatched.contains(where: { $0.rect == cand.rect }) { continue }
            let gap = lastMinY - cand.rect.maxY
            let maxGap = (idx == 0 && isBareHeader) ? max(11.5, refHeight * 1.15) : max(7.2, refHeight * 0.82)
            if gap > maxGap || gap < -refHeight { break }

            if let oF = AcademicLayoutGrammar.formalCaptionHeader(cand.text, kind: .figure) {
                if kind != .figure || number == nil || oF.caseInsensitiveCompare(number!) != .orderedSame { break }
            }
            if let oT = AcademicLayoutGrammar.formalCaptionHeader(cand.text, kind: .table) {
                if kind != .table || number == nil || oT.caseInsensitiveCompare(number!) != .orderedSame { break }
            }
            if cand.rect.height > refHeight + 1.6 && !(idx == 0 && isBareHeader) { break }
            if !(idx == 0 && isBareHeader) && barriers.contains(where: { !$0.intersection(cand.rect).isNull }) { break }

            grown = grown.union(cand.rect)
            collectedTexts.append(cand.text)
            lastMinY = min(lastMinY, cand.rect.minY)
            if idx == 0 && isBareHeader { refHeight = cand.rect.height }
        }
        return (grown, collectedTexts.joined(separator: " "))
    }

    private func attachPDFText(
        to boxes: [DetectedBox],
        page: PDFPage,
        space: UprightPageSpace,
        cleanLines: [PDFTextLine],
        hardExclusions: [CGRect]
    ) -> [DetectedBox] {
        boxes.map { box in
            if box.regionClass == .abandon { return box }
            let isCaptionLike = box.regionClass.isCaptionLike
            let expanded = box.rect.insetBy(dx: isCaptionLike ? -12.0 : -4.5, dy: -3.5)
            let matched = cleanLines.filter { line in
                let inter = expanded.intersection(line.rect)
                guard !inter.isNull else { return false }
                let lineArea = max(1.0, line.rect.width * line.rect.height)
                let boxOverlap = (inter.width * inter.height) / max(1.0, min(lineArea, box.rect.width * box.rect.height))
                if !isCaptionLike && line.rect.width > box.rect.width * 1.45 + 36.0 { return false }
                return (inter.width * inter.height) / lineArea >= 0.28
                    || (isCaptionLike && boxOverlap >= 0.42 && inter.height >= line.rect.height * 0.45)
            }
            .sorted { abs($0.rect.midY - $1.rect.midY) > 4.0 ? ($0.rect.midY > $1.rect.midY) : ($0.rect.minX < $1.rect.minX) }

            var joined = matched.map(\.text).joined(separator: " ")
            var refinedRect = box.rect

            if box.regionClass == .formulaCaption && joined.isEmpty {
                let rawTagBox = space.toRaw(box.rect.insetBy(dx: -3.5, dy: -2.0)).intersection(space.rawBounds)
                if let sel = page.selection(for: rawTagBox),
                   let raw = sel.string?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                    joined = raw
                    let sb = space.toUpright(sel.bounds(for: page))
                    if !sb.isNull && sb.width < 68.0 && sb.height < 36.0 && !Self.overlapsAny(sb, zones: hardExclusions, minRatio: 0.20) {
                        refinedRect = refinedRect.union(sb)
                    }
                }
            }
            if isCaptionLike {
                for m in matched { refinedRect = refinedRect.union(m.rect) }
            } else if box.regionClass == .table {
                for m in matched where m.rect.width <= box.rect.width + 24.0 { refinedRect = refinedRect.union(m.rect) }
            }
            return DetectedBox(regionClass: box.regionClass, confidence: box.confidence, rect: refinedRect, extractedText: joined)
        }
    }

    private func synthesizeMissingVectorCaptions(
        existingBoxes: [DetectedBox],
        cleanLines: [PDFTextLine],
        upBounds: CGRect
    ) -> [DetectedBox] {
        guard !cleanLines.isEmpty else { return existingBoxes }
        var updated = existingBoxes
        var synthesizedCaps: [DetectedBox] = []
        let sortedLines = cleanLines.sorted { abs($0.rect.midY - $1.rect.midY) > 3.8 ? ($0.rect.midY > $1.rect.midY) : ($0.rect.minX < $1.rect.minX) }
        let tableBoxes = existingBoxes.filter { $0.regionClass == .table }.map(\.rect)

        for line in sortedLines {
            let hit: (kind: HoverPeekTargetKind, num: String)? = {
                if let n = AcademicLayoutGrammar.formalCaptionHeader(line.text, kind: .figure) { return (.figure, n) }
                if let n = AcademicLayoutGrammar.formalCaptionHeader(line.text, kind: .table) { return (.table, n) }
                return nil
            }()
            guard let (kind, num) = hit else { continue }

            let isWrappedProseRef = sortedLines.contains { prev in
                guard prev.rect.midY > line.rect.midY + 1.0 else { return false }
                let vGap = prev.rect.minY - line.rect.maxY
                guard vGap >= -1.8 && vGap <= max(6.2, line.rect.height * 0.70),
                      abs(prev.rect.height - line.rect.height) <= 1.1,
                      abs(prev.rect.minX - line.rect.minX) <= 24.0 else { return false }
                if AcademicLayoutGrammar.formalCaptionHeader(prev.text, kind: .figure) != nil
                    || AcademicLayoutGrammar.formalCaptionHeader(prev.text, kind: .table) != nil { return false }
                return AcademicLayoutGrammar.plainAlphabeticWordCount(prev.text) >= 3 || AcademicLayoutGrammar.cjkCount(prev.text) >= 5
            }
            if isWrappedProseRef { continue }

            let targetClass: RegionClass = (kind == .figure) ? .figureCaption : .tableCaption
            if let existingIdx = updated.firstIndex(where: {
                $0.regionClass == targetClass && !$0.rect.insetBy(dx: -8.0, dy: -5.0).intersection(line.rect).isNull
            }) {
                let old = updated[existingIdx]
                updated[existingIdx] = DetectedBox(
                    regionClass: old.regionClass, confidence: old.confidence,
                    rect: old.rect.union(line.rect),
                    extractedText: old.extractedText.isEmpty ? line.text : old.extractedText
                )
                continue
            }
            if synthesizedCaps.contains(where: { !$0.rect.insetBy(dx: -4.0, dy: -4.0).intersection(line.rect).isNull }) { continue }

            let grown = growCaptionChain(
                seedRect: line.rect, seedText: line.text, kind: kind, number: num,
                cleanLines: sortedLines, stopBelowAt: kind == .table ? tableBoxes : []
            )
            synthesizedCaps.append(DetectedBox(
                regionClass: targetClass, confidence: 0.92,
                rect: grown.rect.intersection(upBounds), extractedText: grown.text
            ))
        }

        if !synthesizedCaps.isEmpty { updated.append(contentsOf: synthesizedCaps) }
        let captionRects = updated.filter { $0.regionClass == .figureCaption || $0.regionClass == .tableCaption }.map(\.rect)
        guard !captionRects.isEmpty else { return updated }

        return updated.compactMap { box in
            guard box.regionClass == .plainText else { return box }
            var r = box.rect
            for cap in captionRects {
                let inter = r.intersection(cap.insetBy(dx: -3.0, dy: -2.0))
                guard !inter.isNull else { continue }
                if (inter.width * inter.height) >= max(1.0, r.width * r.height) * 0.45 { return nil }
                if cap.midY > r.midY && cap.minY > r.minY + 10.0 {
                    r = CGRect(x: r.minX, y: r.minY, width: r.width, height: max(4.0, cap.minY - 2.5 - r.minY))
                } else if cap.midY < r.midY && r.maxY > cap.maxY + 10.0 {
                    let newMinY = cap.maxY + 2.5
                    r = CGRect(x: r.minX, y: newMinY, width: r.width, height: max(4.0, r.maxY - newMinY))
                }
            }
            return (r.height >= 6.0 && r.width >= 10.0)
                ? DetectedBox(regionClass: .plainText, confidence: box.confidence, rect: r, extractedText: box.extractedText)
                : nil
        }
    }

    // MARK: - 4. Unified Semantic Unit Assembly (CoreML + MinerU Vector-Snap)

    private struct FloatPairingPolicy {
        let captionNormallyBelow: Bool
        let minOverlap: CGFloat
        let maxLeftDelta: CGFloat
        let midRatio: CGFloat
        let primaryGapRange: ClosedRange<CGFloat>
        let reverseGapRange: ClosedRange<CGFloat>
        let reversePenalty: CGFloat
        let xWeight: CGFloat
        let useLeftEdgeForScore: Bool
    }

    private func pairFloatsWithCaptions(
        bodies: [DetectedBox],
        excludedBodyIndices: Set<Int> = [],
        captions: [DetectedBox],
        proseBarriers: [DetectedBox] = [],
        policy: FloatPairingPolicy
    ) -> (captionToBodies: [Int: [Int]], assignedBodies: Set<Int>) {
        var assigned = excludedBodyIndices
        var mapping: [Int: [Int]] = [:]

        for (bIdx, body) in bodies.enumerated() where !assigned.contains(bIdx) {
            var bestCapIdx: Int?, bestScore = CGFloat.greatestFiniteMagnitude
            for (cIdx, cap) in captions.enumerated() {
                guard horizontalOverlapRatio(body.rect, cap.rect) >= policy.minOverlap
                    || abs(body.rect.minX - cap.rect.minX) < policy.maxLeftDelta
                    || abs(body.rect.midX - cap.rect.midX) < max(body.rect.width, cap.rect.width) * policy.midRatio else { continue }

                let gapBelow = body.rect.minY - cap.rect.maxY
                let gapAbove = cap.rect.minY - body.rect.maxY
                let primaryGap = policy.captionNormallyBelow ? gapBelow : gapAbove
                let reverseGap = policy.captionNormallyBelow ? gapAbove : gapBelow

                let vDist: CGFloat
                if policy.primaryGapRange.contains(primaryGap) {
                    let lowY = policy.captionNormallyBelow ? cap.rect.maxY : body.rect.maxY
                    let highY = policy.captionNormallyBelow ? body.rect.minY : cap.rect.minY
                    let capBlocked = captions.enumerated().contains {
                        $0.offset != cIdx && $0.element.rect.midY > lowY && $0.element.rect.midY < highY
                            && horizontalOverlapRatio(body.rect, $0.element.rect) > 0.20
                    }
                    let proseBlocked = policy.captionNormallyBelow && proseBarriers.contains {
                        $0.rect.height >= 25.0 && $0.rect.minY >= lowY - 2.0 && $0.rect.maxY <= highY + 2.0
                            && horizontalOverlapRatio(body.rect, $0.rect) > 0.35
                    }
                    if capBlocked || proseBlocked { continue }
                    vDist = max(0, primaryGap)
                } else if policy.reverseGapRange.contains(reverseGap) {
                    let hasPrimaryPartner = bodies.enumerated().contains { otherIdx, other in
                        guard otherIdx != bIdx else { return false }
                        let otherPrimary = policy.captionNormallyBelow ? (other.rect.minY - cap.rect.maxY) : (cap.rect.minY - other.rect.maxY)
                        return policy.primaryGapRange.contains(otherPrimary)
                            && (horizontalOverlapRatio(other.rect, cap.rect) >= policy.minOverlap
                                || abs(other.rect.minX - cap.rect.minX) < policy.maxLeftDelta)
                    }
                    if hasPrimaryPartner { continue }
                    vDist = max(0, reverseGap) + policy.reversePenalty
                } else { continue }

                let xDelta = policy.useLeftEdgeForScore ? abs(body.rect.minX - cap.rect.minX) : abs(body.rect.midX - cap.rect.midX)
                let score = vDist + xDelta * policy.xWeight
                if score < bestScore { bestScore = score; bestCapIdx = cIdx }
            }
            if let cIdx = bestCapIdx {
                mapping[cIdx, default: []].append(bIdx)
                assigned.insert(bIdx)
            }
        }
        return (mapping, assigned)
    }

    private func coalesceAdjacentCaptions(_ captions: [DetectedBox], kind: HoverPeekTargetKind) -> [DetectedBox] {
        guard captions.count > 1 else { return captions }
        var list = captions.sorted { $0.rect.maxY > $1.rect.maxY }
        var mergedAny = true
        while mergedAny {
            mergedAny = false
            outer: for i in 0..<list.count {
                for j in (i + 1)..<list.count {
                    let a = list[i], b = list[j]
                    guard horizontalOverlapRatio(a.rect, b.rect) >= 0.42 || abs(a.rect.minX - b.rect.minX) <= 32.0,
                          max(0, max(a.rect.minY - b.rect.maxY, b.rect.minY - a.rect.maxY)) <= 11.5 else { continue }
                    let numA = AcademicLayoutGrammar.extractFloatNumber(from: a.extractedText, kind: kind)
                    let numB = AcademicLayoutGrammar.extractFloatNumber(from: b.extractedText, kind: kind)
                    if numA == nil || numB == nil || numA?.caseInsensitiveCompare(numB!) == .orderedSame {
                        let topFirst = a.rect.midY >= b.rect.midY ? [a.extractedText, b.extractedText] : [b.extractedText, a.extractedText]
                        list[i] = DetectedBox(
                            regionClass: a.regionClass, confidence: max(a.confidence, b.confidence),
                            rect: a.rect.union(b.rect), extractedText: topFirst.filter { !$0.isEmpty }.joined(separator: " ")
                        )
                        list.remove(at: j)
                        mergedAny = true
                        break outer
                    }
                }
            }
        }
        return list
    }

    private func snapFigureToMinerUVectorPrimitives(
        primaryRect: CGRect, captionRect: CGRect?, cleanLines: [PDFTextLine],
        xObjectRects: [CGRect], vectorPathRects: [CGRect], barrierRects: [CGRect], upBounds: CGRect
    ) -> CGRect {
        var snapped = primaryRect
        func hitsBarrier(_ cand: CGRect) -> Bool {
            barrierRects.contains { b in
                let inter = cand.intersection(b)
                return !inter.isNull && (inter.width * inter.height) >= min(12.0, cand.width * cand.height * 0.15)
            }
        }
        for xRect in xObjectRects where xRect.width <= upBounds.width * 0.94 && xRect.height <= upBounds.height * 0.88 && !hitsBarrier(xRect) {
            let inter = snapped.insetBy(dx: -8.0, dy: -8.0).intersection(xRect)
            if !inter.isNull && (inter.width * inter.height) >= max(1.0, xRect.width * xRect.height) * 0.25 {
                snapped = snapped.union(xRect)
            }
        }
        for _ in 0..<2 {
            let searchWindow = snapped.insetBy(dx: -16.0, dy: -18.0).intersection(upBounds)
            for vRect in vectorPathRects {
                if vRect.height < 2.5 && vRect.width > snapped.width * 0.85
                    && (vRect.minY > snapped.maxY + 4.0 || vRect.maxY < (captionRect?.minY ?? snapped.minY) - 4.0) { continue }
                guard searchWindow.contains(vRect)
                    || (!snapped.insetBy(dx: -4.0, dy: -4.0).intersection(vRect).isNull
                        && vRect.width <= snapped.width * 1.22 + 24.0
                        && vRect.height <= snapped.height * 1.18 + 24.0) else { continue }
                if !hitsBarrier(vRect) { snapped = snapped.union(vRect) }
            }
        }
        let bandMinY = min(snapped.minY - 26.0, captionRect?.maxY ?? (snapped.minY - 26.0))
        let bandMaxY = snapped.maxY + 20.0
        let bandMinX = max(upBounds.minX, min(snapped.minX, captionRect?.minX ?? snapped.minX) - 26.0)
        let bandMaxX = min(upBounds.maxX, max(snapped.maxX, captionRect?.maxX ?? snapped.maxX) + 26.0)
        let axisZone = CGRect(x: bandMinX, y: bandMinY, width: max(10.0, bandMaxX - bandMinX), height: max(10.0, bandMaxY - bandMinY))

        for line in cleanLines where !axisZone.intersection(line.rect).isNull && !hitsBarrier(line.rect) {
            if let cap = captionRect, !cap.intersection(line.rect).isNull { continue }
            let t = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let betweenPlotAndCap = captionRect.map {
                line.rect.minY >= $0.maxY - 3.0 && line.rect.maxY <= snapped.minY + 14.0
                    && horizontalOverlapRatio(line.rect, snapped.union($0)) >= 0.25
            } ?? false
            if betweenPlotAndCap
                || (AcademicLayoutGrammar.plainAlphabeticWordCount(t) <= 4 && !AcademicLayoutGrammar.hasProseSentenceGrammar(t) && line.rect.width <= max(snapped.width * 0.85, 165.0))
                || (line.rawRect.height > line.rawRect.width * 1.6 && line.rect.width <= 26.0) {
                snapped = snapped.union(line.rect)
            }
        }
        return snapped.intersection(upBounds)
    }

    private func synthesizeFallbackTableBodyRect(
        below capRect: CGRect, cleanLines: [PDFTextLine], vectorPathRects: [CGRect],
        barriersBelow: [CGRect], upBounds: CGRect
    ) -> CGRect? {
        let floorY = barriersBelow
            .filter { $0.maxY <= capRect.minY - 8.0 && horizontalOverlapRatio($0, capRect) >= 0.20 }
            .map(\.maxY).max() ?? (upBounds.minY + 8.0)
        guard capRect.minY > floorY + 20.0 else { return nil }
        let horizRules = vectorPathRects.filter {
            $0.height <= 4.5 && $0.width >= max(80.0, capRect.width * 0.45)
                && $0.maxY <= capRect.minY + 4.0 && $0.minY >= floorY - 2.0
                && horizontalOverlapRatio($0, capRect) >= 0.35
        }.sorted { $0.midY > $1.midY }
        guard horizRules.count >= 2, let topR = horizRules.first, let botR = horizRules.last,
              capRect.minY - topR.maxY <= 44.0, topR.midY - botR.midY >= 20.0 else { return nil }
        var body = topR.union(botR)
        for l in cleanLines where l.rect.maxY <= capRect.minY + 1.0 && l.rect.minY >= botR.minY - 2.0 && horizontalOverlapRatio(l.rect, body) >= 0.25 {
            body = body.union(l.rect)
        }
        return body
    }

    private func assembleSemanticUnits(
        boxes: [DetectedBox], cleanLines: [PDFTextLine], allLines: [PDFTextLine],
        hardExclusions: [CGRect], xObjectRects: [CGRect], vectorPathRects: [CGRect],
        gray: LetterboxGrayscale, space: UprightPageSpace
    ) -> [SemanticUnit] {
        let upBounds = space.uprightBounds
        let floatPad = Self.floatBreathingMarginPts
        var units: [SemanticUnit] = []

        let figures = boxes.filter { $0.regionClass == .figure }
        let figCaptions = coalesceAdjacentCaptions(boxes.filter { $0.regionClass == .figureCaption }, kind: .figure)
        let tables = boxes.filter { $0.regionClass == .table }
        let tabCaptions = coalesceAdjacentCaptions(boxes.filter { $0.regionClass == .tableCaption }, kind: .table)
        let tabFootnotes = boxes.filter { $0.regionClass == .tableFootnote }
        let formulas = boxes.filter { $0.regionClass == .isolateFormula }
        let formulaTags = boxes.filter { $0.regionClass == .formulaCaption }
        let proseAndTitleBoxes = boxes.filter { $0.regionClass == .plainText || $0.regionClass == .title }

        let externalProseBoxes = proseAndTitleBoxes.filter { pBox in
            let pArea = max(1.0, pBox.rect.width * pBox.rect.height)
            return !figures.contains { fBox in
                let inter = fBox.rect.intersection(pBox.rect)
                if !inter.isNull && (inter.width * inter.height) >= pArea * 0.35 { return true }
                let gapBelow = fBox.rect.minY - pBox.rect.maxY
                return pBox.regionClass == .plainText && pBox.rect.height < 22.0
                    && gapBelow >= -4.0 && gapBelow <= 22.0 && horizontalOverlapRatio(fBox.rect, pBox.rect) >= 0.30
                    && AcademicLayoutGrammar.plainAlphabeticWordCount(pBox.extractedText) <= 4
                    && !AcademicLayoutGrammar.hasProseSentenceGrammar(pBox.extractedText)
            }
        }

        let genuinelyCaptionedTableIndices: Set<Int> = Set(tables.indices.filter { tIdx in
            let tRect = tables[tIdx].rect
            return tabCaptions.contains { cap in
                let aligned = horizontalOverlapRatio(tRect, cap.rect) >= 0.16 || abs(tRect.minX - cap.rect.minX) < 38.0
                let gapAbove = cap.rect.minY - tRect.maxY, gapBelow = tRect.minY - cap.rect.maxY
                return aligned && ((gapAbove >= -30.0 && gapAbove <= 130.0) || (gapBelow >= -24.0 && gapBelow <= 75.0))
            } || findFallbackCaptionBlock(near: tRect, kind: .table, lines: cleanLines, upBounds: upBounds) != nil
        })

        let figPaired = pairFloatsWithCaptions(
            bodies: figures,
            captions: figCaptions,
            proseBarriers: externalProseBoxes,
            policy: FloatPairingPolicy(
                captionNormallyBelow: true, minOverlap: 0.18, maxLeftDelta: 42.0, midRatio: 0.48,
                primaryGapRange: -32.0...(upBounds.height * 0.86), reverseGapRange: -20.0...80.0,
                reversePenalty: 50.0, xWeight: 0.18, useLeftEdgeForScore: false
            )
        )
        var captionToFigures = figPaired.captionToBodies
        var assignedFigures = figPaired.assignedBodies
        var absorbedTableIndices = Set<Int>()

        var mergedSubpanel = true
        while mergedSubpanel {
            mergedSubpanel = false
            for (uIdx, uFig) in figures.enumerated() where !assignedFigures.contains(uIdx) {
                if findFallbackCaptionBlock(near: uFig.rect, kind: .figure, lines: cleanLines, upBounds: upBounds) != nil { continue }
                var targetCapIdx: Int?, bestGap = CGFloat.greatestFiniteMagnitude
                for (cIdx, members) in captionToFigures {
                    for mIdx in members {
                        let mRect = figures[mIdx].rect
                        let gapX = max(0, max(uFig.rect.minX - mRect.maxX, mRect.minX - uFig.rect.maxX))
                        let gapY = max(0, max(uFig.rect.minY - mRect.maxY, mRect.minY - uFig.rect.maxY))
                        let isSide = verticalOverlapRatio(uFig.rect, mRect) >= 0.28 && gapX <= 52.0
                        let isStack = horizontalOverlapRatio(uFig.rect, mRect) >= 0.28 && gapY <= 48.0
                        guard isSide || isStack else { continue }
                        let bridge = uFig.rect.union(mRect)
                        let lowX = min(uFig.rect.maxX, mRect.maxX), highX = max(uFig.rect.minX, mRect.minX)
                        let lowY = min(uFig.rect.maxY, mRect.maxY), highY = max(uFig.rect.minY, mRect.minY)
                        let blocked = (externalProseBoxes + figCaptions).contains { blk in
                            !bridge.intersection(blk.rect).isNull
                                && ((isSide && highX > lowX && blk.rect.midX > lowX && blk.rect.midX < highX)
                                    || (isStack && highY > lowY && blk.rect.midY > lowY && blk.rect.midY < highY))
                        }
                        if !blocked && (gapX + gapY) < bestGap { bestGap = gapX + gapY; targetCapIdx = cIdx }
                    }
                }
                if let cIdx = targetCapIdx {
                    captionToFigures[cIdx, default: []].append(uIdx)
                    assignedFigures.insert(uIdx)
                    mergedSubpanel = true
                }
            }
        }

        func appendFigureUnit(primarySeed: CGRect, capRect: CGRect?, token: String?, conf: Float, softProse: [CGRect], otherFloats: [CGRect]) {
            let snapped = snapFigureToMinerUVectorPrimitives(
                primaryRect: primarySeed, captionRect: capRect, cleanLines: cleanLines,
                xObjectRects: xObjectRects, vectorPathRects: vectorPathRects,
                barrierRects: hardExclusions + softProse + otherFloats, upBounds: upBounds
            )
            let unionRect = capRect.map { snapped.union($0) } ?? snapped
            let finalized = finalizeFloatRect(
                rect: unionRect, vectorMustContain: unionRect, hardExclusions: hardExclusions,
                softExclusions: softProse + otherFloats, gray: gray, upBounds: upBounds, breathingPadPts: floatPad
            )
            units.append(makeUnit(kind: .figure, numberToken: token, upUnion: finalized, upPrimary: snapped, upCaption: capRect, confidence: conf, space: space, linesInUnit: allLines))
        }

        for (cIdx, cap) in figCaptions.enumerated() {
            let matched = captionToFigures[cIdx] ?? []
            var fallbackGraphic: CGRect?
            if matched.isEmpty {
                let barriers = externalProseBoxes.map(\.rect) + figCaptions.enumerated().filter { $0.offset != cIdx }.map(\.element.rect)
                    + figures.map(\.rect) + tables.map(\.rect) + tabCaptions.map(\.rect) + hardExclusions
                let ceilY = barriers.filter { $0.minY >= cap.rect.maxY + 4.0 && horizontalOverlapRatio($0, cap.rect) >= 0.20 }.map(\.minY).min() ?? (upBounds.maxY - 8.0)
                if ceilY > cap.rect.maxY + 24.0 {
                    let zone = CGRect(x: max(upBounds.minX, cap.rect.minX - 24.0), y: cap.rect.maxY + 1.0, width: min(upBounds.width, cap.rect.width + 48.0), height: ceilY - cap.rect.maxY - 2.0).intersection(upBounds)
                    let prims = (xObjectRects + vectorPathRects).filter {
                        zone.contains($0) || (!$0.intersection(zone).isNull && $0.minY >= cap.rect.maxY - 2.0 && $0.maxY <= ceilY + 2.0 && horizontalOverlapRatio($0, zone) >= 0.45)
                    }
                    if !prims.isEmpty {
                        let cand = prims.dropFirst().reduce(prims[0]) { $0.union($1) }
                        if cand.height >= 36.0 && cand.width >= 55.0 { fallbackGraphic = cand }
                    }
                }
            }
            guard !matched.isEmpty || fallbackGraphic != nil else { continue }
            var primaryRect = !matched.isEmpty ? figures[matched[0]].rect : fallbackGraphic!
            var maxConf = cap.confidence
            for fIdx in matched { primaryRect = primaryRect.union(figures[fIdx].rect); maxConf = max(maxConf, figures[fIdx].confidence) }

            var absorbedMore = true
            while absorbedMore {
                absorbedMore = false
                for (tIdx, tBox) in tables.enumerated() where !genuinelyCaptionedTableIndices.contains(tIdx) && !absorbedTableIndices.contains(tIdx) {
                    let gapY = max(0, max(tBox.rect.minY - primaryRect.maxY, primaryRect.minY - tBox.rect.maxY))
                    let gapX = max(0, max(tBox.rect.minX - primaryRect.maxX, primaryRect.minX - tBox.rect.maxX))
                    guard (horizontalOverlapRatio(tBox.rect, primaryRect) >= 0.30 && gapY <= 44.0)
                        || (verticalOverlapRatio(tBox.rect, primaryRect) >= 0.30 && gapX <= 44.0) else { continue }
                    let lowMaxY = min(tBox.rect.maxY, primaryRect.maxY), highMinY = max(tBox.rect.minY, primaryRect.minY)
                    if !(highMinY > lowMaxY && externalProseBoxes.contains { $0.rect.midY > lowMaxY && $0.rect.midY < highMinY && horizontalOverlapRatio($0.rect, primaryRect) >= 0.25 }) {
                        primaryRect = primaryRect.union(tBox.rect); absorbedTableIndices.insert(tIdx); absorbedMore = true
                    }
                }
            }

            let cleanSoftProse = externalProseBoxes.map(\.rect).filter { p in
                let inter = primaryRect.intersection(p)
                return inter.isNull || (inter.width * inter.height) < max(1.0, p.width * p.height) * 0.35
            }
            let otherFloats = figCaptions.enumerated().filter { $0.offset != cIdx }.map(\.element.rect)
                + figures.enumerated().filter { !matched.contains($0.offset) }.map(\.element.rect)
                + tables.enumerated().filter { !absorbedTableIndices.contains($0.offset) }.map(\.element.rect)
                + tabCaptions.map(\.rect)
            let fullCapRect = growCaptionChain(seedRect: cap.rect, kind: .figure, cleanLines: cleanLines, stopBelowAt: cleanSoftProse + otherFloats).rect
            appendFigureUnit(
                primarySeed: primaryRect, capRect: fullCapRect,
                token: AcademicLayoutGrammar.extractFloatNumber(from: cap.extractedText, kind: .figure),
                conf: maxConf, softProse: cleanSoftProse, otherFloats: otherFloats
            )
        }

        for (fIdx, fig) in figures.enumerated() where !assignedFigures.contains(fIdx) {
            let fallback = findFallbackCaptionBlock(near: fig.rect, kind: .figure, lines: cleanLines, upBounds: upBounds)
            let capRect = fallback.map { growCaptionChain(seedRect: $0.rect, kind: .figure, cleanLines: cleanLines, stopBelowAt: externalProseBoxes.map(\.rect)).rect }
            let otherFloats = figures.enumerated().filter { $0.offset != fIdx }.map(\.element.rect) + figCaptions.map(\.rect) + tables.map(\.rect) + tabCaptions.map(\.rect)
            appendFigureUnit(primarySeed: fig.rect, capRect: capRect, token: fallback?.numberToken, conf: fig.confidence, softProse: externalProseBoxes.map(\.rect), otherFloats: otherFloats)
        }

        let tabPaired = pairFloatsWithCaptions(
            bodies: tables,
            excludedBodyIndices: absorbedTableIndices,
            captions: tabCaptions,
            policy: FloatPairingPolicy(
                captionNormallyBelow: false, minOverlap: 0.16, maxLeftDelta: 38.0, midRatio: 0.46,
                primaryGapRange: -30.0...130.0, reverseGapRange: -24.0...75.0,
                reversePenalty: 32.0, xWeight: 0.15, useLeftEdgeForScore: true
            )
        )
        let captionToTables = tabPaired.captionToBodies
        let assignedTables = tabPaired.assignedBodies

        for (cIdx, cap) in tabCaptions.enumerated() {
            let matched = captionToTables[cIdx] ?? []
            let otherFloats = tabCaptions.enumerated().filter { $0.offset != cIdx }.map(\.element.rect)
                + tables.enumerated().filter { !matched.contains($0.offset) }.map(\.element.rect)
                + figures.map(\.rect) + figCaptions.map(\.rect)
            var primaryRect: CGRect
            var maxConf = cap.confidence
            if !matched.isEmpty {
                primaryRect = tables[matched[0]].rect
                for tIdx in matched { primaryRect = primaryRect.union(tables[tIdx].rect); maxConf = max(maxConf, tables[tIdx].confidence) }
            } else if let vectorTable = synthesizeFallbackTableBodyRect(below: cap.rect, cleanLines: cleanLines, vectorPathRects: vectorPathRects, barriersBelow: otherFloats + proseAndTitleBoxes.map(\.rect) + hardExclusions, upBounds: upBounds) {
                primaryRect = vectorTable
            } else { continue }

            let fullCapRect = growCaptionChain(seedRect: cap.rect, kind: .table, cleanLines: cleanLines, stopBelowAt: [primaryRect] + proseAndTitleBoxes.map(\.rect)).rect
            for vRect in vectorPathRects where vRect.height <= 4.0 && vRect.width >= primaryRect.width * 0.55 {
                if vRect.minY >= primaryRect.minY - 8.0 && vRect.maxY <= primaryRect.maxY + 8.0
                    && horizontalOverlapRatio(vRect, primaryRect) >= 0.55 && !Self.overlapsAny(vRect, zones: hardExclusions, minRatio: 0.15) {
                    primaryRect = primaryRect.union(vRect)
                }
            }
            let unionRect = attachTableFootnotes(to: primaryRect.union(fullCapRect), yoloFootnotes: tabFootnotes, cleanLines: cleanLines, tableBarriers: (tables + tabCaptions).map(\.rect), otherFloats: otherFloats)
            let finalized = finalizeFloatRect(rect: unionRect, vectorMustContain: unionRect, hardExclusions: hardExclusions, softExclusions: proseAndTitleBoxes.map(\.rect) + otherFloats, gray: gray, upBounds: upBounds, breathingPadPts: floatPad)
            units.append(makeUnit(kind: .table, numberToken: AcademicLayoutGrammar.extractFloatNumber(from: cap.extractedText, kind: .table), upUnion: finalized, upPrimary: primaryRect, upCaption: fullCapRect, confidence: maxConf, space: space, linesInUnit: allLines))
        }

        for (tIdx, tab) in tables.enumerated() where !assignedTables.contains(tIdx) {
            let fallback = findFallbackCaptionBlock(near: tab.rect, kind: .table, lines: cleanLines, upBounds: upBounds)
            let otherFloats = tables.enumerated().filter { $0.offset != tIdx }.map(\.element.rect) + tabCaptions.map(\.rect) + figures.map(\.rect) + figCaptions.map(\.rect)
            let seededUnion = fallback.map { tab.rect.union($0.rect) } ?? tab.rect
            let unionRect = attachTableFootnotes(to: seededUnion, yoloFootnotes: tabFootnotes, cleanLines: cleanLines, tableBarriers: (tables + tabCaptions).map(\.rect), otherFloats: otherFloats)
            let finalized = finalizeFloatRect(rect: unionRect, vectorMustContain: unionRect, hardExclusions: hardExclusions, softExclusions: proseAndTitleBoxes.map(\.rect), gray: gray, upBounds: upBounds, breathingPadPts: floatPad)
            units.append(makeUnit(kind: .table, numberToken: fallback?.numberToken, upUnion: finalized, upPrimary: tab.rect, upCaption: fallback?.rect, confidence: tab.confidence, space: space, linesInUnit: allLines))
        }

        units.append(contentsOf: assembleEquationsUsingInkBands(
            formulas: formulas, formulaTags: formulaTags,
            floatAndTitleBarriers: (figures + figCaptions + tables + tabCaptions + tabFootnotes + boxes.filter { $0.regionClass == .title }).map(\.rect),
            proseBoxes: boxes.filter { $0.regionClass == .plainText }.map(\.rect),
            cleanLines: cleanLines, hardExclusions: hardExclusions, gray: gray, space: space
        ))
        return units
    }

    private func makeUnit(
        kind: HoverPeekTargetKind, numberToken: String?, upUnion: CGRect, upPrimary: CGRect,
        upCaption: CGRect?, confidence: Float, space: UprightPageSpace, linesInUnit: [PDFTextLine]
    ) -> SemanticUnit {
        var displayRot = 0
        if space.rotation == 0 && kind == .table {
            let inside = linesInUnit.filter { !$0.rect.intersection(upPrimary).isNull }
            if inside.count >= 4 {
                let verticalCount = inside.filter { $0.rawRect.height > $0.rawRect.width * 1.85 && $0.rawRect.height >= 16.0 }.count
                if Double(verticalCount) / Double(inside.count) >= 0.60 { displayRot = 90 }
            }
        }
        let clamped = upUnion.intersection(space.uprightBounds)
        return SemanticUnit(kind: kind, numberToken: numberToken, unionRect: clamped.isNull ? upUnion : clamped, primaryRect: upPrimary, captionRect: upCaption, confidence: confidence, displayRotationDegrees: displayRot)
    }

    // MARK: - 5. Unified Single & Multi-Equation Ink-Band Valley Engine

    private struct EquationTagAnchor {
        let number: String
        let rect: CGRect
        let columnSlot: Int
        let colMinX: CGFloat
        let colMaxX: CGFloat
    }

    private func assembleEquationsUsingInkBands(
        formulas: [DetectedBox], formulaTags: [DetectedBox], floatAndTitleBarriers: [CGRect],
        proseBoxes: [CGRect], cleanLines: [PDFTextLine], hardExclusions: [CGRect],
        gray: LetterboxGrayscale, space: UprightPageSpace
    ) -> [SemanticUnit] {
        let upBounds = space.uprightBounds
        let leftProse = cleanLines.filter { $0.rect.maxX <= upBounds.midX + 10.0 && $0.rect.width >= upBounds.width * 0.28 }
        let rightProse = cleanLines.filter { $0.rect.minX >= upBounds.midX - 10.0 && $0.rect.width >= upBounds.width * 0.28 }
        let isTwoCol = leftProse.count >= 3 && rightProse.count >= 3

        let leftMinX = leftProse.map(\.rect.minX).sorted().dropFirst(leftProse.count / 6).first ?? 34.0
        let leftMaxX = leftProse.map(\.rect.maxX).sorted().reversed().dropFirst(leftProse.count / 6).first ?? (upBounds.midX - 8.0)
        let rightMinX = rightProse.map(\.rect.minX).sorted().dropFirst(rightProse.count / 6).first ?? (upBounds.midX + 8.0)
        let rightMaxX = rightProse.map(\.rect.maxX).sorted().reversed().dropFirst(rightProse.count / 6).first ?? (upBounds.maxX - 34.0)
        let fullLines = cleanLines.filter { $0.rect.width >= upBounds.width * 0.50 }
        let singleMinX = fullLines.map(\.rect.minX).sorted().first ?? leftMinX
        let singleMaxX = fullLines.map(\.rect.maxX).sorted().last ?? (isTwoCol ? rightMaxX : (upBounds.maxX - 42.0))

        var rawTags: [(num: String, rect: CGRect)] = []
        for tag in formulaTags where !Self.overlapsAny(tag.rect, zones: hardExclusions, minRatio: 0.20) {
            if let num = AcademicLayoutGrammar.extractEquationNumber(from: tag.extractedText) { rawTags.append((num, tag.rect)) }
        }
        for line in cleanLines where !floatAndTitleBarriers.contains(where: { !$0.intersection(line.rect).isNull }) {
            let nearLeftRight = isTwoCol && line.rect.maxX >= leftMaxX - 46.0 && line.rect.maxX <= upBounds.midX + 16.0
            let nearPageRight = line.rect.maxX >= (isTwoCol ? rightMaxX : singleMaxX) - 62.0
            guard nearLeftRight || nearPageRight,
                  let num = AcademicLayoutGrammar.extractEquationNumber(from: line.text) else { continue }
            let trimmed = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let overlapsYOLO = (formulas + formulaTags).contains {
                (abs($0.rect.midY - line.rect.midY) <= 18.0 && horizontalOverlapRatio($0.rect, line.rect) > 0.05)
                    || (abs($0.rect.midY - line.rect.midY) <= 14.0 && abs($0.rect.midX - line.rect.midX) <= upBounds.width * 0.45)
            }
            if trimmed.count <= 10 || AcademicLayoutGrammar.hasDisplayedMathSignature(trimmed) || overlapsYOLO {
                let tagW = min(line.rect.width, 32.0)
                let tight = CGRect(x: line.rect.maxX - tagW, y: line.rect.minY, width: tagW, height: line.rect.height)
                if !rawTags.contains(where: { $0.num == num && abs($0.rect.midY - tight.midY) <= 10.0 && abs($0.rect.maxX - tight.maxX) <= 45.0 }) {
                    rawTags.append((num, tight))
                }
            }
        }
        guard !rawTags.isEmpty else { return [] }

        let anchors: [EquationTagAnchor] = rawTags.map { item in
            let r = item.rect
            guard isTwoCol else {
                return EquationTagAnchor(number: item.num, rect: r, columnSlot: 2, colMinX: singleMinX, colMaxX: max(singleMaxX, r.maxX))
            }
            if r.maxX <= upBounds.midX + 16.0 {
                return EquationTagAnchor(number: item.num, rect: r, columnSlot: 0, colMinX: min(leftMinX, r.minX), colMaxX: max(leftMaxX, r.maxX))
            }
            let hasGutter = Self.findVerticalWhiteGutterX(
                yMin: max(10.0, r.midY - 20.0), yMax: min(upBounds.maxY - 10.0, r.midY + 24.0),
                xMin: upBounds.midX - 13.0, xMax: upBounds.midX + 13.0, minWhitePts: 4.5, inkThreshold: 246, gray: gray
            ) != nil
            let crossesCenter = formulas.contains {
                $0.rect.minX < upBounds.midX - 18.0 && $0.rect.maxX > upBounds.midX + 18.0
                    && min($0.rect.maxY, r.maxY + 12.0) - max($0.rect.minY, r.minY - 12.0) >= 4.0
            }
            let hasRightBodyInk: Bool = {
                let bL = gray.uprightXToCol(rightMinX), bR = gray.uprightXToCol(max(rightMinX + 6.0, r.minX - 6.0))
                guard bR > bL + 3 else { return false }
                let rA = gray.uprightYToRow(min(upBounds.maxY - 4.0, r.midY + 13.0))
                let rB = max(rA, gray.uprightYToRow(max(4.0, r.midY - 13.0)))
                var dark = 0
                for rr in rA...rB {
                    let base = rr * 1024
                    for cc in bL...bR where gray.pixels[base + cc] < 236 { dark += 1; if dark >= 16 { return true } }
                }
                return false
            }()
            return (hasGutter && !crossesCenter && hasRightBodyInk)
                ? EquationTagAnchor(number: item.num, rect: r, columnSlot: 1, colMinX: rightMinX, colMaxX: max(rightMaxX, r.maxX))
                : EquationTagAnchor(number: item.num, rect: r, columnSlot: 2, colMinX: leftMinX, colMaxX: max(rightMaxX, r.maxX))
        }

        let eqPad = Self.equationBreathingMarginPts
        var units: [SemanticUnit] = []

        for slot in [0, 1, 2] {
            let slotAnchors = anchors.filter { $0.columnSlot == slot }.sorted { $0.rect.midY > $1.rect.midY }
            guard !slotAnchors.isEmpty else { continue }
            let colMinX = slotAnchors.map(\.colMinX).min()!, colMaxX = slotAnchors.map(\.colMaxX).max()!
            let colFormulas = formulas.map(\.rect).filter { min($0.maxX, colMaxX) - max($0.minX, colMinX) >= 12.0 }

            var barriers: [CGRect] = cleanLines.compactMap { line in
                guard min(line.rect.maxX, colMaxX) - max(line.rect.minX, colMinX) >= 14.0,
                      !slotAnchors.contains(where: { abs($0.rect.midY - line.rect.midY) <= 5.5 }) else { return nil }
                let area = max(1.0, line.rect.width * line.rect.height)
                let inYOLO = colFormulas.contains { let i = $0.intersection(line.rect); return !i.isNull && (i.width * i.height) >= area * 0.28 }
                return AcademicLayoutGrammar.isProseOrWhereBarrierLine(line.text, lineRect: line.rect, colMinX: colMinX, colWidth: colMaxX - colMinX, insideYOLOFormula: inYOLO) ? line.rect : nil
            }
            barriers.append(contentsOf: proseBoxes.filter { p in
                min(p.maxX, colMaxX) - max(p.minX, colMinX) >= 16.0
                    && !slotAnchors.contains { p.maxY >= $0.rect.minY - 5.0 && p.minY <= $0.rect.maxY + 5.0 }
                    && !colFormulas.contains { let i = p.intersection($0); return !i.isNull && (i.width * i.height) >= max(1.0, $0.width * $0.height) * 0.25 }
            })
            barriers.append(contentsOf: floatAndTitleBarriers.filter { min($0.maxX, colMaxX) - max($0.minX, colMinX) >= 12.0 })
            barriers.append(contentsOf: hardExclusions.filter { min($0.maxX, colMaxX) - max($0.minX, colMinX) >= 6.0 })
            barriers.append(contentsOf: anchors.filter { slot == 2 ? ($0.columnSlot != 2) : ($0.columnSlot == 2) }
                .map { CGRect(x: colMinX, y: $0.rect.minY - 5.0, width: max(10.0, colMaxX - colMinX), height: $0.rect.height + 10.0) })

            var groups: [[EquationTagAnchor]] = []
            for anc in slotAnchors {
                if var last = groups.last, let prev = last.last,
                   !barriers.contains(where: { $0.midY < prev.rect.midY - 3.0 && $0.midY > anc.rect.midY + 3.0 }),
                   (prev.rect.minY - anc.rect.maxY <= 155.0) {
                    last.append(anc); groups[groups.count - 1] = last
                } else {
                    groups.append([anc])
                }
            }

            for group in groups {
                let topTag = group.first!, botTag = group.last!
                let ceilingY = barriers.filter { $0.minY >= topTag.rect.maxY - 1.0 }.map { $0.minY - 1.5 }.reduce(min(upBounds.maxY - 6.0, topTag.rect.maxY + 145.0), min)
                let floorY = barriers.filter { $0.maxY <= botTag.rect.minY + 1.0 }.map { $0.maxY + 1.5 }.reduce(max(upBounds.minY + 6.0, botTag.rect.minY - 105.0), max)
                guard ceilingY > floorY + 8.0 else { continue }

                let cLeft = gray.uprightXToCol(max(upBounds.minX, colMinX - 2.0))
                let cRight = max(cLeft + 4, gray.uprightXToCol(min(upBounds.maxX, colMaxX + 2.0)))
                let bands = Self.extractIndivisibleInkBands(rTop: gray.uprightYToRow(ceilingY), rBot: max(gray.uprightYToRow(ceilingY) + 2, gray.uprightYToRow(floorY)), cLeft: cLeft, cRight: cRight, gray: gray)
                guard !bands.isEmpty else { continue }

                let tagBands: [Int] = group.map { anc in
                    let tMid = gray.uprightYToRow(anc.rect.midY)
                    return bands.indices.min { i, j in
                        let d1 = tMid < bands[i].topRow ? (bands[i].topRow - tMid) : max(0, tMid - bands[i].botRow)
                        let d2 = tMid < bands[j].topRow ? (bands[j].topRow - tMid) : max(0, tMid - bands[j].botRow)
                        return d1 < d2
                    } ?? 0
                }

                let maxGapPx = max(5, Int((18.5 * gray.scale).rounded()))
                let maxYOLOGapPx = max(7, Int((27.0 * gray.scale).rounded()))
                func bridged(_ a: Int, _ b: Int) -> Bool {
                    let gap = bands[b].topRow - bands[a].botRow - 1
                    if gap <= maxGapPx { return true }
                    guard gap <= maxYOLOGapPx else { return false }
                    let yA = (gray.rowTopToUprightY(bands[a].topRow) + gray.rowBottomToUprightY(bands[a].botRow)) * 0.5
                    let yB = (gray.rowTopToUprightY(bands[b].topRow) + gray.rowBottomToUprightY(bands[b].botRow)) * 0.5
                    return colFormulas.contains { yA <= $0.maxY + 2.0 && yA >= $0.minY - 2.0 && yB <= $0.maxY + 2.0 && yB >= $0.minY - 2.0 }
                }

                let hasAboveFirst = tagBands.first! > 0 && bridged(tagBands.first! - 1, tagBands.first!)
                let hasBelowLast = tagBands.last! < bands.count - 1 && bridged(tagBands.last!, tagBands.last! + 1)
                let rightColThresh = cLeft + Int(Double(cRight - cLeft) * 0.58)

                var splitAfter: [Int] = []
                for k in 0..<(group.count - 1) {
                    let bA = tagBands[k], bB = tagBands[k + 1]
                    guard bB > bA + 1 else { splitAfter.append(bA); continue }
                    let yA = group[k].rect.midY, yB = group[k + 1].rect.midY
                    let singleFormulas = colFormulas.filter { !(yA <= $0.maxY + 4.0 && yA >= $0.minY - 4.0 && yB <= $0.maxY + 4.0 && yB >= $0.minY - 4.0) }
                    var bestCand = bA, bestScore = -1_000_000
                    for cand in bA..<bB {
                        var score = (bands[cand + 1].topRow - bands[cand].botRow - 1) * 2
                        if cand == bA && bands[bA].minCol >= rightColThresh { score += 45 }
                        if hasAboveFirst && !hasBelowLast && cand == bA { score += 18 }
                        else if !hasAboveFirst && hasBelowLast && cand == bB - 1 { score += 18 }
                        let vMid = (gray.rowBottomToUprightY(bands[cand].botRow) + gray.rowTopToUprightY(bands[cand + 1].topRow)) * 0.5
                        score += singleFormulas.contains { vMid < $0.maxY - 2.0 && vMid > $0.minY + 2.0 } ? -28 : 16
                        if score > bestScore { bestScore = score; bestCand = cand }
                    }
                    splitAfter.append(bestCand)
                }

                for k in group.indices {
                    let minB = (k == 0) ? 0 : min(bands.count - 1, splitAfter[k - 1] + 1)
                    let maxB = max(minB, (k == group.count - 1) ? (bands.count - 1) : splitAfter[k])
                    let seedB = min(max(minB, tagBands[k]), maxB)
                    var firstB = seedB, lastB = seedB
                    while firstB > minB && bridged(firstB - 1, firstB) { firstB -= 1 }
                    while lastB < maxB && bridged(lastB, lastB + 1) { lastB += 1 }

                    let rawTopY = gray.rowTopToUprightY(bands[firstB].topRow)
                    let rawBotY = gray.rowBottomToUprightY(bands[lastB].botRow)
                    let topCapY = (group.count > 1 && firstB > 0) ? (rawTopY + gray.rowBottomToUprightY(bands[firstB - 1].botRow)) * 0.5 : ceilingY
                    let botCapY = (group.count > 1 && lastB + 1 < bands.count) ? (rawBotY + gray.rowTopToUprightY(bands[lastB + 1].topRow)) * 0.5 : floorY

                    let uMaxY = min(topCapY, rawTopY + eqPad), uMinY = max(botCapY, rawBotY - eqPad)
                    let uMinX = max(upBounds.minX, colMinX - eqPad), uMaxX = min(upBounds.maxX, colMaxX + eqPad)
                    let eqRect = hardClipAgainstNoise(rect: CGRect(x: uMinX, y: uMinY, width: max(24.0, uMaxX - uMinX), height: max(14.0, uMaxY - uMinY)), hardExclusions: hardExclusions, upBounds: upBounds)
                    units.append(makeUnit(kind: .equation, numberToken: group[k].number, upUnion: eqRect, upPrimary: eqRect, upCaption: group[k].rect, confidence: 0.96, space: space, linesInUnit: cleanLines))
                }
            }
        }
        return units
    }

    private static func extractIndivisibleInkBands(rTop: Int, rBot: Int, cLeft: Int, cRight: Int, gray: LetterboxGrayscale) -> [InkBand] {
        guard rBot >= rTop, cRight > cLeft else { return [] }
        let minSepRuleRun = max(18, Int(Double(cRight - cLeft + 1) * 0.42))
        let mergeGapPx = max(2, Int((3.0 * gray.scale).rounded()))
        let lookRows = max(3, Int((4.2 * gray.scale).rounded()))
        let rowSpan = rBot - rTop + 1
        var rowCounts = [Int](repeating: 0, count: rowSpan)
        var rowMinCols = [Int](repeating: cRight, count: rowSpan)
        var rowMaxCols = [Int](repeating: cLeft, count: rowSpan)

        for r in rTop...rBot {
            let base = r * 1024
            var dark = 0, run = 0, maxRun = 0, maxRunEnd = cLeft, firstDark = cRight, lastDark = cLeft
            for c in cLeft...cRight {
                if gray.pixels[base + c] < 236 {
                    dark += 1
                    if c < firstDark { firstDark = c }
                    if c > lastDark { lastDark = c }
                    run += 1
                    if run > maxRun { maxRun = run; maxRunEnd = c }
                } else { run = 0 }
            }
            if maxRun >= minSepRuleRun && dark >= minSepRuleRun {
                let runStart = max(cLeft, maxRunEnd - maxRun + 1)
                func hasNearbyInk(_ range: Range<Int>) -> Bool {
                    var cnt = 0
                    for rr in range {
                        let b = rr * 1024
                        for c in runStart...maxRunEnd where gray.pixels[b + c] < 232 { cnt += 1; if cnt >= 3 { return true } }
                    }
                    return false
                }
                if hasNearbyInk(max(0, r - lookRows)..<r) && hasNearbyInk((r + 1)..<min(1024, r + lookRows + 1)) {
                    rowCounts[r - rTop] = dark; rowMinCols[r - rTop] = firstDark; rowMaxCols[r - rTop] = lastDark
                }
            } else if dark >= 2 {
                rowCounts[r - rTop] = dark; rowMinCols[r - rTop] = firstDark; rowMaxCols[r - rTop] = lastDark
            }
        }

        var rawBands: [InkBand] = [], r = rTop
        while r <= rBot {
            let cnt = rowCounts[r - rTop]
            if cnt > 0 {
                var b = r, sum = cnt, minC = rowMinCols[r - rTop], maxC = rowMaxCols[r - rTop]
                while b + 1 <= rBot && rowCounts[b + 1 - rTop] > 0 {
                    b += 1; sum += rowCounts[b - rTop]
                    minC = min(minC, rowMinCols[b - rTop]); maxC = max(maxC, rowMaxCols[b - rTop])
                }
                if sum >= 4 { rawBands.append(InkBand(topRow: r, botRow: b, minCol: minC, maxCol: maxC, totalInk: sum)) }
                r = b + 1
            } else { r += 1 }
        }
        guard rawBands.count > 1 else { return rawBands }
        var merged: [InkBand] = [rawBands[0]]
        for nxt in rawBands.dropFirst() {
            let prev = merged[merged.count - 1]
            if (nxt.topRow - prev.botRow - 1) <= mergeGapPx {
                merged[merged.count - 1] = InkBand(topRow: prev.topRow, botRow: nxt.botRow, minCol: min(prev.minCol, nxt.minCol), maxCol: max(prev.maxCol, nxt.maxCol), totalInk: prev.totalInk + nxt.totalInk)
            } else { merged.append(nxt) }
        }
        return merged
    }

    // MARK: - 6. Hard-Noise Subtraction, Vector Anchor Conservation & Breathing Margin

    private func attachTableFootnotes(
        to seededRect: CGRect,
        yoloFootnotes: [DetectedBox],
        cleanLines: [PDFTextLine],
        tableBarriers: [CGRect],
        otherFloats: [CGRect]
    ) -> CGRect {
        var result = seededRect
        var attached = Set<Int>(), changed = true
        while changed {
            changed = false
            for (fnIdx, fn) in yoloFootnotes.enumerated() where !attached.contains(fnIdx) {
                let gap = result.minY - fn.rect.maxY
                if gap >= -22.0 && gap <= 42.0 && horizontalOverlapRatio(result, fn.rect) >= 0.18,
                   !tableBarriers.contains(where: { $0.midY < result.minY && $0.midY > fn.rect.maxY && horizontalOverlapRatio(result, $0) >= 0.25 }) {
                    result = result.union(fn.rect)
                    attached.insert(fnIdx)
                    changed = true
                }
            }
        }
        var started = false, lastMinY = result.minY
        let below = cleanLines.filter { $0.rect.maxY <= result.minY + 3.0 && horizontalOverlapRatio($0.rect, result) >= 0.15 }.sorted { $0.rect.maxY > $1.rect.maxY }
        for line in below {
            let gap = lastMinY - line.rect.maxY
            if gap > (started ? 7.5 : 14.0) || gap < -line.rect.height { break }
            if otherFloats.contains(where: { !$0.intersection(line.rect).isNull }) { break }
            let t = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !started {
                guard AcademicLayoutGrammar.matches(AcademicLayoutGrammar.footnotePrefixRegex, in: t) else { break }
                started = true
            } else if line.rect.height >= 9.8 && AcademicLayoutGrammar.plainAlphabeticWordCount(t) >= 8 && gap > 4.5 {
                break
            }
            result = result.union(line.rect)
            lastMinY = min(lastMinY, line.rect.minY)
        }
        return result
    }

    private func hardClipAgainstNoise(rect: CGRect, hardExclusions: [CGRect], upBounds: CGRect) -> CGRect {
        var minX = max(upBounds.minX, rect.minX), maxX = min(upBounds.maxX, rect.maxX)
        var minY = max(upBounds.minY, rect.minY), maxY = min(upBounds.maxY, rect.maxY)
        for hx in hardExclusions {
            let hOv = min(maxX, hx.maxX) - max(minX, hx.minX), vOv = min(maxY, hx.maxY) - max(minY, hx.minY)
            if hOv > 2.0 && hx.midY > (minY + maxY) * 0.5 && hx.minY > minY + 12.0 { maxY = min(maxY, hx.minY - 1.8) }
            if hOv > 2.0 && hx.midY < (minY + maxY) * 0.5 && hx.maxY < maxY - 12.0 { minY = max(minY, hx.maxY + 1.8) }
            if vOv > 2.0 && hx.maxX <= upBounds.minX + 56.0 && hx.maxX < maxX - 16.0 && hx.midX < (minX + maxX) * 0.5 { minX = max(minX, hx.maxX + 1.8) }
            if vOv > 2.0 && hx.minX >= upBounds.maxX - 56.0 && hx.minX > minX + 16.0 && hx.midX > (minX + maxX) * 0.5 { maxX = min(maxX, hx.minX - 1.8) }
        }
        return CGRect(x: minX, y: minY, width: max(10.0, maxX - minX), height: max(10.0, maxY - minY))
    }

    private func finalizeFloatRect(
        rect: CGRect, vectorMustContain: CGRect, hardExclusions: [CGRect], softExclusions: [CGRect],
        gray: LetterboxGrayscale, upBounds: CGRect, breathingPadPts: CGFloat
    ) -> CGRect {
        let clipped = hardClipAgainstNoise(rect: rect, hardExclusions: hardExclusions, upBounds: upBounds)
        let safeMustContain = hardClipAgainstNoise(rect: vectorMustContain, hardExclusions: hardExclusions, upBounds: upBounds)

        var ceilY = upBounds.maxY, floorY = upBounds.minY, leftFloorX = upBounds.minX, rightCeilX = upBounds.maxX
        func tightenBounds(against box: CGRect, minOverlap: CGFloat, tol: CGFloat, marginY: CGFloat, marginX: CGFloat) {
            if min(clipped.maxX, box.maxX) - max(clipped.minX, box.minX) > minOverlap {
                if box.minY >= clipped.maxY - tol { ceilY = min(ceilY, box.minY - marginY) }
                if box.maxY <= clipped.minY + tol { floorY = max(floorY, box.maxY + marginY) }
            }
            if min(clipped.maxY, box.maxY) - max(clipped.minY, box.minY) > minOverlap {
                if box.maxX <= clipped.minX + tol { leftFloorX = max(leftFloorX, box.maxX + marginX) }
                if box.minX >= clipped.maxX - tol { rightCeilX = min(rightCeilX, box.minX - marginX) }
            }
        }
        for hx in hardExclusions { tightenBounds(against: hx, minOverlap: 2.0, tol: 2.0, marginY: 1.8, marginX: 1.8) }
        for sx in softExclusions {
            let inter = clipped.intersection(sx)
            if inter.isNull || (inter.width * inter.height) <= (sx.width * sx.height * 0.22) {
                tightenBounds(against: sx, minOverlap: 6.0, tol: 2.5, marginY: 2.2, marginX: 2.0)
            }
        }

        var rTop = gray.uprightYToRow(min(ceilY, clipped.maxY))
        var rBot = max(rTop, gray.uprightYToRow(max(floorY, clipped.minY)))
        var cLeft = gray.uprightXToCol(max(leftFloorX, clipped.minX))
        var cRight = max(cLeft, gray.uprightXToCol(min(rightCeilX, clipped.maxX)))

        func rowInk(_ r: Int, _ cA: Int, _ cB: Int) -> Bool {
            let base = r * 1024
            for c in cA...cB where gray.pixels[base + c] < 240 { return true }
            return false
        }
        func colInk(_ c: Int, _ rA: Int, _ rB: Int) -> Bool {
            for r in rA...rB where gray.pixels[r * 1024 + c] < 240 { return true }
            return false
        }
        func nudge(_ cur: Int, limit: Int, delta: Int, maxSteps: Int, probe: (Int) -> Bool) -> Int {
            var pos = cur, steps = 0
            while (delta < 0 ? pos > limit : pos < limit) && steps < maxSteps {
                let p1 = pos + delta, p2 = pos + 2 * delta
                let hit1 = (delta < 0 ? p1 >= limit : p1 <= limit) && probe(p1)
                let hit2 = (delta < 0 ? p2 >= limit : p2 <= limit) && probe(p2)
                guard probe(pos) || hit1 || hit2 else { break }
                pos += delta; steps += 1
            }
            return pos
        }

        let maxNudgeY = max(5, Int((75.0 * gray.scale).rounded()))
        let maxNudgeX = max(8, Int((230.0 * gray.scale).rounded()))
        rTop = nudge(rTop, limit: gray.uprightYToRow(ceilY), delta: -1, maxSteps: maxNudgeY) { rowInk($0, cLeft, cRight) }
        rBot = nudge(rBot, limit: gray.uprightYToRow(floorY), delta: 1, maxSteps: maxNudgeY) { rowInk($0, cLeft, cRight) }
        cLeft = nudge(cLeft, limit: gray.uprightXToCol(leftFloorX), delta: -1, maxSteps: maxNudgeX) { colInk($0, rTop, rBot) }
        cRight = nudge(cRight, limit: gray.uprightXToCol(rightCeilX), delta: 1, maxSteps: maxNudgeX) { colInk($0, rTop, rBot) }

        guard let tight = HoverPeekGeometry.tightInkPixelBounds(
            pixels: gray.pixels, stride: 1024, rows: rTop...rBot, cols: cLeft...cRight, threshold: 245
        ) else { return clipped }

        let finalMinX = max(leftFloorX, min(safeMustContain.minX, gray.colToUprightX(tight.left)) - breathingPadPts)
        let finalMaxX = min(rightCeilX, max(safeMustContain.maxX, gray.colToUprightX(tight.right + 1)) + breathingPadPts)
        let finalMaxY = min(ceilY, max(safeMustContain.maxY, gray.rowTopToUprightY(tight.top)) + breathingPadPts)
        let finalMinY = max(floorY, min(safeMustContain.minY, gray.rowBottomToUprightY(tight.bot)) - breathingPadPts)
        return CGRect(x: finalMinX, y: finalMinY, width: max(12.0, finalMaxX - finalMinX), height: max(12.0, finalMaxY - finalMinY)).intersection(upBounds)
    }

    // MARK: - 7. Single-Page & O(1) Document-Wide Target Resolution

    public func resolveSmartCrop(
        on page: PDFPage, targetPoint: CGPoint?, kind: HoverPeekTargetKind,
        baseNumber: String?, targetNumber: String?, displayLabel: String?,
        requireExactNumberMatch: Bool = false, allowVectorOnlyWhenDetached: Bool = false
    ) -> HoverPeekCropResult? {
        guard kind.isHoverPeekEnabled,
              let index = layoutIndex(for: page, allowDetachedVectorFallback: allowVectorOnlyWhenDetached) else { return nil }
        let candidates = index.semanticUnits.filter { $0.kind == kind }
        guard !candidates.isEmpty else { return nil }

        let desiredNumber = kind.preferredLookupNumber(baseNumber: baseNumber, targetNumber: targetNumber, fallbackLabel: displayLabel)
        let space = UprightPageSpace(rawBounds: index.rawPageBounds, rotation: index.pageRotation)
        let validPoint = space.clampedUprightPoint(fromRaw: targetPoint)

        func matchesNumber(_ tok: String, _ des: String) -> Bool {
            if tok.caseInsensitiveCompare(des) == .orderedSame { return true }
            return kind != .equation
                && HoverPeekLinkClassifier.stripSubpanelSuffix(tok)
                    .caseInsensitiveCompare(HoverPeekLinkClassifier.stripSubpanelSuffix(des)) == .orderedSame
        }

        var chosenUnit: SemanticUnit?
        if let desired = desiredNumber {
            let exact = candidates.filter { $0.numberToken.map { matchesNumber($0, desired) } ?? false }
            if exact.count == 1 {
                chosenUnit = exact[0]
            } else if exact.count > 1 {
                chosenUnit = validPoint != nil
                    ? exact.min { distanceToUnit($0, point: validPoint!) < distanceToUnit($1, point: validPoint!) }
                    : exact.max { $0.confidence < $1.confidence }
            }
        }
        if chosenUnit == nil && !requireExactNumberMatch {
            if let pt = validPoint {
                let compatible = candidates.filter { unit in
                    guard let desired = desiredNumber, let tok = unit.numberToken else { return true }
                    return matchesNumber(tok, desired)
                }
                if let best = compatible.min(by: { distanceToUnit($0, point: pt) < distanceToUnit($1, point: pt) }) {
                    let maxAllowed = kind == .equation ? 85.0 : max(index.pageBounds.width, index.pageBounds.height) * 0.45
                    if distanceToUnit(best, point: pt) <= maxAllowed || (candidates.count == 1 && compatible.count == 1) {
                        chosenUnit = best
                    }
                }
            } else if candidates.count == 1 && desiredNumber == nil {
                chosenUnit = candidates[0]
            }
        }
        guard let unit = chosenUnit else { return nil }
        let anchorY = unit.captionRect?.midY ?? validPoint?.y ?? unit.unionRect.midY
        let distFromTop = max(0, min(unit.unionRect.height, unit.unionRect.maxY - anchorY))
        return HoverPeekCropResult(
            cropRect: unit.unionRect,
            focusRatioFromTop: unit.unionRect.height > 0 ? distFromTop / unit.unionRect.height : 0.25,
            targetKind: kind, displayLabel: displayLabel, isValidTarget: true,
            displayRotationDegrees: unit.displayRotationDegrees
        )
    }

    private func documentAnchorIndex(for document: PDFDocument) -> DocumentAnchorIndex {
        let docID = ObjectIdentifier(document), total = document.pageCount
        cacheLock.lock()
        if let existing = docAnchorCache[docID], existing.pageCount == total {
            cacheLock.unlock()
            return existing
        }
        cacheLock.unlock()

        var formalMap: [String: [Int]] = [:]
        for pIdx in 0..<total {
            guard let text = document.page(at: pIdx)?.string, !text.isEmpty else { continue }
            for rawLine in text.split(whereSeparator: \.isNewline) {
                let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
                if line.isEmpty { continue }
                let entry: String? = {
                    if let f = AcademicLayoutGrammar.formalCaptionHeader(line, kind: .figure) { return "figure:\(f.uppercased())" }
                    if let t = AcademicLayoutGrammar.formalCaptionHeader(line, kind: .table) { return "table:\(t.uppercased())" }
                    if let e = AcademicLayoutGrammar.extractEquationNumber(from: line) { return "equation:\(e.uppercased())" }
                    return nil
                }()
                if let key = entry, !(formalMap[key]?.contains(pIdx) ?? false) {
                    formalMap[key, default: []].append(pIdx)
                }
            }
        }

        let built = DocumentAnchorIndex(pageCount: total, formalPagesByKey: formalMap)
        cacheLock.lock()
        docAnchorCache[docID] = built
        if !docAnchorOrder.contains(docID) {
            docAnchorOrder.append(docID)
            if docAnchorOrder.count > 16 { docAnchorCache.removeValue(forKey: docAnchorOrder.removeFirst()) }
        }
        cacheLock.unlock()
        return built
    }

    public func resolveTargetAcrossDocument(
        in document: PDFDocument, preferredPageIndex: Int, preferredPoint: CGPoint?,
        kind: HoverPeekTargetKind, baseNumber: String?, targetNumber: String?, displayLabel: String?
    ) -> (pageIndex: Int, crop: HoverPeekCropResult)? {
        let totalPages = document.pageCount
        guard totalPages > 0, kind.isHoverPeekEnabled else { return nil }
        let clampedPref = max(0, min(totalPages - 1, preferredPageIndex))
        let desiredNum = kind.preferredLookupNumber(baseNumber: baseNumber, targetNumber: targetNumber)

        if let rawNum = desiredNum {
            let normNum = (kind == .equation ? rawNum : HoverPeekLinkClassifier.stripSubpanelSuffix(rawNum)).uppercased()
            let anchorIdx = documentAnchorIndex(for: document)
            let key = "\(kind.rawValue):\(normNum)"
            var evaluated = Set<Int>()

            if let formalPages = anchorIdx.formalPagesByKey[key], !formalPages.isEmpty {
                for pIdx in formalPages.sorted(by: { abs($0 - clampedPref) < abs($1 - clampedPref) }) {
                    guard let page = document.page(at: pIdx) else { continue }
                    evaluated.insert(pIdx)
                    if let hit = HoverPeekGeometry.computeSmartCropExactNumber(
                        forPage: page, destinationPoint: pIdx == clampedPref ? preferredPoint : nil,
                        kind: kind, baseNumber: baseNumber, targetNumber: targetNumber, displayLabel: displayLabel
                    ) { return (pIdx, hit) }
                }
            }

            var proximityOrder: [Int] = [clampedPref]
            for delta in 1..<totalPages {
                if clampedPref + delta < totalPages { proximityOrder.append(clampedPref + delta) }
                if clampedPref - delta >= 0 { proximityOrder.append(clampedPref - delta) }
            }
            let hasFormalAnchor = !(anchorIdx.formalPagesByKey[key]?.isEmpty ?? true)
            for pIdx in proximityOrder where !evaluated.contains(pIdx) {
                guard let page = document.page(at: pIdx) else { continue }
                if cachedLayout(for: page) == nil {
                    let pageStr = page.string ?? ""
                    if !pageStr.isEmpty {
                        if hasFormalAnchor { continue }
                        guard pageStr.uppercased().contains(normNum) else { continue }
                    }
                }
                if let hit = HoverPeekGeometry.computeSmartCropExactNumber(
                    forPage: page, destinationPoint: pIdx == clampedPref ? preferredPoint : nil,
                    kind: kind, baseNumber: baseNumber, targetNumber: targetNumber, displayLabel: displayLabel
                ) { return (pIdx, hit) }
            }
        } else if let prefPage = document.page(at: clampedPref),
                  let exactHit = HoverPeekGeometry.computeSmartCropExactNumber(
                      forPage: prefPage, destinationPoint: preferredPoint,
                      kind: kind, baseNumber: baseNumber, targetNumber: targetNumber, displayLabel: displayLabel
                  ) {
            return (clampedPref, exactHit)
        }

        if let prefPage = document.page(at: clampedPref), preferredPoint != nil {
            let fallback = HoverPeekGeometry.computeSmartCrop(
                forPage: prefPage, destinationPoint: preferredPoint,
                linkText: displayLabel, exactLinkText: displayLabel
            )
            if fallback.isValidTarget && fallback.targetKind.isHoverPeekEnabled {
                return (clampedPref, fallback)
            }
        }
        return nil
    }

    // MARK: - Geometric Helpers

    private func distanceToUnit(_ unit: SemanticUnit, point: CGPoint) -> CGFloat {
        [unit.unionRect, unit.captionRect, Optional(unit.primaryRect)].compactMap { $0 }.reduce(CGFloat.greatestFiniteMagnitude) { best, r in
            let dx: CGFloat = point.x < r.minX ? (r.minX - point.x) : max(0, point.x - r.maxX)
            let dy: CGFloat = point.y < r.minY ? (r.minY - point.y) : max(0, point.y - r.maxY)
            return min(best, hypot(dx * 0.65, dy))
        }
    }

    private func horizontalOverlapRatio(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let overlap = min(a.maxX, b.maxX) - max(a.minX, b.minX)
        return overlap > 0 ? overlap / max(1.0, min(a.width, b.width)) : 0
    }

    private func verticalOverlapRatio(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let overlap = min(a.maxY, b.maxY) - max(a.minY, b.minY)
        return overlap > 0 ? overlap / max(1.0, min(a.height, b.height)) : 0
    }

    private func findFallbackCaptionBlock(near bodyRect: CGRect, kind: HoverPeekTargetKind, lines: [PDFTextLine], upBounds: CGRect) -> (rect: CGRect, numberToken: String?)? {
        let searchZone = (kind == .figure)
            ? CGRect(x: max(upBounds.minX, bodyRect.minX - 36.0), y: max(upBounds.minY, bodyRect.minY - 155.0), width: min(upBounds.width, bodyRect.width + 72.0), height: 168.0)
            : CGRect(x: max(upBounds.minX, bodyRect.minX - 36.0), y: max(upBounds.minY, bodyRect.maxY - 16.0), width: min(upBounds.width, bodyRect.width + 72.0), height: 110.0)

        let nearby = lines.filter { !$0.rect.intersection(searchZone).isNull }.sorted { $0.rect.midY > $1.rect.midY }
        for line in nearby {
            if let num = AcademicLayoutGrammar.formalCaptionHeader(line.text, kind: kind) {
                let grown = growCaptionChain(seedRect: line.rect, seedText: line.text, kind: kind, number: num, cleanLines: nearby, stopBelowAt: [])
                return (grown.rect, num)
            }
        }
        return nil
    }
}
