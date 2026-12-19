import CoreGraphics
import CoreML
import CoreVideo
import Foundation
import PDFKit

/// Native Apple Neural Engine / GPU CoreML document layout detector powered by
/// MinerU's `DocLayout-YOLO (DocStructBench, 1024x1024)` architecture fused with
/// MinerU's (`magic-pdf` / `docvortex`) post-detection PDF Vector-Primitive & Column-Pure
/// Text-Span Snap Kernel and 1024x1024 grayscale ink-band geometry.
///
/// Packaged directly inside `Vellum.app/Contents/Resources/DocLayoutYOLO.mlmodelc`
/// so Vellum distributes as a 100% self-contained single-file macOS application (~26 MB).
public final class DocLayoutCoreMLEngine: @unchecked Sendable {
    public static let shared = DocLayoutCoreMLEngine()

    /// 10-class DocStructBench taxonomy from `opendatalab/DocLayout-YOLO`.
    public enum RegionClass: Int, Sendable, CaseIterable {
        case title = 0
        case plainText = 1
        case abandon = 2          // running headers, footers, page numbers, margin watermarks
        case figure = 3
        case figureCaption = 4
        case table = 5
        case tableCaption = 6
        case tableFootnote = 7
        case isolateFormula = 8
        case formulaCaption = 9
    }

    public struct DetectedBox: Sendable, Equatable {
        public let regionClass: RegionClass
        public let confidence: Float
        /// Bounding box in Upright Display Space (origin bottom-left, y up).
        public let rect: CGRect
        public let extractedText: String

        public init(regionClass: RegionClass, confidence: Float, rect: CGRect, extractedText: String = "") {
            self.regionClass = regionClass
            self.confidence = confidence
            self.rect = rect
            self.extractedText = extractedText
        }
    }

    public struct SemanticUnit: Sendable {
        public let kind: HoverPeekTargetKind
        public let numberToken: String?
        /// Bounding box in Upright Display Space (matching `PDFPage.draw(with: .cropBox)` output canvas).
        public let unionRect: CGRect
        public let primaryRect: CGRect
        public let captionRect: CGRect?
        public let confidence: Float
        /// Clockwise rotation in degrees (`0`, `90`, `180`, `270`) so 90° landscape tables display upright.
        public let displayRotationDegrees: Int
    }

    public struct PageLayoutIndex: Sendable {
        /// Upright Display Space bounds (matching `PDFPage.draw(with: .cropBox)` output canvas).
        public let pageBounds: CGRect
        /// Raw unrotated `.cropBox` bounds (matching `PDFDestination` & `PDFSelection.bounds(for:)`).
        public let rawPageBounds: CGRect
        public let pageRotation: Int
        public let boxes: [DetectedBox]
        public let semanticUnits: [SemanticUnit]
        public let inferenceMilliseconds: Double
    }

    private struct PDFTextLine {
        let text: String
        /// Bounding box in Upright Display Space.
        let rect: CGRect
        /// Raw width/height before upright normalization to detect sideways rotated glyphs.
        let rawRect: CGRect
    }

    private struct LetterboxGrayscale {
        let pixels: [UInt8]       // 1024 x 1024 top-down (row 0 = top of upright page)
        let uprightSize: CGSize
        let scale: CGFloat
        let padX: CGFloat
        let padY: CGFloat

        func uprightXToCol(_ ux: CGFloat) -> Int {
            let px = padX + ux * scale
            return max(0, min(1023, Int(px.rounded(.down))))
        }

        func colToUprightX(_ col: Int) -> CGFloat {
            (CGFloat(col) - padX) / scale
        }

        /// Upright `uy` (origin bottom-left) -> top-down bitmap row `0..1023`.
        func uprightYToRow(_ uy: CGFloat) -> Int {
            let py = padY + (uprightSize.height - uy) * scale
            return max(0, min(1023, Int(py.rounded(.down))))
        }

        func rowTopToUprightY(_ row: Int) -> CGFloat {
            uprightSize.height - (CGFloat(row) - padY) / scale
        }

        func rowBottomToUprightY(_ row: Int) -> CGFloat {
            uprightSize.height - (CGFloat(row + 1) - padY) / scale
        }
    }

    private static let inputDimension: Int = 1024
    private static let inputSize: CGFloat = 1024.0
    /// Comfortable 12.5pt breathing margin around Figures & Tables (strictly clamped against headers/footers/prose).
    public static let floatBreathingMarginPts: CGFloat = 12.5
    /// Comfortable 8.0pt breathing margin around Displayed Equations (strictly clamped to inter-equation valley midpoint).
    public static let equationBreathingMarginPts: CGFloat = 8.0

    private let modelLock = NSLock()
    private var loadedModel: MLModel?
    private var didAttemptLoad = false

    private let cacheLock = NSLock()
    private var pageCache: [String: PageLayoutIndex] = [:]
    private var pageOrder: [String] = []
    private let maxCachedPages: Int = 256
    private var pageComputeLocks: [String: NSLock] = [:]

    private init() {}

    public var isAvailable: Bool {
        resolveModel() != nil
    }

    public static func locateBundledModelURL() -> URL? {
        let fm = FileManager.default

        if let bundled = Bundle.main.url(forResource: "DocLayoutYOLO", withExtension: "mlmodelc"),
           fm.fileExists(atPath: bundled.path) {
            return bundled
        }

        let bundleResource = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Resources/DocLayoutYOLO.mlmodelc")
        if fm.fileExists(atPath: bundleResource.path) {
            return bundleResource
        }

        func resolveFromRepoRoot(_ root: URL) -> URL? {
            let directAssets = root.appendingPathComponent("assets/DocLayoutYOLO.mlmodelc")
            if fm.fileExists(atPath: directAssets.path) { return directAssets }
            let directTmp = root.appendingPathComponent("tmp/DocLayoutYOLO.mlmodelc")
            if fm.fileExists(atPath: directTmp.path) { return directTmp }
            let directRes = root.appendingPathComponent("Resources/DocLayoutYOLO.mlmodelc")
            if fm.fileExists(atPath: directRes.path) { return directRes }

            let archive = root.appendingPathComponent("assets/DocLayoutYOLO.mlmodelc.tar.gz")
            if fm.fileExists(atPath: archive.path) {
                let tmpDir = root.appendingPathComponent("tmp")
                try? fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
                proc.arguments = ["-xzf", archive.path, "-C", tmpDir.path]
                if (try? proc.run()) != nil {
                    proc.waitUntilExit()
                    if proc.terminationStatus == 0, fm.fileExists(atPath: directTmp.path) {
                        return directTmp
                    }
                }
            }
            return nil
        }

        if let execURL = Bundle.main.executableURL ?? CommandLine.arguments.first.map({ URL(fileURLWithPath: $0) }) {
            var dir = execURL.standardizedFileURL.deletingLastPathComponent()
            for _ in 0..<7 {
                if let hit = resolveFromRepoRoot(dir) {
                    return hit
                }
                let parent = dir.deletingLastPathComponent()
                if parent.path == dir.path { break }
                dir = parent
            }
        }

        let cwdRoot = URL(fileURLWithPath: fm.currentDirectoryPath)
        if let hit = resolveFromRepoRoot(cwdRoot) {
            return hit
        }

        return nil
    }

    private func resolveModel() -> MLModel? {
        modelLock.lock()
        defer { modelLock.unlock() }
        if didAttemptLoad {
            return loadedModel
        }
        didAttemptLoad = true
        guard let url = Self.locateBundledModelURL() else {
            return nil
        }
        let config = MLModelConfiguration()
        config.computeUnits = .all
        if let model = try? MLModel(contentsOf: url, configuration: config) {
            loadedModel = model
            return model
        }
        let cpuFallback = MLModelConfiguration()
        cpuFallback.computeUnits = .cpuAndGPU
        loadedModel = try? MLModel(contentsOf: url, configuration: cpuFallback)
        return loadedModel
    }

    private func cacheKey(for page: PDFPage) -> String {
        let pagePtr = Int(bitPattern: Unmanaged.passUnretained(page).toOpaque())
        let textLen = page.numberOfCharacters
        let box = page.bounds(for: .cropBox)
        let geomSig = "\(Int(box.width.rounded()))x\(Int(box.height.rounded()))#\(textLen)#\(page.rotation)"
        if let doc = page.document {
            let idx = doc.index(for: page)
            let docPtr = Int(bitPattern: Unmanaged.passUnretained(doc).toOpaque())
            if let url = doc.documentURL {
                return "\(url.path)#\(docPtr)#\(pagePtr)#\(idx)#\(geomSig)"
            }
            return "mem#\(docPtr)#\(pagePtr)#\(idx)#\(geomSig)"
        }
        return "page_\(pagePtr)#\(geomSig)"
    }

    public func cachedLayout(for page: PDFPage) -> PageLayoutIndex? {
        let key = cacheKey(for: page)
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return pageCache[key]
    }

    public func invalidateCache(for documentURL: URL? = nil) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let url = documentURL {
            let prefix = "\(url.path)#"
            pageCache = pageCache.filter { !$0.key.hasPrefix(prefix) }
            pageOrder.removeAll { $0.hasPrefix(prefix) }
        } else {
            pageCache.removeAll()
            pageOrder.removeAll()
        }
    }

    public func warmupModel() {
        _ = resolveModel()
    }

    // MARK: - Coordinate Space Mapping (Raw .cropBox <-> Upright Display Space)

    private static func uprightDimensions(rawBounds: CGRect, rotation: Int) -> CGSize {
        let rot = ((rotation % 360) + 360) % 360
        if rot == 90 || rot == 270 {
            return CGSize(width: rawBounds.height, height: rawBounds.width)
        }
        return CGSize(width: rawBounds.width, height: rawBounds.height)
    }

    private static func rawToUpright(_ r: CGRect, rawBounds: CGRect, rotation: Int) -> CGRect {
        let rot = ((rotation % 360) + 360) % 360
        let dxMin = r.minX - rawBounds.minX
        let dxMax = r.maxX - rawBounds.minX
        let dyMin = r.minY - rawBounds.minY
        let dyMax = r.maxY - rawBounds.minY
        switch rot {
        case 90:
            return CGRect(x: dyMin, y: rawBounds.width - dxMax, width: r.height, height: r.width)
        case 180:
            return CGRect(x: rawBounds.width - dxMax, y: rawBounds.height - dyMax, width: r.width, height: r.height)
        case 270:
            return CGRect(x: rawBounds.height - dyMax, y: dxMin, width: r.height, height: r.width)
        default:
            return CGRect(x: dxMin, y: dyMin, width: r.width, height: r.height)
        }
    }

    private static func uprightToRaw(_ u: CGRect, rawBounds: CGRect, rotation: Int) -> CGRect {
        let rot = ((rotation % 360) + 360) % 360
        switch rot {
        case 90:
            let rMinX = rawBounds.minX + (rawBounds.width - u.maxY)
            let rMinY = rawBounds.minY + u.minX
            return CGRect(x: rMinX, y: rMinY, width: u.height, height: u.width).intersection(rawBounds)
        case 180:
            let rMinX = rawBounds.minX + (rawBounds.width - u.maxX)
            let rMinY = rawBounds.minY + (rawBounds.height - u.maxY)
            return CGRect(x: rMinX, y: rMinY, width: u.width, height: u.height).intersection(rawBounds)
        case 270:
            let rMinX = rawBounds.minX + u.minY
            let rMinY = rawBounds.minY + (rawBounds.height - u.maxX)
            return CGRect(x: rMinX, y: rMinY, width: u.height, height: u.width).intersection(rawBounds)
        default:
            return CGRect(x: rawBounds.minX + u.minX, y: rawBounds.minY + u.minY, width: u.width, height: u.height)
                .intersection(rawBounds)
        }
    }

    private static func rawPointToUpright(_ pt: CGPoint, rawBounds: CGRect, rotation: Int) -> CGPoint {
        let r = CGRect(x: pt.x, y: pt.y, width: 0, height: 0)
        return rawToUpright(r, rawBounds: rawBounds, rotation: rotation).origin
    }

    // MARK: - MinerU Native CGPDFScanner Vector Path & Image XObject Stream Extractor

    private final class VectorStreamCollector {
        let rawBounds: CGRect
        let rotation: Int
        let upBounds: CGRect
        var ctmStack: [CGAffineTransform] = [.identity]
        var currentPath = CGMutablePath()
        var hasOpenSubpath = false
        var xObjectRects: [CGRect] = []
        var vectorBoxes: [CGRect] = []
        var xObjectResources: CGPDFDictionaryRef?

        init(rawBounds: CGRect, rotation: Int, upBounds: CGRect, xObjectResources: CGPDFDictionaryRef?) {
            self.rawBounds = rawBounds
            self.rotation = rotation
            self.upBounds = upBounds
            self.xObjectResources = xObjectResources
        }

        var ctm: CGAffineTransform {
            get { ctmStack.last ?? .identity }
            set {
                if ctmStack.isEmpty {
                    ctmStack = [newValue]
                } else {
                    ctmStack[ctmStack.count - 1] = newValue
                }
            }
        }

        func recordRawBox(_ rawBox: CGRect, isXObject: Bool) {
            guard rawBox.minX.isFinite, rawBox.minY.isFinite,
                  rawBox.width.isFinite, rawBox.height.isFinite,
                  rawBox.width >= 0.4 || rawBox.height >= 0.4 else { return }
            let clippedRaw = rawBox.insetBy(dx: -0.4, dy: -0.4).intersection(rawBounds)
            guard !clippedRaw.isNull, clippedRaw.width >= 0.5, clippedRaw.height >= 0.5 else { return }
            if clippedRaw.width >= rawBounds.width * 0.93 && clippedRaw.height >= rawBounds.height * 0.93 {
                return
            }
            let up = DocLayoutCoreMLEngine.rawToUpright(clippedRaw, rawBounds: rawBounds, rotation: rotation)
                .intersection(upBounds)
            guard !up.isNull, up.width >= 0.5, up.height >= 0.5 else { return }
            if isXObject {
                xObjectRects.append(up)
            } else {
                vectorBoxes.append(up)
            }
        }

        func flushPath(painted: Bool) {
            if painted && hasOpenSubpath && !currentPath.isEmpty {
                let b = currentPath.boundingBoxOfPath
                recordRawBox(b, isXObject: false)
            }
            currentPath = CGMutablePath()
            hasOpenSubpath = false
        }
    }

    nonisolated(unsafe) private static let pdfOperatorTable: CGPDFOperatorTableRef = {
        let tbl = CGPDFOperatorTableCreate()!
        func popReal(_ s: CGPDFScannerRef) -> CGFloat? {
            var v: CGPDFReal = 0
            return CGPDFScannerPopNumber(s, &v) ? CGFloat(v) : nil
        }

        CGPDFOperatorTableSetCallback(tbl, "q") { _, info in
            guard let info else { return }
            let col = Unmanaged<VectorStreamCollector>.fromOpaque(info).takeUnretainedValue()
            col.ctmStack.append(col.ctm)
        }
        CGPDFOperatorTableSetCallback(tbl, "Q") { _, info in
            guard let info else { return }
            let col = Unmanaged<VectorStreamCollector>.fromOpaque(info).takeUnretainedValue()
            if col.ctmStack.count > 1 { col.ctmStack.removeLast() }
        }
        CGPDFOperatorTableSetCallback(tbl, "cm") { s, info in
            guard let info,
                  let f = popReal(s), let e = popReal(s),
                  let d = popReal(s), let c = popReal(s),
                  let b = popReal(s), let a = popReal(s) else { return }
            let col = Unmanaged<VectorStreamCollector>.fromOpaque(info).takeUnretainedValue()
            let m = CGAffineTransform(a: a, b: b, c: c, d: d, tx: e, ty: f)
            col.ctm = m.concatenating(col.ctm)
        }

        CGPDFOperatorTableSetCallback(tbl, "m") { s, info in
            guard let info, let y = popReal(s), let x = popReal(s) else { return }
            let col = Unmanaged<VectorStreamCollector>.fromOpaque(info).takeUnretainedValue()
            col.currentPath.move(to: CGPoint(x: x, y: y), transform: col.ctm)
            col.hasOpenSubpath = true
        }
        CGPDFOperatorTableSetCallback(tbl, "l") { s, info in
            guard let info, let y = popReal(s), let x = popReal(s) else { return }
            let col = Unmanaged<VectorStreamCollector>.fromOpaque(info).takeUnretainedValue()
            if !col.hasOpenSubpath {
                col.currentPath.move(to: CGPoint(x: x, y: y), transform: col.ctm)
                col.hasOpenSubpath = true
            } else {
                col.currentPath.addLine(to: CGPoint(x: x, y: y), transform: col.ctm)
            }
        }
        CGPDFOperatorTableSetCallback(tbl, "c") { s, info in
            guard let info,
                  let y3 = popReal(s), let x3 = popReal(s),
                  let y2 = popReal(s), let x2 = popReal(s),
                  let y1 = popReal(s), let x1 = popReal(s) else { return }
            let col = Unmanaged<VectorStreamCollector>.fromOpaque(info).takeUnretainedValue()
            guard col.hasOpenSubpath else { return }
            col.currentPath.addCurve(
                to: CGPoint(x: x3, y: y3),
                control1: CGPoint(x: x1, y: y1),
                control2: CGPoint(x: x2, y: y2),
                transform: col.ctm
            )
        }
        CGPDFOperatorTableSetCallback(tbl, "re") { s, info in
            guard let info,
                  let h = popReal(s), let w = popReal(s),
                  let y = popReal(s), let x = popReal(s) else { return }
            let col = Unmanaged<VectorStreamCollector>.fromOpaque(info).takeUnretainedValue()
            col.currentPath.addRect(CGRect(x: x, y: y, width: w, height: h), transform: col.ctm)
            col.hasOpenSubpath = true
        }

        for op in ["S", "s", "f", "F", "f*", "B", "B*", "b", "b*"] {
            CGPDFOperatorTableSetCallback(tbl, op) { _, info in
                guard let info else { return }
                Unmanaged<VectorStreamCollector>.fromOpaque(info).takeUnretainedValue().flushPath(painted: true)
            }
        }
        CGPDFOperatorTableSetCallback(tbl, "n") { _, info in
            guard let info else { return }
            Unmanaged<VectorStreamCollector>.fromOpaque(info).takeUnretainedValue().flushPath(painted: false)
        }

        CGPDFOperatorTableSetCallback(tbl, "Do") { s, info in
            guard let info else { return }
            var namePtr: UnsafePointer<CChar>?
            guard CGPDFScannerPopName(s, &namePtr), let namePtr else { return }
            let col = Unmanaged<VectorStreamCollector>.fromOpaque(info).takeUnretainedValue()
            if let xObjs = col.xObjectResources {
                var streamRef: CGPDFStreamRef?
                if CGPDFDictionaryGetStream(xObjs, namePtr, &streamRef),
                   let streamRef,
                   let dict = CGPDFStreamGetDictionary(streamRef) {
                    var subtypePtr: UnsafePointer<CChar>?
                    if CGPDFDictionaryGetName(dict, "Subtype", &subtypePtr),
                       let subtypePtr {
                        let subtype = String(cString: subtypePtr)
                        if subtype == "Image" {
                            let unitBox = CGRect(x: 0, y: 0, width: 1, height: 1).applying(col.ctm)
                            col.recordRawBox(unitBox, isXObject: true)
                            return
                        } else if subtype == "Form" {
                            var bboxArr: CGPDFArrayRef?
                            if CGPDFDictionaryGetArray(dict, "BBox", &bboxArr),
                               let bboxArr, CGPDFArrayGetCount(bboxArr) == 4 {
                                var x0: CGPDFReal = 0, y0: CGPDFReal = 0, x1: CGPDFReal = 0, y1: CGPDFReal = 0
                                if CGPDFArrayGetNumber(bboxArr, 0, &x0),
                                   CGPDFArrayGetNumber(bboxArr, 1, &y0),
                                   CGPDFArrayGetNumber(bboxArr, 2, &x1),
                                   CGPDFArrayGetNumber(bboxArr, 3, &y1) {
                                    let rawForm = CGRect(x: min(x0, x1), y: min(y0, y1), width: abs(x1 - x0), height: abs(y1 - y0))
                                    let transformed = rawForm.applying(col.ctm)
                                    if transformed.width < col.rawBounds.width * 0.90 || transformed.height < col.rawBounds.height * 0.90 {
                                        col.recordRawBox(transformed, isXObject: true)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        return tbl
    }()

    private func extractPDFStreamPrimitives(
        from page: PDFPage,
        rawBounds: CGRect,
        rotation: Int,
        upBounds: CGRect,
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

        let collector = VectorStreamCollector(
            rawBounds: rawBounds,
            rotation: rotation,
            upBounds: upBounds,
            xObjectResources: xObjectDict
        )
        let contentStream = CGPDFContentStreamCreateWithPage(cgPage)
        defer { CGPDFContentStreamRelease(contentStream) }

        let unmanaged = Unmanaged.passUnretained(collector)
        let scanner = CGPDFScannerCreate(contentStream, Self.pdfOperatorTable, unmanaged.toOpaque())
        defer { CGPDFScannerRelease(scanner) }
        _ = CGPDFScannerScan(scanner)

        let cleanXObjs = collector.xObjectRects.filter { r in
            r.width >= 8.0 && r.height >= 8.0 && !Self.overlapsAny(r, zones: hardExclusions, minRatio: 0.25)
        }
        let cleanVectors = collector.vectorBoxes.filter { r in
            (r.width >= 2.0 || r.height >= 2.0) &&
                r.width <= upBounds.width * 0.94 &&
                r.height <= upBounds.height * 0.90 &&
                !Self.overlapsAny(r, zones: hardExclusions, minRatio: 0.25)
        }
        return (cleanXObjs, cleanVectors)
    }

    // MARK: - Main Page Layout Indexing

    public func layoutIndex(for page: PDFPage) -> PageLayoutIndex? {
        guard page.document != nil else { return nil }
        if let hit = cachedLayout(for: page) { return hit }
        guard let model = resolveModel() else { return nil }

        let key = cacheKey(for: page)
        let pageLock: NSLock = {
            cacheLock.lock()
            defer { cacheLock.unlock() }
            if let existing = pageComputeLocks[key] { return existing }
            let lock = NSLock()
            pageComputeLocks[key] = lock
            return lock
        }()

        pageLock.lock()
        defer {
            pageLock.unlock()
            cacheLock.lock()
            pageComputeLocks.removeValue(forKey: key)
            cacheLock.unlock()
        }

        if let hit = cachedLayout(for: page) { return hit }

        let t0 = CFAbsoluteTimeGetCurrent()
        let rawBounds = page.bounds(for: .cropBox)
        guard rawBounds.width > 30, rawBounds.height > 30 else { return nil }
        let pageRot = ((page.rotation % 360) + 360) % 360
        let upSize = Self.uprightDimensions(rawBounds: rawBounds, rotation: pageRot)
        let upBounds = CGRect(origin: .zero, size: upSize)

        let scale = min(Self.inputSize / upSize.width, Self.inputSize / upSize.height)
        let drawW = upSize.width * scale
        let drawH = upSize.height * scale
        let padX = (Self.inputSize - drawW) * 0.5
        let padY = (Self.inputSize - drawH) * 0.5

        let computedResult: ([DetectedBox], [SemanticUnit])? = autoreleasepool {
            guard let (pixelBuffer, grayMap) = renderLetterboxedPixelBufferAndGray(
                page: page,
                rawBounds: rawBounds,
                rotation: pageRot,
                upSize: upSize,
                scale: scale,
                padX: padX,
                padY: padY
            ) else {
                return nil
            }

            let predictionOutput: MLFeatureProvider? = {
                modelLock.lock()
                defer { modelLock.unlock() }
                guard let provider = try? MLDictionaryFeatureProvider(
                    dictionary: ["image": MLFeatureValue(pixelBuffer: pixelBuffer)]
                ) else { return nil }
                return try? model.prediction(from: provider)
            }()

            guard let output = predictionOutput,
                  let multiArray = output.featureValue(for: "predictions")?.multiArrayValue else {
                return nil
            }

            let rawBoxes = decodePredictions(
                multiArray: multiArray,
                upBounds: upBounds,
                scale: scale,
                padX: padX,
                padY: padY
            )

            let allLines = extractPDFTextLines(
                from: page,
                rawBounds: rawBounds,
                rotation: pageRot,
                upBounds: upBounds,
                gray: grayMap
            )
            let hardExclusions = buildHardNoiseExclusions(
                boxes: rawBoxes,
                lines: allLines,
                upBounds: upBounds,
                pageRotation: pageRot
            )
            let cleanLines = allLines.filter { !Self.overlapsAny($0.rect, zones: hardExclusions, minRatio: 0.25) }

            var enrichedBoxes = attachPDFText(
                to: rawBoxes,
                page: page,
                rawBounds: rawBounds,
                rotation: pageRot,
                cleanLines: cleanLines,
                hardExclusions: hardExclusions
            )
            enrichedBoxes = synthesizeMissingVectorCaptions(
                existingBoxes: enrichedBoxes,
                cleanLines: cleanLines,
                upBounds: upBounds
            )

            let streamPrimitives = extractPDFStreamPrimitives(
                from: page,
                rawBounds: rawBounds,
                rotation: pageRot,
                upBounds: upBounds,
                hardExclusions: hardExclusions
            )

            let builtUnits = assembleSemanticUnits(
                boxes: enrichedBoxes,
                cleanLines: cleanLines,
                allLines: allLines,
                hardExclusions: hardExclusions,
                xObjectRects: streamPrimitives.xObjects,
                vectorPathRects: streamPrimitives.vectorPaths,
                gray: grayMap,
                upBounds: upBounds,
                rawBounds: rawBounds,
                pageRotation: pageRot
            )
            return (enrichedBoxes, builtUnits)
        }

        guard let (enrichedBoxes, units) = computedResult else { return nil }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0

        let index = PageLayoutIndex(
            pageBounds: upBounds,
            rawPageBounds: rawBounds,
            pageRotation: pageRot,
            boxes: enrichedBoxes,
            semanticUnits: units,
            inferenceMilliseconds: elapsedMs
        )

        cacheLock.lock()
        if pageCache[key] == nil {
            pageOrder.append(key)
            if pageOrder.count > maxCachedPages, let oldest = pageOrder.first {
                pageOrder.removeFirst()
                pageCache.removeValue(forKey: oldest)
            }
        }
        pageCache[key] = index
        cacheLock.unlock()

        return index
    }

    // MARK: - 1. Upright Letterbox Rendering (1024x1024 BGRA + 1024x1024 Grayscale Map)

    private func renderLetterboxedPixelBufferAndGray(
        page: PDFPage,
        rawBounds: CGRect,
        rotation: Int,
        upSize: CGSize,
        scale: CGFloat,
        padX: CGFloat,
        padY: CGFloat
    ) -> (CVPixelBuffer, LetterboxGrayscale)? {
        let ioSurfaceAttrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ]
        var pbOut: CVPixelBuffer?
        var status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            Self.inputDimension,
            Self.inputDimension,
            kCVPixelFormatType_32BGRA,
            ioSurfaceAttrs as CFDictionary,
            &pbOut
        )
        if status != kCVReturnSuccess || pbOut == nil {
            status = CVPixelBufferCreate(
                kCFAllocatorDefault,
                Self.inputDimension,
                Self.inputDimension,
                kCVPixelFormatType_32BGRA,
                nil,
                &pbOut
            )
        }
        guard status == kCVReturnSuccess, let pb = pbOut else { return nil }

        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }

        guard let baseAddr = CVPixelBufferGetBaseAddress(pb) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pb)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

        guard let ctx = CGContext(
            data: baseAddr,
            width: Self.inputDimension,
            height: Self.inputDimension,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        let grayFill: CGFloat = 114.0 / 255.0
        ctx.setFillColor(red: grayFill, green: grayFill, blue: grayFill, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: Self.inputSize, height: Self.inputSize))

        let drawRect = CGRect(x: padX, y: padY, width: upSize.width * scale, height: upSize.height * scale)
        ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        ctx.fill(drawRect)

        ctx.saveGState()
        ctx.interpolationQuality = .high
        ctx.translateBy(x: padX, y: padY)
        ctx.scaleBy(x: scale, y: scale)
        if rotation == 0 {
            ctx.translateBy(x: -rawBounds.minX, y: -rawBounds.minY)
        }
        let prevAnnot = page.displaysAnnotations
        page.displaysAnnotations = false
        page.draw(with: .cropBox, to: ctx)
        page.displaysAnnotations = prevAnnot
        ctx.restoreGState()

        var grayPixels = [UInt8](repeating: 255, count: Self.inputDimension * Self.inputDimension)
        let rawBytes = baseAddr.assumingMemoryBound(to: UInt8.self)
        grayPixels.withUnsafeMutableBufferPointer { dst in
            for r in 0..<Self.inputDimension {
                let rowPtr = rawBytes + r * bytesPerRow
                let dstBase = r * Self.inputDimension
                for c in 0..<Self.inputDimension {
                    let p = c * 4
                    let b = Int(rowPtr[p])
                    let g = Int(rowPtr[p + 1])
                    let red = Int(rowPtr[p + 2])
                    dst[dstBase + c] = UInt8((red * 77 + g * 150 + b * 29) >> 8)
                }
            }
        }

        let grayMap = LetterboxGrayscale(
            pixels: grayPixels,
            uprightSize: upSize,
            scale: scale,
            padX: padX,
            padY: padY
        )
        return (pb, grayMap)
    }

    // MARK: - 2. Tensor Decoding & Class-Aware NMS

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

        let numChannels = shape[1]
        let numAnchors = shape[2]
        let strideC = strides[1]
        let strideN = strides[2]

        var candidates: [DetectedBox] = []
        candidates.reserveCapacity(36)

        let readValue: (Int, Int) -> Float
        switch multiArray.dataType {
        case .float32:
            let ptr = multiArray.dataPointer.assumingMemoryBound(to: Float32.self)
            readValue = { c, i in ptr[c * strideC + i * strideN] }
        case .float16:
            let ptr = multiArray.dataPointer.assumingMemoryBound(to: Float16.self)
            readValue = { c, i in Float(ptr[c * strideC + i * strideN]) }
        case .double:
            let ptr = multiArray.dataPointer.assumingMemoryBound(to: Double.self)
            readValue = { c, i in Float(ptr[c * strideC + i * strideN]) }
        default:
            return []
        }

        let maxClasses = min(10, numChannels - 4)
        for i in 0..<numAnchors {
            var bestClass = -1
            var bestScore: Float = 0.16
            for c in 0..<maxClasses {
                let s = readValue(4 + c, i)
                if s > bestScore {
                    bestScore = s
                    bestClass = c
                }
            }
            guard bestClass >= 0, let regionClass = RegionClass(rawValue: bestClass) else { continue }

            let minThresh: Float
            switch regionClass {
            case .figure, .table:
                minThresh = 0.22
            case .figureCaption, .tableCaption, .abandon:
                minThresh = 0.17
            case .tableFootnote, .isolateFormula, .formulaCaption:
                minThresh = 0.16
            case .plainText, .title:
                minThresh = 0.24
            }
            guard bestScore >= minThresh else { continue }

            let x1 = CGFloat(readValue(0, i))
            let y1 = CGFloat(readValue(1, i))
            let x2 = CGFloat(readValue(2, i))
            let y2 = CGFloat(readValue(3, i))
            guard x2 > x1 + 4.0, y2 > y1 + 4.0 else { continue }

            let uMinX = (x1 - padX) / scale
            let uMaxX = (x2 - padX) / scale
            let uMaxY = upBounds.maxY - (y1 - padY) / scale
            let uMinY = upBounds.maxY - (y2 - padY) / scale

            let clamped = CGRect(x: uMinX, y: uMinY, width: uMaxX - uMinX, height: uMaxY - uMinY)
                .intersection(upBounds)
            guard !clamped.isNull, clamped.width >= 5.0, clamped.height >= 4.5 else { continue }
            candidates.append(DetectedBox(regionClass: regionClass, confidence: bestScore, rect: clamped))
        }

        return suppressAndMergeDuplicates(candidates)
    }

    private func suppressAndMergeDuplicates(_ boxes: [DetectedBox]) -> [DetectedBox] {
        guard boxes.count > 1 else { return boxes }
        let sorted = boxes.sorted { $0.confidence > $1.confidence }
        var kept: [DetectedBox] = []

        for box in sorted {
            var mergedIntoExisting = false
            for idx in kept.indices {
                let existing = kept[idx]
                guard existing.regionClass == box.regionClass else { continue }
                let inter = existing.rect.intersection(box.rect)
                guard !inter.isNull else { continue }
                let interArea = inter.width * inter.height
                let areaA = existing.rect.width * existing.rect.height
                let areaB = box.rect.width * box.rect.height
                let minArea = max(1.0, min(areaA, areaB))
                let unionArea = max(1.0, areaA + areaB - interArea)
                let iou = interArea / unionArea
                let containment = interArea / minArea

                if iou > 0.48 || containment > 0.76 {
                    if box.confidence >= existing.confidence * 0.62 {
                        kept[idx] = DetectedBox(
                            regionClass: existing.regionClass,
                            confidence: existing.confidence,
                            rect: existing.rect.union(box.rect)
                        )
                    }
                    mergedIntoExisting = true
                    break
                }
            }
            if !mergedIntoExisting {
                kept.append(box)
            }
        }
        return kept
    }

    // MARK: - 3. Column-Pure Vector Text-Line Extraction & Hard Noise Exclusion

    private static func findVerticalWhiteGutterX(
        yMin: CGFloat,
        yMax: CGFloat,
        upBounds: CGRect,
        gray: LetterboxGrayscale
    ) -> CGFloat? {
        guard yMax > yMin + 1.5, upBounds.width >= 380, upBounds.width <= upBounds.height * 1.05 else {
            return nil
        }
        let rTop = gray.uprightYToRow(yMax)
        let rBot = max(rTop, gray.uprightYToRow(yMin))
        let cStart = gray.uprightXToCol(upBounds.width * 0.43)
        let cEnd = max(cStart + 2, gray.uprightXToCol(upBounds.width * 0.57))
        let minWhiteCols = max(2, Int((5.0 * gray.scale).rounded(.down)))

        var runStart = -1
        var bestStart = -1
        var bestLen = 0
        for c in cStart...cEnd {
            var hasInk = false
            for r in rTop...rBot where gray.pixels[r * 1024 + c] < 248 {
                hasInk = true
                break
            }
            if !hasInk {
                if runStart < 0 { runStart = c }
                let len = c - runStart + 1
                if len > bestLen {
                    bestLen = len
                    bestStart = runStart
                }
            } else {
                runStart = -1
            }
        }
        guard bestLen >= minWhiteCols, bestStart >= 0 else { return nil }
        let midCol = CGFloat(bestStart) + CGFloat(bestLen) * 0.5
        return (midCol - gray.padX) / gray.scale
    }

    private func extractPDFTextLines(
        from page: PDFPage,
        rawBounds: CGRect,
        rotation: Int,
        upBounds: CGRect,
        gray: LetterboxGrayscale
    ) -> [PDFTextLine] {
        guard let rawSelections = page.selection(for: rawBounds)?.selectionsByLine(),
              !rawSelections.isEmpty else {
            return []
        }

        func cleanString(_ raw: String?) -> String {
            guard let raw else { return "" }
            return raw
                .replacingOccurrences(of: "\u{00A0}", with: " ")
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
        }

        var rawFragments: [PDFTextLine] = []
        rawFragments.reserveCapacity(rawSelections.count + 16)

        for sel in rawSelections {
            let rawRect = sel.bounds(for: page).intersection(rawBounds)
            guard !rawRect.isNull, rawRect.width > 0.6, rawRect.height > 0.6 else { continue }
            let uRect = Self.rawToUpright(rawRect, rawBounds: rawBounds, rotation: rotation).intersection(upBounds)
            guard !uRect.isNull, uRect.width > 0.6, uRect.height > 1.0 else { continue }
            let cleaned = cleanString(sel.string)
            guard !cleaned.isEmpty else { continue }

            if rotation == 0,
               uRect.minX < upBounds.midX - 22.0,
               uRect.maxX > upBounds.midX + 22.0,
               let gutterX = Self.findVerticalWhiteGutterX(
                   yMin: max(upBounds.minY + 10.0, uRect.minY - 10.0),
                   yMax: min(upBounds.maxY - 10.0, uRect.maxY + 10.0),
                   upBounds: upBounds,
                   gray: gray
               ),
               uRect.minX < gutterX - 6.0,
               uRect.maxX > gutterX + 6.0 {
                let leftUp = CGRect(x: uRect.minX - 1.0, y: uRect.minY - 0.5, width: max(2.0, gutterX - uRect.minX), height: uRect.height + 1.0)
                let rightUp = CGRect(x: gutterX + 1.0, y: uRect.minY - 0.5, width: max(2.0, uRect.maxX - gutterX), height: uRect.height + 1.0)
                let leftRaw = Self.uprightToRaw(leftUp, rawBounds: rawBounds, rotation: rotation)
                let rightRaw = Self.uprightToRaw(rightUp, rawBounds: rawBounds, rotation: rotation)
                var didSplit = false
                if let lSel = page.selection(for: leftRaw) {
                    let lStr = cleanString(lSel.string)
                    let lrRaw = lSel.bounds(for: page).intersection(rawBounds)
                    let lrUp = Self.rawToUpright(lrRaw, rawBounds: rawBounds, rotation: rotation).intersection(upBounds)
                    if !lStr.isEmpty && !lrUp.isNull && lrUp.width > 0.6 && lrUp.maxX <= gutterX + 4.5 {
                        rawFragments.append(PDFTextLine(text: lStr, rect: lrUp, rawRect: lrRaw))
                        didSplit = true
                    }
                }
                if let rSel = page.selection(for: rightRaw) {
                    let rStr = cleanString(rSel.string)
                    let rrRaw = rSel.bounds(for: page).intersection(rawBounds)
                    let rrUp = Self.rawToUpright(rrRaw, rawBounds: rawBounds, rotation: rotation).intersection(upBounds)
                    if !rStr.isEmpty && !rrUp.isNull && rrUp.width > 0.6 && rrUp.minX >= gutterX - 4.5 {
                        rawFragments.append(PDFTextLine(text: rStr, rect: rrUp, rawRect: rrRaw))
                        didSplit = true
                    }
                }
                if didSplit { continue }
            }

            rawFragments.append(PDFTextLine(text: cleaned, rect: uRect, rawRect: rawRect))
        }

        guard rawFragments.count > 1 else { return rawFragments }

        let sorted = rawFragments.sorted {
            if abs($0.rect.midY - $1.rect.midY) > 3.8 {
                return $0.rect.midY > $1.rect.midY
            }
            return $0.rect.minX < $1.rect.minX
        }

        var merged: [PDFTextLine] = []
        merged.reserveCapacity(sorted.count)
        for frag in sorted {
            if let last = merged.last {
                let maxH = max(last.rect.height, frag.rect.height)
                let sameBaseline = abs(last.rect.midY - frag.rect.midY) <= max(3.4, maxH * 0.46)
                let hGap = frag.rect.minX - last.rect.maxX
                let crossesCenterGutter: Bool = {
                    guard last.rect.maxX <= upBounds.midX + 6.0 && frag.rect.minX >= upBounds.midX - 6.0 else {
                        return false
                    }
                    return Self.findVerticalWhiteGutterX(
                        yMin: max(upBounds.minY + 8.0, min(last.rect.minY, frag.rect.minY) - 8.0),
                        yMax: min(upBounds.maxY - 8.0, max(last.rect.maxY, frag.rect.maxY) + 8.0),
                        upBounds: upBounds,
                        gray: gray
                    ) != nil
                }()
                if sameBaseline && hGap >= -3.5 && hGap <= 10.5 && !crossesCenterGutter {
                    let combinedText = hGap > 1.1 ? (last.text + " " + frag.text) : (last.text + frag.text)
                    merged[merged.count - 1] = PDFTextLine(
                        text: combinedText,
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

    private func buildHardNoiseExclusions(
        boxes: [DetectedBox],
        lines: [PDFTextLine],
        upBounds: CGRect,
        pageRotation: Int
    ) -> [CGRect] {
        var hard: [CGRect] = boxes
            .filter { $0.regionClass == .abandon }
            .map(\.rect)

        let isLandscapeRotated = (pageRotation == 90 || pageRotation == 270)
        let topHeaderFloorY = upBounds.maxY - 58.0
        let bottomFooterCeilY = upBounds.minY + 45.0
        let pageNumberCeilY = upBounds.minY + 78.0

        var leftMarginNumbers: [CGRect] = []
        var rightMarginNumbers: [CGRect] = []

        for line in lines {
            let r = line.rect
            let t = line.text.trimmingCharacters(in: .whitespacesAndNewlines)

            let isOuterSideMargin = r.maxX <= 56.0 || r.minX >= upBounds.maxX - 56.0
            let isSidePageNum = t.range(of: #"^(?:S?\d{1,4}|[ivxlcdm]{1,5})$"#, options: [.regularExpression, .caseInsensitive]) != nil
            if isOuterSideMargin && r.width < 19.5 && (r.height > 22.0 || (isSidePageNum && (r.maxX <= 46.0 || r.minX >= upBounds.maxX - 46.0))) {
                hard.append(r)
                continue
            }

            if !isLandscapeRotated {
                let isCaptionHead = Self.isFormalCaptionHeaderLine(t, kind: .figure) != nil ||
                    Self.isFormalCaptionHeaderLine(t, kind: .table) != nil

                if !isCaptionHead && r.minY >= topHeaderFloorY && r.height < 19.5 {
                    hard.append(r)
                    continue
                }

                let isFootnoteStart = t.range(of: #"^(?:[\*\†\‡\§¶]|Note[s]?[:\.\s]|Source[s]?[:\.\s]|注[:：\s]|[a-d1-6][\s\.\)]|[1-6][A-Z])"#, options: .regularExpression) != nil
                let isStandalonePageNum = r.maxY <= pageNumberCeilY && r.height < 20.0 &&
                    t.range(of: #"^(?:S?\d{1,4}|[ivxlcdm]{1,5}|-\s*\d{1,4}\s*-|Page\s+\d+(?:\s+of\s+\d+)?)$"#, options: [.regularExpression, .caseInsensitive]) != nil
                if !isCaptionHead && !isFootnoteStart && (isStandalonePageNum || (r.maxY <= bottomFooterCeilY && r.height < 19.5)) {
                    hard.append(r)
                    continue
                }
            }

            if r.width < 22.0 && r.height < 16.0 && t.range(of: #"^\d{1,4}$"#, options: .regularExpression) != nil {
                if r.maxX <= 52.0 {
                    leftMarginNumbers.append(r)
                } else if r.minX >= upBounds.maxX - 52.0 {
                    rightMarginNumbers.append(r)
                }
            }
        }

        if leftMarginNumbers.count >= 4 {
            hard.append(contentsOf: leftMarginNumbers)
        }
        if rightMarginNumbers.count >= 4 {
            hard.append(contentsOf: rightMarginNumbers)
        }

        return hard
    }

    private static func overlapsAny(_ rect: CGRect, zones: [CGRect], minRatio: CGFloat) -> Bool {
        let area = max(1.0, rect.width * rect.height)
        for z in zones {
            let inter = rect.intersection(z)
            if !inter.isNull && (inter.width * inter.height) / area >= minRatio {
                return true
            }
        }
        return false
    }

    private func attachPDFText(
        to boxes: [DetectedBox],
        page: PDFPage,
        rawBounds: CGRect,
        rotation: Int,
        cleanLines: [PDFTextLine],
        hardExclusions: [CGRect]
    ) -> [DetectedBox] {
        return boxes.map { box in
            if box.regionClass == .abandon {
                return box
            }
            let isCaptionLike = [.figureCaption, .tableCaption, .tableFootnote, .formulaCaption].contains(box.regionClass)
            let expanded = box.rect.insetBy(dx: isCaptionLike ? -12.0 : -4.5, dy: -3.5)
            let matched = cleanLines.filter { line in
                let inter = expanded.intersection(line.rect)
                guard !inter.isNull else { return false }
                let lineArea = max(1.0, line.rect.width * line.rect.height)
                let boxOverlap = (inter.width * inter.height) / max(1.0, min(lineArea, box.rect.width * box.rect.height))
                if !isCaptionLike && line.rect.width > box.rect.width * 1.45 + 36.0 {
                    return false
                }
                return (inter.width * inter.height) / lineArea >= 0.28 || (isCaptionLike && boxOverlap >= 0.42 && inter.height >= line.rect.height * 0.45)
            }
            .sorted { a, b in
                if abs(a.rect.midY - b.rect.midY) > 4.0 { return a.rect.midY > b.rect.midY }
                return a.rect.minX < b.rect.minX
            }

            var joined = matched.map(\.text).joined(separator: " ")
            var refinedRect = box.rect

            if box.regionClass == .formulaCaption, joined.isEmpty {
                let rawTagBox = Self.uprightToRaw(box.rect.insetBy(dx: -3.5, dy: -2.0), rawBounds: rawBounds, rotation: rotation)
                if let sel = page.selection(for: rawTagBox),
                   let raw = sel.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !raw.isEmpty {
                    joined = raw
                    let sb = Self.rawToUpright(sel.bounds(for: page), rawBounds: rawBounds, rotation: rotation)
                    if !sb.isNull && sb.width < 68.0 && sb.height < 36.0 && !Self.overlapsAny(sb, zones: hardExclusions, minRatio: 0.20) {
                        refinedRect = refinedRect.union(sb)
                    }
                }
            }

            if isCaptionLike, !matched.isEmpty {
                for m in matched {
                    refinedRect = refinedRect.union(m.rect)
                }
            } else if box.regionClass == .table, !matched.isEmpty {
                for m in matched where m.rect.width <= box.rect.width + 24.0 {
                    refinedRect = refinedRect.union(m.rect)
                }
            }
            return DetectedBox(
                regionClass: box.regionClass,
                confidence: box.confidence,
                rect: refinedRect,
                extractedText: joined
            )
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

        let sortedLines = cleanLines.sorted {
            if abs($0.rect.midY - $1.rect.midY) > 3.8 { return $0.rect.midY > $1.rect.midY }
            return $0.rect.minX < $1.rect.minX
        }

        func isMidParagraphWrappedReference(_ cand: PDFTextLine) -> Bool {
            sortedLines.contains { prev in
                guard prev.rect.midY > cand.rect.midY + 1.0 else { return false }
                let vGap = prev.rect.minY - cand.rect.maxY
                guard vGap >= -1.8 && vGap <= max(6.2, cand.rect.height * 0.70) else { return false }
                guard abs(prev.rect.height - cand.rect.height) <= 1.1 else { return false }
                guard abs(prev.rect.minX - cand.rect.minX) <= 24.0 else { return false }
                let prevIsCap = Self.isFormalCaptionHeaderLine(prev.text, kind: .figure) != nil ||
                    Self.isFormalCaptionHeaderLine(prev.text, kind: .table) != nil
                if prevIsCap { return false }
                return Self.plainAlphabeticWordCount(prev.text) >= 3 || Self.cjkCount(prev.text) >= 5
            }
        }

        for line in sortedLines {
            let matchedKindAndNum: (kind: HoverPeekTargetKind, num: String)? = {
                if let n = Self.isFormalCaptionHeaderLine(line.text, kind: .figure) {
                    return (.figure, n)
                }
                if let n = Self.isFormalCaptionHeaderLine(line.text, kind: .table) {
                    return (.table, n)
                }
                return nil
            }()
            guard let (kind, num) = matchedKindAndNum else { continue }
            if isMidParagraphWrappedReference(line) { continue }
            let targetClass: RegionClass = (kind == .figure) ? .figureCaption : .tableCaption

            if let existingIdx = updated.firstIndex(where: {
                $0.regionClass == targetClass && !$0.rect.insetBy(dx: -8.0, dy: -5.0).intersection(line.rect).isNull
            }) {
                let old = updated[existingIdx]
                let mergedText = old.extractedText.isEmpty ? line.text : old.extractedText
                updated[existingIdx] = DetectedBox(
                    regionClass: old.regionClass,
                    confidence: old.confidence,
                    rect: old.rect.union(line.rect),
                    extractedText: mergedText
                )
                continue
            }

            if synthesizedCaps.contains(where: { !$0.rect.insetBy(dx: -4.0, dy: -4.0).intersection(line.rect).isNull }) {
                continue
            }

            var capLines: [PDFTextLine] = [line]
            var curRect = line.rect
            var lastMinY = line.rect.minY
            let isBareHeader = line.text.count <= 16
            var refH = line.rect.height
            let sameColBelow = sortedLines.filter {
                $0.rect.maxY < line.rect.maxY - 0.8 &&
                    (abs($0.rect.minX - line.rect.minX) <= 42.0 || abs($0.rect.midX - line.rect.midX) <= 46.0)
            }
            for (i, cand) in sameColBelow.enumerated() {
                let gap = lastMinY - cand.rect.maxY
                let maxGap = (i == 0 && isBareHeader) ? max(11.5, refH * 1.15) : max(7.2, refH * 0.82)
                if gap > maxGap || gap < -refH { break }
                if let otherF = Self.isFormalCaptionHeaderLine(cand.text, kind: .figure), otherF.caseInsensitiveCompare(num) != .orderedSame || kind != .figure {
                    break
                }
                if let otherT = Self.isFormalCaptionHeaderLine(cand.text, kind: .table), otherT.caseInsensitiveCompare(num) != .orderedSame || kind != .table {
                    break
                }
                if cand.rect.height > refH + 1.6 && !(i == 0 && isBareHeader) { break }
                if kind == .table, updated.contains(where: { $0.regionClass == .table && !$0.rect.intersection(cand.rect).isNull && !isBareHeader }) {
                    break
                }
                capLines.append(cand)
                curRect = curRect.union(cand.rect)
                lastMinY = min(lastMinY, cand.rect.minY)
                if i == 0 && isBareHeader { refH = cand.rect.height }
            }

            let joinedText = capLines.map(\.text).joined(separator: " ")
            synthesizedCaps.append(DetectedBox(
                regionClass: targetClass,
                confidence: 0.92,
                rect: curRect.intersection(upBounds),
                extractedText: joinedText
            ))
        }

        if !synthesizedCaps.isEmpty {
            updated.append(contentsOf: synthesizedCaps)
        }
        return stripCaptionOverlapsFromPlainText(boxes: updated)
    }

    private func stripCaptionOverlapsFromPlainText(boxes: [DetectedBox]) -> [DetectedBox] {
        let captionRects = boxes
            .filter { $0.regionClass == .figureCaption || $0.regionClass == .tableCaption }
            .map(\.rect)
        guard !captionRects.isEmpty else { return boxes }

        var cleaned: [DetectedBox] = []
        cleaned.reserveCapacity(boxes.count)
        for box in boxes {
            guard box.regionClass == .plainText else {
                cleaned.append(box)
                continue
            }
            var r = box.rect
            var dropEntirely = false
            for cap in captionRects {
                let inter = r.intersection(cap.insetBy(dx: -3.0, dy: -2.0))
                guard !inter.isNull else { continue }
                let boxArea = max(1.0, r.width * r.height)
                if (inter.width * inter.height) >= boxArea * 0.45 {
                    dropEntirely = true
                    break
                }
                if cap.midY > r.midY && cap.minY > r.minY + 10.0 {
                    r = CGRect(x: r.minX, y: r.minY, width: r.width, height: max(4.0, cap.minY - 2.5 - r.minY))
                } else if cap.midY < r.midY && r.maxY > cap.maxY + 10.0 {
                    let newMinY = cap.maxY + 2.5
                    r = CGRect(x: r.minX, y: newMinY, width: r.width, height: max(4.0, r.maxY - newMinY))
                }
            }
            if !dropEntirely && r.height >= 6.0 && r.width >= 10.0 {
                cleaned.append(DetectedBox(regionClass: .plainText, confidence: box.confidence, rect: r, extractedText: box.extractedText))
            }
        }
        return cleaned
    }

    // MARK: - 4. Semantic Unit Assembly

    private func coalesceAdjacentCaptions(_ captions: [DetectedBox], kind: HoverPeekTargetKind) -> [DetectedBox] {
        guard captions.count > 1 else { return captions }
        var list = captions.sorted { $0.rect.maxY > $1.rect.maxY }
        var mergedAny = true
        while mergedAny {
            mergedAny = false
            outer: for i in 0..<list.count {
                for j in (i + 1)..<list.count {
                    let a = list[i], b = list[j]
                    let hOverlap = horizontalOverlapRatio(a.rect, b.rect)
                    let leftAligned = abs(a.rect.minX - b.rect.minX) <= 32.0
                    guard hOverlap >= 0.42 || leftAligned else { continue }
                    let vGap = max(0, max(a.rect.minY - b.rect.maxY, b.rect.minY - a.rect.maxY))
                    guard vGap <= 11.5 else { continue }

                    let numA = Self.extractFloatNumber(from: a.extractedText, kind: kind)
                    let numB = Self.extractFloatNumber(from: b.extractedText, kind: kind)
                    if numA == nil || numB == nil || numA?.caseInsensitiveCompare(numB!) == .orderedSame {
                        let topFirst = a.rect.midY >= b.rect.midY ? [a.extractedText, b.extractedText] : [b.extractedText, a.extractedText]
                        let combinedText = topFirst.filter { !$0.isEmpty }.joined(separator: " ")
                        list[i] = DetectedBox(
                            regionClass: a.regionClass,
                            confidence: max(a.confidence, b.confidence),
                            rect: a.rect.union(b.rect),
                            extractedText: combinedText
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

    private func growFullVectorCaptionRect(
        seedRect: CGRect,
        cleanLines: [PDFTextLine],
        stopBelowAt rectsBelow: [CGRect]
    ) -> CGRect {
        var grown = seedRect
        let seedMatched = cleanLines.filter { line in
            let vInter = min(grown.maxY + 2.0, line.rect.maxY) - max(grown.minY - 2.0, line.rect.minY)
            guard vInter >= min(grown.height, line.rect.height) * 0.42 else { return false }
            return horizontalOverlapRatio(line.rect, grown) >= 0.35 || abs(line.rect.minX - grown.minX) <= 24.0
        }
        for m in seedMatched {
            grown = grown.union(m.rect)
        }

        let candidates = cleanLines
            .filter { $0.rect.maxY <= grown.minY + 3.5 && (horizontalOverlapRatio($0.rect, grown) >= 0.30 || abs($0.rect.minX - grown.minX) <= 32.0) }
            .sorted { $0.rect.maxY > $1.rect.maxY }

        var lastMinY = grown.minY
        let refLines = seedMatched.isEmpty ? cleanLines.filter { !$0.rect.intersection(seedRect).isNull } : seedMatched
        let refHeight = refLines.map(\.rect.height).sorted().dropFirst(refLines.count / 2).first ?? 9.5

        for cand in candidates {
            let gap = lastMinY - cand.rect.maxY
            if gap > max(7.2, refHeight * 0.78) || gap < -refHeight { break }
            if abs(cand.rect.minX - grown.minX) > 40.0 && abs(cand.rect.midX - grown.midX) > 44.0 { break }
            if Self.isFormalCaptionHeaderLine(cand.text, kind: .figure) != nil ||
               Self.isFormalCaptionHeaderLine(cand.text, kind: .table) != nil {
                break
            }
            if cand.rect.height > refHeight + 1.5 { break }
            if rectsBelow.contains(where: { !$0.intersection(cand.rect).isNull }) { break }
            grown = grown.union(cand.rect)
            lastMinY = min(lastMinY, cand.rect.minY)
        }
        return grown
    }

    private func snapFigureToMinerUVectorPrimitives(
        primaryRect: CGRect,
        captionRect: CGRect?,
        cleanLines: [PDFTextLine],
        xObjectRects: [CGRect],
        vectorPathRects: [CGRect],
        barrierRects: [CGRect],
        upBounds: CGRect
    ) -> CGRect {
        var snapped = primaryRect

        func hitsBarrier(_ cand: CGRect) -> Bool {
            barrierRects.contains { b in
                let inter = cand.intersection(b)
                return !inter.isNull && (inter.width * inter.height) >= min(12.0, cand.width * cand.height * 0.15)
            }
        }

        for xRect in xObjectRects where xRect.width <= upBounds.width * 0.94 && xRect.height <= upBounds.height * 0.88 {
            if hitsBarrier(xRect) { continue }
            let inter = snapped.insetBy(dx: -8.0, dy: -8.0).intersection(xRect)
            if !inter.isNull {
                let xArea = max(1.0, xRect.width * xRect.height)
                if (inter.width * inter.height) >= xArea * 0.25 {
                    snapped = snapped.union(xRect)
                }
            }
        }

        for _ in 0..<2 {
            let searchWindow = snapped.insetBy(dx: -16.0, dy: -18.0).intersection(upBounds)
            for vRect in vectorPathRects {
                if vRect.height < 2.5 && vRect.width > snapped.width * 0.85 && (vRect.minY > snapped.maxY + 4.0 || vRect.maxY < (captionRect?.minY ?? snapped.minY) - 4.0) {
                    continue
                }
                guard searchWindow.contains(vRect) || (!snapped.insetBy(dx: -4.0, dy: -4.0).intersection(vRect).isNull && vRect.width <= snapped.width * 1.22 + 24.0 && vRect.height <= snapped.height * 1.18 + 24.0) else {
                    continue
                }
                if hitsBarrier(vRect) { continue }
                snapped = snapped.union(vRect)
            }
        }

        let bandMinY = min(snapped.minY - 26.0, captionRect?.maxY ?? (snapped.minY - 26.0))
        let bandMaxY = snapped.maxY + 20.0
        let bandMinX = max(upBounds.minX, min(snapped.minX, captionRect?.minX ?? snapped.minX) - 26.0)
        let bandMaxX = min(upBounds.maxX, max(snapped.maxX, captionRect?.maxX ?? snapped.maxX) + 26.0)
        let axisSearchZone = CGRect(x: bandMinX, y: bandMinY, width: max(10.0, bandMaxX - bandMinX), height: max(10.0, bandMaxY - bandMinY))

        for line in cleanLines {
            guard !axisSearchZone.intersection(line.rect).isNull else { continue }
            if let cap = captionRect, !cap.intersection(line.rect).isNull { continue }
            if hitsBarrier(line.rect) { continue }

            let t = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let betweenPlotAndCaption: Bool = {
                guard let cap = captionRect else { return false }
                return line.rect.minY >= cap.maxY - 3.0 && line.rect.maxY <= snapped.minY + 14.0 &&
                    horizontalOverlapRatio(line.rect, snapped.union(cap)) >= 0.25
            }()
            let plainWords = Self.plainAlphabeticWordCount(t)
            let isAxisOrPanelLabel = betweenPlotAndCaption ||
                (plainWords <= 4 && !Self.hasProseSentenceGrammar(t) && line.rect.width <= max(snapped.width * 0.85, 165.0)) ||
                (line.rawRect.height > line.rawRect.width * 1.6 && line.rect.width <= 26.0)

            if isAxisOrPanelLabel {
                snapped = snapped.union(line.rect)
            }
        }

        return snapped.intersection(upBounds)
    }

    private func assembleSemanticUnits(
        boxes: [DetectedBox],
        cleanLines: [PDFTextLine],
        allLines: [PDFTextLine],
        hardExclusions: [CGRect],
        xObjectRects: [CGRect],
        vectorPathRects: [CGRect],
        gray: LetterboxGrayscale,
        upBounds: CGRect,
        rawBounds: CGRect,
        pageRotation: Int
    ) -> [SemanticUnit] {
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
            let insideAnyFig = figures.contains { fBox in
                let inter = fBox.rect.intersection(pBox.rect)
                if !inter.isNull && (inter.width * inter.height) >= pArea * 0.35 { return true }
                let gapBelow = fBox.rect.minY - pBox.rect.maxY
                if pBox.regionClass == .plainText && pBox.rect.height < 22.0 && gapBelow >= -4.0 && gapBelow <= 22.0 &&
                   horizontalOverlapRatio(fBox.rect, pBox.rect) >= 0.30 &&
                   Self.plainAlphabeticWordCount(pBox.extractedText) <= 4 &&
                   !Self.hasProseSentenceGrammar(pBox.extractedText) {
                    return true
                }
                return false
            }
            return !insideAnyFig
        }

        let genuinelyCaptionedTableIndices: Set<Int> = Set(tables.indices.filter { tIdx in
            let tRect = tables[tIdx].rect
            let hasYOLOTabCap = tabCaptions.contains { cap in
                let aligned = horizontalOverlapRatio(tRect, cap.rect) >= 0.16 || abs(tRect.minX - cap.rect.minX) < 38.0
                let gapAbove = cap.rect.minY - tRect.maxY
                let gapBelow = tRect.minY - cap.rect.maxY
                return aligned && ((gapAbove >= -30.0 && gapAbove <= 130.0) || (gapBelow >= -24.0 && gapBelow <= 75.0))
            }
            if hasYOLOTabCap { return true }
            return findFallbackCaptionBlock(near: tRect, kind: .table, lines: cleanLines, upBounds: upBounds) != nil
        })

        var assignedFigures = Set<Int>()
        var absorbedTableIndices = Set<Int>()
        var captionToFigures: [Int: [Int]] = [:]

        for (fIdx, fig) in figures.enumerated() {
            var bestCapIdx: Int?
            var bestScore = CGFloat.greatestFiniteMagnitude
            for (cIdx, cap) in figCaptions.enumerated() {
                let hOverlap = horizontalOverlapRatio(fig.rect, cap.rect)
                let sameColOrSpan = hOverlap >= 0.18 ||
                    abs(fig.rect.midX - cap.rect.midX) < max(fig.rect.width, cap.rect.width) * 0.48 ||
                    abs(fig.rect.minX - cap.rect.minX) < 42.0
                guard sameColOrSpan else { continue }

                let gapBelow = fig.rect.minY - cap.rect.maxY
                let gapAbove = cap.rect.minY - fig.rect.maxY
                let vDist: CGFloat
                if gapBelow >= -32.0 && gapBelow <= upBounds.height * 0.86 {
                    let blockedByOtherCap = figCaptions.enumerated().contains { otherIdx, other in
                        guard otherIdx != cIdx else { return false }
                        return other.rect.midY < fig.rect.minY && other.rect.midY > cap.rect.maxY &&
                            horizontalOverlapRatio(fig.rect, other.rect) > 0.22
                    }
                    let blockedByProse = externalProseBoxes.contains { ex in
                        guard ex.rect.height >= 25.0 else { return false }
                        return ex.rect.minY >= cap.rect.maxY - 2.0 && ex.rect.maxY <= fig.rect.minY + 2.0 &&
                            horizontalOverlapRatio(fig.rect, ex.rect) > 0.35
                    }
                    if blockedByOtherCap || blockedByProse { continue }
                    vDist = max(0, gapBelow)
                } else if gapAbove >= -20.0 && gapAbove <= 80.0 {
                    let hasStandardFigAbove = figures.enumerated().contains { otherIdx, otherFig in
                        guard otherIdx != fIdx else { return false }
                        return (otherFig.rect.minY - cap.rect.maxY) >= -32.0 &&
                            (otherFig.rect.minY - cap.rect.maxY) <= upBounds.height * 0.86 &&
                            horizontalOverlapRatio(otherFig.rect, cap.rect) >= 0.18
                    }
                    if hasStandardFigAbove { continue }
                    vDist = max(0, gapAbove) + 50.0
                } else {
                    continue
                }

                let score = vDist + abs(fig.rect.midX - cap.rect.midX) * 0.18
                if score < bestScore {
                    bestScore = score
                    bestCapIdx = cIdx
                }
            }
            if let cIdx = bestCapIdx {
                captionToFigures[cIdx, default: []].append(fIdx)
                assignedFigures.insert(fIdx)
            }
        }

        var mergedNewSubpanel = true
        while mergedNewSubpanel {
            mergedNewSubpanel = false
            for (uIdx, uFig) in figures.enumerated() where !assignedFigures.contains(uIdx) {
                if findFallbackCaptionBlock(near: uFig.rect, kind: .figure, lines: cleanLines, upBounds: upBounds) != nil {
                    continue
                }
                var targetCapIdx: Int?
                var bestGap = CGFloat.greatestFiniteMagnitude
                for (cIdx, memberIndices) in captionToFigures {
                    for mIdx in memberIndices {
                        let mRect = figures[mIdx].rect
                        let vOverlap = verticalOverlapRatio(uFig.rect, mRect)
                        let hOverlap = horizontalOverlapRatio(uFig.rect, mRect)
                        let edgeGapX = max(0, max(uFig.rect.minX - mRect.maxX, mRect.minX - uFig.rect.maxX))
                        let edgeGapY = max(0, max(uFig.rect.minY - mRect.maxY, mRect.minY - uFig.rect.maxY))

                        let isSideBySideSibling = vOverlap >= 0.28 && edgeGapX <= 52.0
                        let isStackedSibling = hOverlap >= 0.28 && edgeGapY <= 48.0
                        guard isSideBySideSibling || isStackedSibling else { continue }

                        let bridge = uFig.rect.union(mRect)
                        let hasInterveningText = (externalProseBoxes + figCaptions).contains { blk in
                            let inter = bridge.intersection(blk.rect)
                            guard !inter.isNull else { return false }
                            let lowMaxX = min(uFig.rect.maxX, mRect.maxX), highMinX = max(uFig.rect.minX, mRect.minX)
                            let lowMaxY = min(uFig.rect.maxY, mRect.maxY), highMinY = max(uFig.rect.minY, mRect.minY)
                            let betweenX = isSideBySideSibling && highMinX > lowMaxX && blk.rect.midX > lowMaxX && blk.rect.midX < highMinX
                            let betweenY = isStackedSibling && highMinY > lowMaxY && blk.rect.midY > lowMaxY && blk.rect.midY < highMinY
                            return betweenX || betweenY
                        }
                        if hasInterveningText { continue }

                        let gap = edgeGapX + edgeGapY
                        if gap < bestGap {
                            bestGap = gap
                            targetCapIdx = cIdx
                        }
                    }
                }
                if let cIdx = targetCapIdx {
                    captionToFigures[cIdx, default: []].append(uIdx)
                    assignedFigures.insert(uIdx)
                    mergedNewSubpanel = true
                }
            }
        }

        for (cIdx, cap) in figCaptions.enumerated() {
            let matchedFigIndices = captionToFigures[cIdx] ?? []

            var fallbackGraphicRect: CGRect?
            if matchedFigIndices.isEmpty {
                let otherBarriers = externalProseBoxes.map(\.rect) +
                    figCaptions.enumerated().filter { $0.offset != cIdx }.map(\.element.rect) +
                    figures.map(\.rect) + tables.map(\.rect) + tabCaptions.map(\.rect) + hardExclusions
                let ceilAbove = otherBarriers
                    .filter { $0.minY >= cap.rect.maxY + 4.0 && horizontalOverlapRatio($0, cap.rect) >= 0.20 }
                    .map(\.minY)
                    .min() ?? (upBounds.maxY - 8.0)
                if ceilAbove > cap.rect.maxY + 24.0 {
                    let zone = CGRect(
                        x: max(upBounds.minX, cap.rect.minX - 24.0),
                        y: cap.rect.maxY + 1.0,
                        width: min(upBounds.width, cap.rect.width + 48.0),
                        height: ceilAbove - cap.rect.maxY - 2.0
                    ).intersection(upBounds)
                    let graphicPrims = (xObjectRects + vectorPathRects).filter {
                        zone.contains($0) || (!$0.intersection(zone).isNull && $0.minY >= cap.rect.maxY - 2.0 && $0.maxY <= ceilAbove + 2.0 && horizontalOverlapRatio($0, zone) >= 0.45)
                    }
                    if !graphicPrims.isEmpty {
                        let candidateGraphic = graphicPrims.dropFirst().reduce(graphicPrims[0]) { $0.union($1) }
                        if candidateGraphic.height >= 36.0 && candidateGraphic.width >= 55.0 {
                            fallbackGraphicRect = candidateGraphic
                        }
                    }
                }
            }

            guard !matchedFigIndices.isEmpty || fallbackGraphicRect != nil else { continue }

            var primaryRect = !matchedFigIndices.isEmpty ? figures[matchedFigIndices[0]].rect : fallbackGraphicRect!
            var maxConf = cap.confidence
            for fIdx in matchedFigIndices {
                primaryRect = primaryRect.union(figures[fIdx].rect)
                maxConf = max(maxConf, figures[fIdx].confidence)
            }

            var absorbedMore = true
            while absorbedMore {
                absorbedMore = false
                for (tIdx, tBox) in tables.enumerated() where !genuinelyCaptionedTableIndices.contains(tIdx) && !absorbedTableIndices.contains(tIdx) {
                    let hOv = horizontalOverlapRatio(tBox.rect, primaryRect)
                    let vOv = verticalOverlapRatio(tBox.rect, primaryRect)
                    let gapY = max(0, max(tBox.rect.minY - primaryRect.maxY, primaryRect.minY - tBox.rect.maxY))
                    let gapX = max(0, max(tBox.rect.minX - primaryRect.maxX, primaryRect.minX - tBox.rect.maxX))
                    guard (hOv >= 0.30 && gapY <= 44.0) || (vOv >= 0.30 && gapX <= 44.0) else { continue }
                    let lowMaxY = min(tBox.rect.maxY, primaryRect.maxY)
                    let highMinY = max(tBox.rect.minY, primaryRect.minY)
                    let blocked = highMinY > lowMaxY && externalProseBoxes.contains { blk in
                        blk.rect.midY > lowMaxY && blk.rect.midY < highMinY && horizontalOverlapRatio(blk.rect, primaryRect) >= 0.25
                    }
                    if !blocked {
                        primaryRect = primaryRect.union(tBox.rect)
                        absorbedTableIndices.insert(tIdx)
                        absorbedMore = true
                    }
                }
            }

            let cleanSoftProse = externalProseBoxes.map(\.rect).filter { pRect in
                let inter = primaryRect.intersection(pRect)
                return inter.isNull || (inter.width * inter.height) < max(1.0, pRect.width * pRect.height) * 0.35
            }
            let nonAbsorbedTables = tables.enumerated()
                .filter { !absorbedTableIndices.contains($0.offset) }
                .map(\.element.rect)
            let otherFloats = figCaptions.enumerated().filter { $0.offset != cIdx }.map(\.element.rect)
                + figures.enumerated().filter { !matchedFigIndices.contains($0.offset) }.map(\.element.rect)
                + nonAbsorbedTables + tabCaptions.map(\.rect)

            let fullCapRect = growFullVectorCaptionRect(
                seedRect: cap.rect,
                cleanLines: cleanLines,
                stopBelowAt: cleanSoftProse + otherFloats
            )

            primaryRect = snapFigureToMinerUVectorPrimitives(
                primaryRect: primaryRect,
                captionRect: fullCapRect,
                cleanLines: cleanLines,
                xObjectRects: xObjectRects,
                vectorPathRects: vectorPathRects,
                barrierRects: hardExclusions + cleanSoftProse + otherFloats,
                upBounds: upBounds
            )

            let unionRect = primaryRect.union(fullCapRect)

            let finalizedUp = finalizeFloatRect(
                rect: unionRect,
                vectorMustContain: fullCapRect.union(primaryRect),
                hardExclusions: hardExclusions,
                softExclusions: cleanSoftProse + otherFloats,
                gray: gray,
                upBounds: upBounds,
                breathingPadPts: Self.floatBreathingMarginPts
            )
            let numToken = Self.extractFloatNumber(from: cap.extractedText, kind: .figure)
            units.append(makeUnit(
                kind: .figure,
                numberToken: numToken,
                upUnion: finalizedUp,
                upPrimary: primaryRect,
                upCaption: fullCapRect,
                confidence: maxConf,
                rawBounds: rawBounds,
                pageRotation: pageRotation,
                linesInUnit: allLines
            ))
        }

        for (fIdx, fig) in figures.enumerated() where !assignedFigures.contains(fIdx) {
            var capRect: CGRect?
            var numToken: String?
            if let fallbackCap = findFallbackCaptionBlock(
                near: fig.rect,
                kind: .figure,
                lines: cleanLines,
                upBounds: upBounds
            ) {
                capRect = growFullVectorCaptionRect(
                    seedRect: fallbackCap.rect,
                    cleanLines: cleanLines,
                    stopBelowAt: externalProseBoxes.map(\.rect)
                )
                numToken = fallbackCap.numberToken
            }
            let otherFloats = figures.enumerated().filter { $0.offset != fIdx }.map(\.element.rect)
                + figCaptions.map(\.rect) + tables.map(\.rect) + tabCaptions.map(\.rect)
            let snappedPrimary = snapFigureToMinerUVectorPrimitives(
                primaryRect: fig.rect,
                captionRect: capRect,
                cleanLines: cleanLines,
                xObjectRects: xObjectRects,
                vectorPathRects: vectorPathRects,
                barrierRects: hardExclusions + externalProseBoxes.map(\.rect) + otherFloats,
                upBounds: upBounds
            )
            let unionRect = capRect.map { snappedPrimary.union($0) } ?? snappedPrimary
            let finalizedUp = finalizeFloatRect(
                rect: unionRect,
                vectorMustContain: unionRect,
                hardExclusions: hardExclusions,
                softExclusions: externalProseBoxes.map(\.rect) + otherFloats,
                gray: gray,
                upBounds: upBounds,
                breathingPadPts: Self.floatBreathingMarginPts
            )
            units.append(makeUnit(
                kind: .figure,
                numberToken: numToken,
                upUnion: finalizedUp,
                upPrimary: snappedPrimary,
                upCaption: capRect,
                confidence: fig.confidence,
                rawBounds: rawBounds,
                pageRotation: pageRotation,
                linesInUnit: allLines
            ))
        }

        var assignedTables = absorbedTableIndices
        var captionToTables: [Int: [Int]] = [:]
        for (tIdx, tab) in tables.enumerated() {
            var bestCapIdx: Int?
            var bestScore = CGFloat.greatestFiniteMagnitude
            for (cIdx, cap) in tabCaptions.enumerated() {
                let hOverlap = horizontalOverlapRatio(tab.rect, cap.rect)
                let aligned = hOverlap >= 0.16 ||
                    abs(tab.rect.minX - cap.rect.minX) < 38.0 ||
                    abs(tab.rect.midX - cap.rect.midX) < max(tab.rect.width, cap.rect.width) * 0.46
                guard aligned else { continue }

                let gapAbove = cap.rect.minY - tab.rect.maxY
                let gapBelow = tab.rect.minY - cap.rect.maxY
                let vDist: CGFloat
                if gapAbove >= -30.0 && gapAbove <= 130.0 {
                    let blocked = tabCaptions.enumerated().contains { otherIdx, other in
                        guard otherIdx != cIdx else { return false }
                        return other.rect.midY > tab.rect.maxY && other.rect.midY < cap.rect.minY &&
                            horizontalOverlapRatio(tab.rect, other.rect) > 0.20
                    }
                    if blocked { continue }
                    vDist = max(0, gapAbove)
                } else if gapBelow >= -24.0 && gapBelow <= 75.0 {
                    let hasStandardTableBelow = tables.enumerated().contains { otherIdx, otherTab in
                        guard otherIdx != tIdx else { return false }
                        return (cap.rect.minY - otherTab.rect.maxY) >= -30.0 &&
                            (cap.rect.minY - otherTab.rect.maxY) <= 130.0 &&
                            (horizontalOverlapRatio(otherTab.rect, cap.rect) >= 0.16 || abs(otherTab.rect.minX - cap.rect.minX) < 38.0)
                    }
                    if hasStandardTableBelow { continue }
                    vDist = max(0, gapBelow) + 32.0
                } else {
                    continue
                }
                let score = vDist + abs(tab.rect.minX - cap.rect.minX) * 0.15
                if score < bestScore {
                    bestScore = score
                    bestCapIdx = cIdx
                }
            }
            if let cIdx = bestCapIdx {
                captionToTables[cIdx, default: []].append(tIdx)
                assignedTables.insert(tIdx)
            }
        }

        for (cIdx, cap) in tabCaptions.enumerated() {
            let matchedTabIndices = captionToTables[cIdx] ?? []
            guard !matchedTabIndices.isEmpty else { continue }

            var primaryRect = tables[matchedTabIndices[0]].rect
            var maxConf = cap.confidence
            for tIdx in matchedTabIndices {
                primaryRect = primaryRect.union(tables[tIdx].rect)
                maxConf = max(maxConf, tables[tIdx].confidence)
            }

            let fullCapRect = growFullVectorCaptionRect(
                seedRect: cap.rect,
                cleanLines: cleanLines,
                stopBelowAt: [primaryRect] + proseAndTitleBoxes.map(\.rect)
            )
            for vRect in vectorPathRects where vRect.height <= 4.0 && vRect.width >= primaryRect.width * 0.55 {
                if vRect.minY >= primaryRect.minY - 8.0 && vRect.maxY <= primaryRect.maxY + 8.0 &&
                   horizontalOverlapRatio(vRect, primaryRect) >= 0.55 &&
                   !Self.overlapsAny(vRect, zones: hardExclusions, minRatio: 0.15) {
                    primaryRect = primaryRect.union(vRect)
                }
            }

            var unionRect = primaryRect.union(fullCapRect)

            var attachedFootnotes = Set<Int>()
            var changedFn = true
            while changedFn {
                changedFn = false
                for (fnIdx, fn) in tabFootnotes.enumerated() where !attachedFootnotes.contains(fnIdx) {
                    let gap = unionRect.minY - fn.rect.maxY
                    if gap >= -22.0 && gap <= 42.0 && horizontalOverlapRatio(unionRect, fn.rect) >= 0.18 {
                        let crossesOtherTable = (tables + tabCaptions).contains { other in
                            other.rect.midY < unionRect.minY && other.rect.midY > fn.rect.maxY &&
                                horizontalOverlapRatio(unionRect, other.rect) >= 0.25
                        }
                        if !crossesOtherTable {
                            unionRect = unionRect.union(fn.rect)
                            attachedFootnotes.insert(fnIdx)
                            changedFn = true
                        }
                    }
                }
            }
            unionRect = attachVectorTableFootnotes(
                to: unionRect,
                cleanLines: cleanLines,
                proseBoxes: proseAndTitleBoxes.map(\.rect),
                otherTableBoxes: tables.enumerated().filter { !matchedTabIndices.contains($0.offset) }.map(\.element.rect)
                    + tabCaptions.enumerated().filter { $0.offset != cIdx }.map(\.element.rect)
            )

            let otherFloatBoxes = tabCaptions.enumerated().filter { $0.offset != cIdx }.map(\.element.rect)
                + tables.enumerated().filter { !matchedTabIndices.contains($0.offset) }.map(\.element.rect)
                + figures.map(\.rect) + figCaptions.map(\.rect)
            let finalizedUp = finalizeFloatRect(
                rect: unionRect,
                vectorMustContain: unionRect,
                hardExclusions: hardExclusions,
                softExclusions: proseAndTitleBoxes.map(\.rect) + otherFloatBoxes,
                gray: gray,
                upBounds: upBounds,
                breathingPadPts: Self.floatBreathingMarginPts
            )
            let numToken = Self.extractFloatNumber(from: cap.extractedText, kind: .table)
            units.append(makeUnit(
                kind: .table,
                numberToken: numToken,
                upUnion: finalizedUp,
                upPrimary: primaryRect,
                upCaption: fullCapRect,
                confidence: maxConf,
                rawBounds: rawBounds,
                pageRotation: pageRotation,
                linesInUnit: allLines
            ))
        }

        for (tIdx, tab) in tables.enumerated() where !assignedTables.contains(tIdx) {
            var unionRect = tab.rect
            var capRect: CGRect?
            var numToken: String?
            if let fallbackCap = findFallbackCaptionBlock(
                near: tab.rect,
                kind: .table,
                lines: cleanLines,
                upBounds: upBounds
            ) {
                unionRect = unionRect.union(fallbackCap.rect)
                capRect = fallbackCap.rect
                numToken = fallbackCap.numberToken
            }
            for fn in tabFootnotes {
                let gap = unionRect.minY - fn.rect.maxY
                if gap >= -22.0 && gap <= 42.0 && horizontalOverlapRatio(unionRect, fn.rect) >= 0.18 {
                    unionRect = unionRect.union(fn.rect)
                }
            }
            let finalizedUp = finalizeFloatRect(
                rect: unionRect,
                vectorMustContain: unionRect,
                hardExclusions: hardExclusions,
                softExclusions: proseAndTitleBoxes.map(\.rect),
                gray: gray,
                upBounds: upBounds,
                breathingPadPts: Self.floatBreathingMarginPts
            )
            units.append(makeUnit(
                kind: .table,
                numberToken: numToken,
                upUnion: finalizedUp,
                upPrimary: tab.rect,
                upCaption: capRect,
                confidence: tab.confidence,
                rawBounds: rawBounds,
                pageRotation: pageRotation,
                linesInUnit: allLines
            ))
        }

        let equationUnits = assembleEquationsUsingInkBands(
            formulas: formulas,
            formulaTags: formulaTags,
            floatAndTitleBarriers: figures.map(\.rect) + figCaptions.map(\.rect) +
                tables.map(\.rect) + tabCaptions.map(\.rect) + tabFootnotes.map(\.rect) +
                boxes.filter { $0.regionClass == .title }.map(\.rect),
            proseBoxes: boxes.filter { $0.regionClass == .plainText }.map(\.rect),
            cleanLines: cleanLines,
            hardExclusions: hardExclusions,
            gray: gray,
            upBounds: upBounds,
            rawBounds: rawBounds,
            pageRotation: pageRotation
        )
        units.append(contentsOf: equationUnits)

        return units
    }

    private func makeUnit(
        kind: HoverPeekTargetKind,
        numberToken: String?,
        upUnion: CGRect,
        upPrimary: CGRect,
        upCaption: CGRect?,
        confidence: Float,
        rawBounds: CGRect,
        pageRotation: Int,
        linesInUnit: [PDFTextLine]
    ) -> SemanticUnit {
        var displayRot = 0
        if pageRotation == 0 && kind == .table {
            let inside = linesInUnit.filter { !$0.rect.intersection(upPrimary).isNull }
            if inside.count >= 4 {
                let verticalCount = inside.filter { $0.rawRect.height > $0.rawRect.width * 1.85 && $0.rawRect.height >= 16.0 }.count
                if Double(verticalCount) / Double(inside.count) >= 0.60 {
                    displayRot = 90
                }
            }
        }

        let clampedUnion = upUnion.intersection(CGRect(origin: .zero, size: Self.uprightDimensions(rawBounds: rawBounds, rotation: pageRotation)))
        return SemanticUnit(
            kind: kind,
            numberToken: numberToken,
            unionRect: clampedUnion.isNull ? upUnion : clampedUnion,
            primaryRect: upPrimary,
            captionRect: upCaption,
            confidence: confidence,
            displayRotationDegrees: displayRot
        )
    }

    // MARK: - 5. Equation Ink-Band & Pure-White-Valley Engine

    private struct EquationTagAnchor {
        let number: String
        let rect: CGRect
        let columnSlot: Int
        let colMinX: CGFloat
        let colMaxX: CGFloat
    }

    private func assembleEquationsUsingInkBands(
        formulas: [DetectedBox],
        formulaTags: [DetectedBox],
        floatAndTitleBarriers: [CGRect],
        proseBoxes: [CGRect],
        cleanLines: [PDFTextLine],
        hardExclusions: [CGRect],
        gray: LetterboxGrayscale,
        upBounds: CGRect,
        rawBounds: CGRect,
        pageRotation: Int
    ) -> [SemanticUnit] {
        let leftProseLines = cleanLines.filter { $0.rect.maxX <= upBounds.midX + 10.0 && $0.rect.width >= upBounds.width * 0.28 }
        let rightProseLines = cleanLines.filter { $0.rect.minX >= upBounds.midX - 10.0 && $0.rect.width >= upBounds.width * 0.28 }
        let isTwoColumnPage = leftProseLines.count >= 3 && rightProseLines.count >= 3

        let defaultLeftMinX = leftProseLines.map(\.rect.minX).sorted().dropFirst(leftProseLines.count / 6).first ?? 34.0
        let defaultLeftMaxX = leftProseLines.map(\.rect.maxX).sorted().reversed().dropFirst(leftProseLines.count / 6).first ?? (upBounds.midX - 8.0)
        let defaultRightMinX = rightProseLines.map(\.rect.minX).sorted().dropFirst(rightProseLines.count / 6).first ?? (upBounds.midX + 8.0)
        let defaultRightMaxX = rightProseLines.map(\.rect.maxX).sorted().reversed().dropFirst(rightProseLines.count / 6).first ?? (upBounds.maxX - 34.0)

        let fullLines = cleanLines.filter { $0.rect.width >= upBounds.width * 0.50 }
        let defaultSingleMinX = fullLines.map(\.rect.minX).sorted().first ?? defaultLeftMinX
        let defaultSingleMaxX = fullLines.map(\.rect.maxX).sorted().last ?? (isTwoColumnPage ? defaultRightMaxX : (upBounds.maxX - 42.0))

        var rawTags: [(num: String, rect: CGRect)] = []
        for tag in formulaTags {
            guard !Self.overlapsAny(tag.rect, zones: hardExclusions, minRatio: 0.20) else { continue }
            if let num = Self.extractEquationNumber(from: tag.extractedText) {
                rawTags.append((num, tag.rect))
            }
        }

        for line in cleanLines {
            if floatAndTitleBarriers.contains(where: { !$0.intersection(line.rect).isNull }) { continue }
            let nearLeftRight = isTwoColumnPage && line.rect.maxX >= defaultLeftMaxX - 46.0 && line.rect.maxX <= upBounds.midX + 16.0
            let nearPageRight = line.rect.maxX >= (isTwoColumnPage ? defaultRightMaxX : defaultSingleMaxX) - 62.0
            guard nearLeftRight || nearPageRight else { continue }
            let trimmed = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let lastCh = trimmed.last, lastCh == "." || lastCh == "," || lastCh == ";" || lastCh == ":" { continue }
            guard let num = Self.extractEquationNumber(from: trimmed) else { continue }

            let overlapsYOLOFormula = (formulas + formulaTags).contains {
                abs($0.rect.midY - line.rect.midY) <= 18.0 && horizontalOverlapRatio($0.rect, line.rect) > 0.05 ||
                (abs($0.rect.midY - line.rect.midY) <= 14.0 && abs($0.rect.midX - line.rect.midX) <= upBounds.width * 0.45)
            }
            if trimmed.count <= 10 || Self.hasDisplayedMathSignature(trimmed) || overlapsYOLOFormula {
                let tagW = min(line.rect.width, 32.0)
                let tightTagRect = CGRect(x: line.rect.maxX - tagW, y: line.rect.minY, width: tagW, height: line.rect.height)
                if !rawTags.contains(where: { $0.num == num && abs($0.rect.midY - tightTagRect.midY) <= 10.0 && abs($0.rect.maxX - tightTagRect.maxX) <= 45.0 }) {
                    rawTags.append((num, tightTagRect))
                }
            }
        }

        guard !rawTags.isEmpty else { return [] }

        var anchors: [EquationTagAnchor] = []
        for item in rawTags {
            let r = item.rect
            if isTwoColumnPage {
                if r.maxX <= upBounds.midX + 16.0 {
                    anchors.append(EquationTagAnchor(
                        number: item.num,
                        rect: r,
                        columnSlot: 0,
                        colMinX: min(defaultLeftMinX, r.minX),
                        colMaxX: max(defaultLeftMaxX, r.maxX)
                    ))
                } else {
                    let hasCenterGutter = Self.hasVerticalWhiteGutter(
                        yMin: max(10.0, r.midY - 20.0),
                        yMax: min(upBounds.maxY - 10.0, r.midY + 24.0),
                        xCenter: upBounds.midX,
                        gray: gray
                    )
                    let formulaCrossesFromLeft = formulas.contains { f in
                        f.rect.minX < upBounds.midX - 18.0 && f.rect.maxX > upBounds.midX + 18.0 &&
                            min(f.rect.maxY, r.maxY + 12.0) - max(f.rect.minY, r.minY - 12.0) >= 4.0
                    }
                    let hasRightColBodyInk: Bool = {
                        let bodyLeft = gray.uprightXToCol(defaultRightMinX)
                        let bodyRight = gray.uprightXToCol(max(defaultRightMinX + 6.0, r.minX - 6.0))
                        guard bodyRight > bodyLeft + 3 else { return false }
                        let rA = gray.uprightYToRow(min(upBounds.maxY - 4.0, r.midY + 13.0))
                        let rB = max(rA, gray.uprightYToRow(max(4.0, r.midY - 13.0)))
                        var dark = 0
                        for rr in rA...rB {
                            let base = rr * 1024
                            for cc in bodyLeft...bodyRight where gray.pixels[base + cc] < 236 {
                                dark += 1
                                if dark >= 16 { return true }
                            }
                        }
                        return false
                    }()
                    if hasCenterGutter && !formulaCrossesFromLeft && hasRightColBodyInk {
                        anchors.append(EquationTagAnchor(
                            number: item.num,
                            rect: r,
                            columnSlot: 1,
                            colMinX: defaultRightMinX,
                            colMaxX: max(defaultRightMaxX, r.maxX)
                        ))
                    } else {
                        anchors.append(EquationTagAnchor(
                            number: item.num,
                            rect: r,
                            columnSlot: 2,
                            colMinX: defaultLeftMinX,
                            colMaxX: max(defaultRightMaxX, r.maxX)
                        ))
                    }
                }
            } else {
                anchors.append(EquationTagAnchor(
                    number: item.num,
                    rect: r,
                    columnSlot: 2,
                    colMinX: defaultSingleMinX,
                    colMaxX: max(defaultSingleMaxX, r.maxX)
                ))
            }
        }

        let eqPad = Self.equationBreathingMarginPts
        var units: [SemanticUnit] = []
        for slot in [0, 1, 2] {
            let slotAnchors = anchors
                .filter { $0.columnSlot == slot }
                .sorted { $0.rect.midY > $1.rect.midY }
            guard !slotAnchors.isEmpty else { continue }

            let colMinX = slotAnchors.map(\.colMinX).min()!
            let colMaxX = slotAnchors.map(\.colMaxX).max()!

            let colFormulas = formulas.map(\.rect).filter { min($0.maxX, colMaxX) - max($0.minX, colMinX) >= 12.0 }

            var proseBarriersInCol: [CGRect] = cleanLines.compactMap { (line: PDFTextLine) -> CGRect? in
                let overlap = min(line.rect.maxX, colMaxX) - max(line.rect.minX, colMinX)
                guard overlap >= 14.0 else { return nil }
                if slotAnchors.contains(where: { abs($0.rect.midY - line.rect.midY) <= 5.5 }) {
                    return nil
                }
                let lineArea = max(1.0, line.rect.width * line.rect.height)
                let insideYOLOFormula = colFormulas.contains { fRect in
                    let inter = fRect.intersection(line.rect)
                    return !inter.isNull && (inter.width * inter.height) >= lineArea * 0.28
                }
                if Self.isProseOrWhereBarrierLine(
                    line.text,
                    lineRect: line.rect,
                    colMinX: colMinX,
                    colWidth: colMaxX - colMinX,
                    insideYOLOFormula: insideYOLOFormula
                ) {
                    return line.rect
                }
                return nil
            }
            let safeYOLOProse: [CGRect] = proseBoxes.filter { pRect in
                guard min(pRect.maxX, colMaxX) - max(pRect.minX, colMinX) >= 16.0 else { return false }
                let touchesTag = slotAnchors.contains { anc in
                    pRect.maxY >= anc.rect.minY - 5.0 && pRect.minY <= anc.rect.maxY + 5.0
                }
                if touchesTag { return false }
                let overlapsFormula = colFormulas.contains { fRect in
                    let inter = pRect.intersection(fRect)
                    return !inter.isNull && (inter.width * inter.height) >= max(1.0, fRect.width * fRect.height) * 0.25
                }
                return !overlapsFormula
            }
            proseBarriersInCol.append(contentsOf: safeYOLOProse)
            proseBarriersInCol.append(contentsOf: floatAndTitleBarriers.filter { min($0.maxX, colMaxX) - max($0.minX, colMinX) >= 12.0 })
            proseBarriersInCol.append(contentsOf: hardExclusions.filter { min($0.maxX, colMaxX) - max($0.minX, colMinX) >= 6.0 })
            let crossSlotBarriers: [CGRect] = anchors
                .filter { slot == 2 ? ($0.columnSlot != 2) : ($0.columnSlot == 2) }
                .map { CGRect(x: colMinX, y: $0.rect.minY - 5.0, width: max(10.0, colMaxX - colMinX), height: $0.rect.height + 10.0) }
            proseBarriersInCol.append(contentsOf: crossSlotBarriers)

            var groups: [[EquationTagAnchor]] = []
            for anc in slotAnchors {
                if var lastGroup = groups.last, let prev = lastGroup.last {
                    let yHigh = prev.rect.minY
                    let yLow = anc.rect.maxY
                    let hasBarrierBetween = proseBarriersInCol.contains { b in
                        b.midY < prev.rect.midY - 3.0 && b.midY > anc.rect.midY + 3.0
                    } || (yHigh - yLow > 155.0)
                    if !hasBarrierBetween {
                        lastGroup.append(anc)
                        groups[groups.count - 1] = lastGroup
                        continue
                    }
                }
                groups.append([anc])
            }

            for group in groups {
                let topTag = group.first!
                let botTag = group.last!

                var ceilingY = min(upBounds.maxY - 6.0, topTag.rect.maxY + 145.0)
                for b in proseBarriersInCol where b.minY >= topTag.rect.maxY - 1.0 {
                    ceilingY = min(ceilingY, b.minY - 1.5)
                }
                var floorY = max(upBounds.minY + 6.0, botTag.rect.minY - 105.0)
                for b in proseBarriersInCol where b.maxY <= botTag.rect.minY + 1.0 {
                    floorY = max(floorY, b.maxY + 1.5)
                }
                guard ceilingY > floorY + 8.0 else { continue }

                let cLeft = gray.uprightXToCol(max(upBounds.minX, colMinX - 2.0))
                let cRight = max(cLeft + 4, gray.uprightXToCol(min(upBounds.maxX, colMaxX + 2.0)))
                let rTop = gray.uprightYToRow(ceilingY)
                let rBot = max(rTop + 2, gray.uprightYToRow(floorY))

                let bands = Self.extractIndivisibleInkBands(
                    rTop: rTop,
                    rBot: rBot,
                    cLeft: cLeft,
                    cRight: cRight,
                    gray: gray
                )
                guard !bands.isEmpty else { continue }

                var tagBandIndices: [Int] = []
                for anc in group {
                    let tRowMid = gray.uprightYToRow(anc.rect.midY)
                    let bestIdx = bands.indices.min { i, j in
                        let d1 = tRowMid < bands[i].topRow ? (bands[i].topRow - tRowMid) : (tRowMid > bands[i].botRow ? (tRowMid - bands[i].botRow) : 0)
                        let d2 = tRowMid < bands[j].topRow ? (bands[j].topRow - tRowMid) : (tRowMid > bands[j].botRow ? (tRowMid - bands[j].botRow) : 0)
                        return d1 < d2
                    } ?? 0
                    tagBandIndices.append(bestIdx)
                }

                let maxIntraEqGapPx = max(5, Int((18.5 * gray.scale).rounded()))
                let maxYOLOIntraGapPx = max(7, Int((27.0 * gray.scale).rounded()))

                func bandsBridgedBySameFormula(_ idxA: Int, _ idxB: Int) -> Bool {
                    let gap = bands[idxB].topRow - bands[idxA].botRow - 1
                    if gap <= maxIntraEqGapPx { return true }
                    guard gap <= maxYOLOIntraGapPx else { return false }
                    let yA = (gray.rowTopToUprightY(bands[idxA].topRow) + gray.rowBottomToUprightY(bands[idxA].botRow)) * 0.5
                    let yB = (gray.rowTopToUprightY(bands[idxB].topRow) + gray.rowBottomToUprightY(bands[idxB].botRow)) * 0.5
                    return colFormulas.contains { f in
                        yA <= f.maxY + 2.0 && yA >= f.minY - 2.0 && yB <= f.maxY + 2.0 && yB >= f.minY - 2.0
                    }
                }

                if group.count == 1 {
                    let seedIdx = tagBandIndices[0]
                    var firstIdx = seedIdx
                    while firstIdx > 0 && bandsBridgedBySameFormula(firstIdx - 1, firstIdx) {
                        firstIdx -= 1
                    }
                    var lastIdx = seedIdx
                    while lastIdx + 1 < bands.count && bandsBridgedBySameFormula(lastIdx, lastIdx + 1) {
                        lastIdx += 1
                    }
                    let uMaxY = min(ceilingY, gray.rowTopToUprightY(bands[firstIdx].topRow) + eqPad)
                    let uMinY = max(floorY, gray.rowBottomToUprightY(bands[lastIdx].botRow) - eqPad)
                    let uMinX = max(upBounds.minX, colMinX - eqPad)
                    let uMaxX = min(upBounds.maxX, colMaxX + eqPad)
                    let eqUpRect = hardClipAgainstNoise(
                        rect: CGRect(x: uMinX, y: uMinY, width: max(24.0, uMaxX - uMinX), height: max(14.0, uMaxY - uMinY)),
                        hardExclusions: hardExclusions,
                        upBounds: upBounds
                    )
                    units.append(makeUnit(
                        kind: .equation,
                        numberToken: group[0].number,
                        upUnion: eqUpRect,
                        upPrimary: eqUpRect,
                        upCaption: group[0].rect,
                        confidence: 0.96,
                        rawBounds: rawBounds,
                        pageRotation: pageRotation,
                        linesInUnit: cleanLines
                    ))
                } else {
                    let firstTagB = tagBandIndices.first!
                    let lastTagB = tagBandIndices.last!
                    let hasUntaggedAboveFirst = firstTagB > 0 && bandsBridgedBySameFormula(firstTagB - 1, firstTagB)
                    let hasUntaggedBelowLast = lastTagB < bands.count - 1 && bandsBridgedBySameFormula(lastTagB, lastTagB + 1)
                    let rightOnlyColThreshold = cLeft + Int(Double(cRight - cLeft) * 0.58)

                    var splitAfterBand: [Int] = []
                    for k in 0..<(group.count - 1) {
                        let bA = tagBandIndices[k]
                        let bB = tagBandIndices[k + 1]
                        if bB <= bA + 1 {
                            splitAfterBand.append(bA)
                        } else {
                            let yTagA = group[k].rect.midY
                            let yTagB = group[k + 1].rect.midY
                            let singleEqFormulas = colFormulas.filter { f in
                                let hasA = yTagA <= f.maxY + 4.0 && yTagA >= f.minY - 4.0
                                let hasB = yTagB <= f.maxY + 4.0 && yTagB >= f.minY - 4.0
                                return !(hasA && hasB)
                            }

                            var bestCand = bA
                            var bestScore = -1_000_000
                            for cand in bA..<bB {
                                let valleyPx = bands[cand + 1].topRow - bands[cand].botRow - 1
                                var score = valleyPx * 2
                                if cand == bA && bands[bA].minCol >= rightOnlyColThreshold {
                                    score += 45
                                }
                                if hasUntaggedAboveFirst && !hasUntaggedBelowLast && cand == bA {
                                    score += 18
                                } else if !hasUntaggedAboveFirst && hasUntaggedBelowLast && cand == bB - 1 {
                                    score += 18
                                }
                                let valleyMidY = (gray.rowBottomToUprightY(bands[cand].botRow) + gray.rowTopToUprightY(bands[cand + 1].topRow)) * 0.5
                                let cutsInsideSingleFormula = singleEqFormulas.contains { f in
                                    valleyMidY < f.maxY - 2.0 && valleyMidY > f.minY + 2.0
                                }
                                score += cutsInsideSingleFormula ? -28 : 16
                                if score > bestScore {
                                    bestScore = score
                                    bestCand = cand
                                }
                            }
                            splitAfterBand.append(bestCand)
                        }
                    }

                    for k in group.indices {
                        var startB = (k == 0) ? 0 : min(bands.count - 1, splitAfterBand[k - 1] + 1)
                        var endB = (k == group.count - 1) ? (bands.count - 1) : splitAfterBand[k]
                        if endB < startB { endB = startB }

                        let ownTagB = min(max(startB, tagBandIndices[k]), endB)
                        while startB < ownTagB && !bandsBridgedBySameFormula(startB, startB + 1) {
                            startB += 1
                        }
                        while endB > ownTagB && !bandsBridgedBySameFormula(endB - 1, endB) {
                            endB -= 1
                        }

                        let rawTopY = gray.rowTopToUprightY(bands[startB].topRow)
                        let rawBotY = gray.rowBottomToUprightY(bands[endB].botRow)
                        let maxAllowedTopY: CGFloat = (startB > 0)
                            ? (rawTopY + gray.rowBottomToUprightY(bands[startB - 1].botRow)) * 0.5
                            : ceilingY
                        let minAllowedBotY: CGFloat = (endB + 1 < bands.count)
                            ? (rawBotY + gray.rowTopToUprightY(bands[endB + 1].topRow)) * 0.5
                            : floorY

                        let uMaxY = min(maxAllowedTopY, rawTopY + eqPad)
                        let uMinY = max(minAllowedBotY, rawBotY - eqPad)
                        let uMinX = max(upBounds.minX, colMinX - eqPad)
                        let uMaxX = min(upBounds.maxX, colMaxX + eqPad)
                        let eqUpRect = hardClipAgainstNoise(
                            rect: CGRect(x: uMinX, y: uMinY, width: max(24.0, uMaxX - uMinX), height: max(14.0, uMaxY - uMinY)),
                            hardExclusions: hardExclusions,
                            upBounds: upBounds
                        )
                        units.append(makeUnit(
                            kind: .equation,
                            numberToken: group[k].number,
                            upUnion: eqUpRect,
                            upPrimary: eqUpRect,
                            upCaption: group[k].rect,
                            confidence: 0.96,
                            rawBounds: rawBounds,
                            pageRotation: pageRotation,
                            linesInUnit: cleanLines
                        ))
                    }
                }
            }
        }

        return units
    }

    private struct InkBand {
        var topRow: Int
        var botRow: Int
        var minCol: Int
        var maxCol: Int
        var totalInk: Int
    }

    private static func extractIndivisibleInkBands(
        rTop: Int,
        rBot: Int,
        cLeft: Int,
        cRight: Int,
        gray: LetterboxGrayscale
    ) -> [InkBand] {
        guard rBot >= rTop, cRight > cLeft else { return [] }
        let spanW = cRight - cLeft + 1
        let minSepRuleRun = max(18, Int(Double(spanW) * 0.42))
        let mergeGapPx = max(2, Int((3.0 * gray.scale).rounded()))
        let lookRows = max(3, Int((4.2 * gray.scale).rounded()))

        var rowCounts = [Int](repeating: 0, count: rBot - rTop + 1)
        var rowMinCols = [Int](repeating: cRight, count: rBot - rTop + 1)
        var rowMaxCols = [Int](repeating: cLeft, count: rBot - rTop + 1)

        for r in rTop...rBot {
            let base = r * 1024
            var dark = 0
            var run = 0
            var maxRun = 0
            var maxRunEnd = cLeft
            var firstDark = cRight
            var lastDark = cLeft
            for c in cLeft...cRight {
                if gray.pixels[base + c] < 236 {
                    dark += 1
                    if c < firstDark { firstDark = c }
                    if c > lastDark { lastDark = c }
                    run += 1
                    if run > maxRun {
                        maxRun = run
                        maxRunEnd = c
                    }
                } else {
                    run = 0
                }
            }

            if maxRun >= minSepRuleRun && dark >= minSepRuleRun {
                let runStart = max(cLeft, maxRunEnd - maxRun + 1)
                var inkAbove = 0
                let aboveLo = max(0, r - lookRows)
                if aboveLo < r {
                    for ar in aboveLo..<r {
                        let aBase = ar * 1024
                        for c in runStart...maxRunEnd where gray.pixels[aBase + c] < 232 {
                            inkAbove += 1
                            if inkAbove >= 3 { break }
                        }
                        if inkAbove >= 3 { break }
                    }
                }
                var inkBelow = 0
                let belowHi = min(1023, r + lookRows)
                if r < belowHi {
                    for br in (r + 1)...belowHi {
                        let bBase = br * 1024
                        for c in runStart...maxRunEnd where gray.pixels[bBase + c] < 232 {
                            inkBelow += 1
                            if inkBelow >= 3 { break }
                        }
                        if inkBelow >= 3 { break }
                    }
                }
                if inkAbove >= 3 && inkBelow >= 3 {
                    rowCounts[r - rTop] = dark
                    rowMinCols[r - rTop] = firstDark
                    rowMaxCols[r - rTop] = lastDark
                } else {
                    rowCounts[r - rTop] = 0
                }
            } else if dark >= 2 {
                rowCounts[r - rTop] = dark
                rowMinCols[r - rTop] = firstDark
                rowMaxCols[r - rTop] = lastDark
            }
        }

        var rawBands: [InkBand] = []
        var r = rTop
        while r <= rBot {
            let cnt = rowCounts[r - rTop]
            if cnt > 0 {
                var b = r
                var sum = cnt
                var minC = rowMinCols[r - rTop]
                var maxC = rowMaxCols[r - rTop]
                while b + 1 <= rBot && rowCounts[b + 1 - rTop] > 0 {
                    b += 1
                    sum += rowCounts[b - rTop]
                    minC = min(minC, rowMinCols[b - rTop])
                    maxC = max(maxC, rowMaxCols[b - rTop])
                }
                if sum >= 4 {
                    rawBands.append(InkBand(topRow: r, botRow: b, minCol: minC, maxCol: maxC, totalInk: sum))
                }
                r = b + 1
            } else {
                r += 1
            }
        }

        guard rawBands.count > 1 else { return rawBands }
        var merged: [InkBand] = [rawBands[0]]
        for nxt in rawBands.dropFirst() {
            let prev = merged[merged.count - 1]
            if (nxt.topRow - prev.botRow - 1) <= mergeGapPx {
                merged[merged.count - 1] = InkBand(
                    topRow: prev.topRow,
                    botRow: nxt.botRow,
                    minCol: min(prev.minCol, nxt.minCol),
                    maxCol: max(prev.maxCol, nxt.maxCol),
                    totalInk: prev.totalInk + nxt.totalInk
                )
            } else {
                merged.append(nxt)
            }
        }
        return merged
    }

    private static func hasVerticalWhiteGutter(
        yMin: CGFloat,
        yMax: CGFloat,
        xCenter: CGFloat,
        gray: LetterboxGrayscale
    ) -> Bool {
        let rTop = gray.uprightYToRow(yMax)
        let rBot = max(rTop, gray.uprightYToRow(yMin))
        let cA = gray.uprightXToCol(xCenter - 13.0)
        let cB = max(cA, gray.uprightXToCol(xCenter + 13.0))
        let minWhiteCols = max(2, Int((4.5 * gray.scale).rounded(.down)))
        var whiteRun = 0
        for c in cA...cB {
            var hasInk = false
            for r in rTop...rBot where gray.pixels[r * 1024 + c] < 246 {
                hasInk = true
                break
            }
            if !hasInk {
                whiteRun += 1
                if whiteRun >= minWhiteCols { return true }
            } else {
                whiteRun = 0
            }
        }
        return false
    }

    private static func plainAlphabeticWordCount(_ text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == ";" || $0 == ":" || $0 == "." })
            .filter { tok in
                guard tok.count >= 3 else { return false }
                return tok.unicodeScalars.allSatisfy { CharacterSet.letters.contains($0) || $0 == "-" }
            }
            .count
    }

    private static func cjkCount(_ text: String) -> Int {
        text.unicodeScalars.filter { $0.value >= 0x4E00 && $0.value <= 0x9FFF }.count
    }

    private static func hasProseSentenceGrammar(_ text: String) -> Bool {
        text.range(
            of: #"\b(?:the|is|are|was|were|be|been|that|which|this|these|those|from|into|between|according|calculated|computed|defined|expressed|given|obtained|described|shown|represents|denotes|follows|during|under|using)\b"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }

    private static func hasDisplayedMathSignature(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return false }
        if hasProseSentenceGrammar(t) { return false }
        let plainWords = plainAlphabeticWordCount(t)
        let cjk = cjkCount(t)
        if cjk >= 8 { return false }

        let hardOps: Set<UnicodeScalar> = ["=", "∑", "∏", "∫", "∂", "∇", "√", "±", "×", "÷", "≤", "≥", "≠", "≈", "∝"]
        let softOps: Set<UnicodeScalar> = ["+", "−", "·", "⋅", "∙", "/", "{", "}", "μ", "ρ", "η", "θ", "λ", "Δ"]
        var hard = 0, soft = 0
        for sc in t.unicodeScalars {
            if hardOps.contains(sc) { hard += 1 }
            if softOps.contains(sc) { soft += 1 }
        }
        if hard >= 1 && (hard + soft) >= 2 && cjk <= 4 { return true }
        if soft >= 3 && plainWords <= 8 && cjk <= 4 { return true }
        if hard >= 1 && plainWords <= 4 && cjk <= 4 { return true }
        if soft >= 2 && plainWords <= 4 && cjk <= 4 { return true }
        if let f = t.first, (f == "+" || f == "−" || f == "=" || f == "×" || f == "·"), plainWords <= 7 { return true }
        return false
    }

    private static func isProseOrWhereBarrierLine(
        _ text: String,
        lineRect: CGRect,
        colMinX: CGFloat,
        colWidth: CGFloat,
        insideYOLOFormula: Bool = false
    ) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return false }
        if isFormalCaptionHeaderLine(t, kind: .figure) != nil || isFormalCaptionHeaderLine(t, kind: .table) != nil {
            return true
        }
        let startsWhereOrProse = t.range(
            of: #"^(?:where|with|here|for|and|or|in\s+which|subject\s+to|such\s+that|since|because|while|from|using|then|thus|hence|therefore|式中|其中)\b"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
        let plainWords = plainAlphabeticWordCount(t)
        let cjk = cjkCount(t)
        if startsWhereOrProse && (plainWords >= 2 || cjk >= 2) {
            return true
        }
        if insideYOLOFormula {
            if hasProseSentenceGrammar(t) && plainWords >= 5 { return true }
            return false
        }
        if hasDisplayedMathSignature(t) {
            return false
        }
        if plainWords >= 5 || (cjk >= 7 && (t.contains("，") || t.contains("。") || t.contains("：") || cjk >= 9)) {
            return true
        }
        if abs(lineRect.minX - colMinX) <= 26.0 && (t.hasSuffix(":") || t.hasSuffix(".") || t.hasSuffix("：") || t.hasSuffix("。")) && (plainWords >= 1 || cjk >= 3) {
            return true
        }
        if abs(lineRect.minX - colMinX) <= 16.0 && !t.contains("=") &&
           t.range(of: #"(?:19|20)\d{2}[a-z]?[\)\]\.,;:]*$"#, options: .regularExpression) != nil {
            return true
        }
        if lineRect.width >= colWidth * 0.72 && plainWords >= 3 && !t.contains("=") && (hasProseSentenceGrammar(t) || plainWords >= 5) {
            return true
        }
        return false
    }

    // MARK: - 6. Float Hard-Subtraction, Vector-Anchored Zero-Ink-Crossing & Breathing Margin

    private func attachVectorTableFootnotes(
        to tableRect: CGRect,
        cleanLines: [PDFTextLine],
        proseBoxes: [CGRect],
        otherTableBoxes: [CGRect]
    ) -> CGRect {
        var result = tableRect
        let below = cleanLines
            .filter { $0.rect.maxY <= result.minY + 3.0 && horizontalOverlapRatio($0.rect, result) >= 0.15 }
            .sorted { $0.rect.maxY > $1.rect.maxY }

        var started = false
        var lastMinY = result.minY
        for line in below {
            let gap = lastMinY - line.rect.maxY
            if gap > (started ? 7.5 : 14.0) || gap < -line.rect.height { break }
            if otherTableBoxes.contains(where: { !$0.intersection(line.rect).isNull }) { break }

            let t = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let isExplicitFootnote = t.range(
                of: #"^(?:[\*\†\‡\§¶]|Note[s]?[:\.\s]|Source[s]?[:\.\s]|注[:：\s]|[a-f1-6][\s\.\)]|[1-6]\s+[A-Z])"#,
                options: .regularExpression
            ) != nil
            if !started {
                guard isExplicitFootnote else { break }
                started = true
            } else {
                if line.rect.height >= 9.8 && Self.plainAlphabeticWordCount(t) >= 8 && gap > 4.5 {
                    break
                }
            }
            result = result.union(line.rect)
            lastMinY = min(lastMinY, line.rect.minY)
        }
        return result
    }

    private func hardClipAgainstNoise(
        rect: CGRect,
        hardExclusions: [CGRect],
        upBounds: CGRect
    ) -> CGRect {
        var minX = max(upBounds.minX, rect.minX)
        var maxX = min(upBounds.maxX, rect.maxX)
        var minY = max(upBounds.minY, rect.minY)
        var maxY = min(upBounds.maxY, rect.maxY)

        for hx in hardExclusions {
            let hOverlap = min(maxX, hx.maxX) - max(minX, hx.minX)
            let vOverlap = min(maxY, hx.maxY) - max(minY, hx.minY)

            if hOverlap > 2.0 && hx.midY > (minY + maxY) * 0.5 && hx.minY > minY + 12.0 {
                maxY = min(maxY, hx.minY - 1.8)
            }
            if hOverlap > 2.0 && hx.midY < (minY + maxY) * 0.5 && hx.maxY < maxY - 12.0 {
                minY = max(minY, hx.maxY + 1.8)
            }
            if vOverlap > 2.0 && hx.maxX <= upBounds.minX + 56.0 && hx.maxX < maxX - 16.0 && hx.midX < (minX + maxX) * 0.5 {
                minX = max(minX, hx.maxX + 1.8)
            }
            if vOverlap > 2.0 && hx.minX >= upBounds.maxX - 56.0 && hx.minX > minX + 16.0 && hx.midX > (minX + maxX) * 0.5 {
                maxX = min(maxX, hx.minX - 1.8)
            }
        }
        return CGRect(x: minX, y: minY, width: max(10.0, maxX - minX), height: max(10.0, maxY - minY))
    }

    private func finalizeFloatRect(
        rect: CGRect,
        vectorMustContain: CGRect,
        hardExclusions: [CGRect],
        softExclusions: [CGRect],
        gray: LetterboxGrayscale,
        upBounds: CGRect,
        breathingPadPts: CGFloat
    ) -> CGRect {
        let clipped = hardClipAgainstNoise(rect: rect, hardExclusions: hardExclusions, upBounds: upBounds)
        let safeMustContain = hardClipAgainstNoise(rect: vectorMustContain, hardExclusions: hardExclusions, upBounds: upBounds)

        var ceilY = upBounds.maxY
        var floorY = upBounds.minY
        var leftFloorX = upBounds.minX
        var rightCeilX = upBounds.maxX

        for hx in hardExclusions {
            let hOv = min(clipped.maxX, hx.maxX) - max(clipped.minX, hx.minX)
            if hOv > 2.0 {
                if hx.minY >= clipped.maxY - 2.0 { ceilY = min(ceilY, hx.minY - 1.8) }
                if hx.maxY <= clipped.minY + 2.0 { floorY = max(floorY, hx.maxY + 1.8) }
            }
            let vOv = min(clipped.maxY, hx.maxY) - max(clipped.minY, hx.minY)
            if vOv > 2.0 {
                if hx.maxX <= clipped.minX + 2.0 { leftFloorX = max(leftFloorX, hx.maxX + 1.8) }
                if hx.minX >= clipped.maxX - 2.0 { rightCeilX = min(rightCeilX, hx.minX - 1.8) }
            }
        }

        for sx in softExclusions {
            let existingInter = clipped.intersection(sx)
            if !existingInter.isNull && (existingInter.width * existingInter.height) > (sx.width * sx.height * 0.22) {
                continue
            }
            let hOv = min(clipped.maxX, sx.maxX) - max(clipped.minX, sx.minX)
            if hOv > 6.0 {
                if sx.minY >= clipped.maxY - 2.5 { ceilY = min(ceilY, sx.minY - 2.2) }
                if sx.maxY <= clipped.minY + 2.5 { floorY = max(floorY, sx.maxY + 2.2) }
            }
            let vOv = min(clipped.maxY, sx.maxY) - max(clipped.minY, sx.minY)
            if vOv > 6.0 {
                if sx.maxX <= clipped.minX + 2.5 { leftFloorX = max(leftFloorX, sx.maxX + 2.0) }
                if sx.minX >= clipped.maxX - 2.5 { rightCeilX = min(rightCeilX, sx.minX - 2.0) }
            }
        }

        var rTop = gray.uprightYToRow(min(ceilY, clipped.maxY))
        var rBot = max(rTop, gray.uprightYToRow(max(floorY, clipped.minY)))
        var cLeft = gray.uprightXToCol(max(leftFloorX, clipped.minX))
        var cRight = max(cLeft, gray.uprightXToCol(min(rightCeilX, clipped.maxX)))

        let minTopRow = gray.uprightYToRow(ceilY)
        let maxBotRow = gray.uprightYToRow(floorY)
        let minLeftCol = gray.uprightXToCol(leftFloorX)
        let maxRightCol = gray.uprightXToCol(rightCeilX)
        let maxNudgeYPx = max(5, Int((75.0 * gray.scale).rounded()))
        let maxNudgeXPx = max(8, Int((230.0 * gray.scale).rounded()))

        func rowHasInk(_ r: Int, _ cA: Int, _ cB: Int) -> Bool {
            let base = r * 1024
            for c in cA...cB where gray.pixels[base + c] < 240 { return true }
            return false
        }
        func colHasInk(_ c: Int, _ rA: Int, _ rB: Int) -> Bool {
            for r in rA...rB where gray.pixels[r * 1024 + c] < 240 { return true }
            return false
        }

        var steps = 0
        while rTop > minTopRow && steps < maxNudgeYPx &&
              (rowHasInk(rTop, cLeft, cRight) ||
               (rTop - 1 >= minTopRow && rowHasInk(rTop - 1, cLeft, cRight)) ||
               (rTop - 2 >= minTopRow && rowHasInk(rTop - 2, cLeft, cRight))) {
            rTop -= 1; steps += 1
        }
        steps = 0
        while rBot < maxBotRow && steps < maxNudgeYPx &&
              (rowHasInk(rBot, cLeft, cRight) ||
               (rBot + 1 <= maxBotRow && rowHasInk(rBot + 1, cLeft, cRight)) ||
               (rBot + 2 <= maxBotRow && rowHasInk(rBot + 2, cLeft, cRight))) {
            rBot += 1; steps += 1
        }
        steps = 0
        while cLeft > minLeftCol && steps < maxNudgeXPx &&
              (colHasInk(cLeft, rTop, rBot) ||
               (cLeft - 1 >= minLeftCol && colHasInk(cLeft - 1, rTop, rBot)) ||
               (cLeft - 2 >= minLeftCol && colHasInk(cLeft - 2, rTop, rBot))) {
            cLeft -= 1; steps += 1
        }
        steps = 0
        while cRight < maxRightCol && steps < maxNudgeXPx &&
              (colHasInk(cRight, rTop, rBot) ||
               (cRight + 1 <= maxRightCol && colHasInk(cRight + 1, rTop, rBot)) ||
               (cRight + 2 <= maxRightCol && colHasInk(cRight + 2, rTop, rBot))) {
            cRight += 1; steps += 1
        }

        var tightTop = rBot, tightBot = rTop, tightLeft = cRight, tightRight = cLeft
        var foundInk = false
        for r in rTop...rBot {
            let base = r * 1024
            for c in cLeft...cRight where gray.pixels[base + c] < 245 {
                foundInk = true
                if r < tightTop { tightTop = r }
                if r > tightBot { tightBot = r }
                if c < tightLeft { tightLeft = c }
                if c > tightRight { tightRight = c }
            }
        }

        guard foundInk, tightRight >= tightLeft, tightBot >= tightTop else {
            return clipped
        }

        let contentMinX = min(safeMustContain.minX, gray.colToUprightX(tightLeft))
        let contentMaxX = max(safeMustContain.maxX, gray.colToUprightX(tightRight + 1))
        let contentMaxY = max(safeMustContain.maxY, gray.rowTopToUprightY(tightTop))
        let contentMinY = min(safeMustContain.minY, gray.rowBottomToUprightY(tightBot))

        let finalMinX = max(leftFloorX, contentMinX - breathingPadPts)
        let finalMaxX = min(rightCeilX, contentMaxX + breathingPadPts)
        let finalMaxY = min(ceilY, contentMaxY + breathingPadPts)
        let finalMinY = max(floorY, contentMinY - breathingPadPts)

        return CGRect(
            x: finalMinX,
            y: finalMinY,
            width: max(12.0, finalMaxX - finalMinX),
            height: max(12.0, finalMaxY - finalMinY)
        )
    }

    // MARK: - 7. Single-Page & Full-Document Multi-Item Target Resolution

    public func resolveSmartCrop(
        on page: PDFPage,
        targetPoint: CGPoint?,
        kind: HoverPeekTargetKind,
        baseNumber: String?,
        targetNumber: String?,
        displayLabel: String?,
        requireExactNumberMatch: Bool = false
    ) -> HoverPeekCropResult? {
        guard kind.isHoverPeekEnabled else { return nil }
        guard let index = layoutIndex(for: page) else { return nil }

        let candidates = index.semanticUnits.filter { $0.kind == kind }
        guard !candidates.isEmpty else { return nil }

        let desiredNumber: String? = {
            if kind == .equation {
                return targetNumber ?? baseNumber ?? Self.extractRequestedNumber(from: displayLabel, kind: kind)
            }
            return baseNumber ?? Self.extractRequestedNumber(from: displayLabel, kind: kind)
        }()

        let validPoint: CGPoint? = {
            guard let pt = targetPoint,
                  pt.x.isFinite, pt.y.isFinite,
                  abs(pt.x) < 1e7, abs(pt.y) < 1e7 else { return nil }
            let upPt = index.pageRotation != 0
                ? Self.rawPointToUpright(pt, rawBounds: index.rawPageBounds, rotation: index.pageRotation)
                : pt
            return CGPoint(
                x: min(max(upPt.x, index.pageBounds.minX), index.pageBounds.maxX),
                y: min(max(upPt.y, index.pageBounds.minY), index.pageBounds.maxY)
            )
        }()

        var chosenUnit: SemanticUnit?

        if let desired = desiredNumber {
            let exactMatches = candidates.filter { unit in
                guard let tok = unit.numberToken else { return false }
                if tok.caseInsensitiveCompare(desired) == .orderedSame { return true }
                if kind != .equation {
                    let strippedTok = HoverPeekLinkClassifier.stripSubpanelSuffix(tok)
                    let strippedDes = HoverPeekLinkClassifier.stripSubpanelSuffix(desired)
                    return strippedTok.caseInsensitiveCompare(strippedDes) == .orderedSame
                }
                return false
            }
            if exactMatches.count == 1 {
                chosenUnit = exactMatches[0]
            } else if exactMatches.count > 1 {
                if let pt = validPoint {
                    chosenUnit = exactMatches.min(by: { distanceToUnit($0, point: pt) < distanceToUnit($1, point: pt) })
                } else {
                    chosenUnit = exactMatches.max(by: { $0.confidence < $1.confidence })
                }
            }
        }

        if chosenUnit == nil && !requireExactNumberMatch, let pt = validPoint {
            let unnumberedOrMatching = candidates.filter { unit in
                guard let desired = desiredNumber, let tok = unit.numberToken else { return true }
                if tok.caseInsensitiveCompare(desired) == .orderedSame { return true }
                if kind != .equation {
                    return HoverPeekLinkClassifier.stripSubpanelSuffix(tok)
                        .caseInsensitiveCompare(HoverPeekLinkClassifier.stripSubpanelSuffix(desired)) == .orderedSame
                }
                return false
            }

            if !unnumberedOrMatching.isEmpty,
               let best = unnumberedOrMatching.min(by: { distanceToUnit($0, point: pt) < distanceToUnit($1, point: pt) }) {
                let d = distanceToUnit(best, point: pt)
                let maxAllowed = kind == .equation ? 85.0 : max(index.pageBounds.width, index.pageBounds.height) * 0.45
                if d <= maxAllowed || (candidates.count == 1 && unnumberedOrMatching.count == 1) {
                    chosenUnit = best
                }
            }
        } else if chosenUnit == nil && !requireExactNumberMatch && candidates.count == 1 && desiredNumber == nil {
            chosenUnit = candidates[0]
        }

        guard let unit = chosenUnit else { return nil }

        let anchorY = unit.captionRect?.midY ?? validPoint?.y ?? unit.unionRect.midY
        let distFromTop = max(0, min(unit.unionRect.height, unit.unionRect.maxY - anchorY))
        let focusRatio = unit.unionRect.height > 0 ? distFromTop / unit.unionRect.height : 0.25

        return HoverPeekCropResult(
            cropRect: unit.unionRect,
            focusRatioFromTop: focusRatio,
            targetKind: kind,
            displayLabel: displayLabel,
            isValidTarget: true,
            displayRotationDegrees: unit.displayRotationDegrees
        )
    }

    /// Searches across `document` (starting at `preferredPageIndex`, then fast PDF vector text pre-filtering
    /// across nearby and remaining pages before invoking CoreML layout indexing) so multi-figure / multi-table /
    /// mixed cross-page hovers (`Figs. 2–4`, `Fig. 2 and Table 1`) find every target without unnecessary ML passes!
    public func resolveTargetAcrossDocument(
        in document: PDFDocument,
        preferredPageIndex: Int,
        preferredPoint: CGPoint?,
        kind: HoverPeekTargetKind,
        baseNumber: String?,
        targetNumber: String?,
        displayLabel: String?
    ) -> (pageIndex: Int, crop: HoverPeekCropResult)? {
        let totalPages = document.pageCount
        guard totalPages > 0, kind.isHoverPeekEnabled else { return nil }
        let clampedPref = max(0, min(totalPages - 1, preferredPageIndex))

        if let prefPage = document.page(at: clampedPref) {
            if let exactHit = HoverPeekGeometry.computeSmartCropExactNumber(
                forPage: prefPage,
                destinationPoint: preferredPoint,
                kind: kind,
                baseNumber: baseNumber,
                targetNumber: targetNumber,
                displayLabel: displayLabel
            ) {
                return (clampedPref, exactHit)
            }
        }

        let desiredNum = (kind == .equation ? (targetNumber ?? baseNumber) : (baseNumber ?? targetNumber))?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if let num = desiredNum, !num.isEmpty {
            var orderedIndices: [Int] = []
            for delta in 1..<totalPages {
                if clampedPref + delta < totalPages { orderedIndices.append(clampedPref + delta) }
                if clampedPref - delta >= 0 { orderedIndices.append(clampedPref - delta) }
            }

            let escapedNum = NSRegularExpression.escapedPattern(for: num)
            let fastPageRegex: NSRegularExpression? = {
                switch kind {
                case .figure:
                    return try? NSRegularExpression(
                        pattern: #"(?:Figures?|Figs?\.?|Schemes?|图|附图)\s*"# + escapedNum + #"(?![0-9a-zA-Z])"#,
                        options: [.caseInsensitive]
                    )
                case .table:
                    return try? NSRegularExpression(
                        pattern: #"(?:Tables?|Tabs?\.?|表|附表)\s*"# + escapedNum + #"(?![0-9a-zA-Z])"#,
                        options: [.caseInsensitive]
                    )
                case .equation:
                    return try? NSRegularExpression(
                        pattern: #"[\(\[ð]\s*"# + escapedNum + #"\s*[\)\]Þ]"#,
                        options: [.caseInsensitive]
                    )
                default:
                    return nil
                }
            }()

            for idx in orderedIndices {
                guard let page = document.page(at: idx) else { continue }
                if cachedLayout(for: page) == nil, let regex = fastPageRegex, let pageStr = page.string {
                    let range = NSRange(pageStr.startIndex..<pageStr.endIndex, in: pageStr)
                    if regex.firstMatch(in: pageStr, options: [], range: range) == nil {
                        continue
                    }
                }
                if let hit = HoverPeekGeometry.computeSmartCropExactNumber(
                    forPage: page,
                    destinationPoint: nil,
                    kind: kind,
                    baseNumber: baseNumber,
                    targetNumber: targetNumber,
                    displayLabel: displayLabel
                ) {
                    return (idx, hit)
                }
            }
        }

        if let prefPage = document.page(at: clampedPref), preferredPoint != nil {
            let fallback = HoverPeekGeometry.computeSmartCrop(
                forPage: prefPage,
                destinationPoint: preferredPoint,
                linkText: displayLabel,
                exactLinkText: displayLabel
            )
            if fallback.isValidTarget && fallback.targetKind.isHoverPeekEnabled {
                return (clampedPref, fallback)
            }
        }
        return nil
    }

    // MARK: - Helpers

    private func distanceToUnit(_ unit: SemanticUnit, point: CGPoint) -> CGFloat {
        let rects = [unit.unionRect, unit.captionRect, Optional(unit.primaryRect)].compactMap { $0 }
        var best = CGFloat.greatestFiniteMagnitude
        for r in rects {
            let dx: CGFloat = point.x < r.minX ? (r.minX - point.x) : (point.x > r.maxX ? (point.x - r.maxX) : 0)
            let dy: CGFloat = point.y < r.minY ? (r.minY - point.y) : (point.y > r.maxY ? (point.y - r.maxY) : 0)
            let d = hypot(dx * 0.65, dy)
            if d < best { best = d }
        }
        return best
    }

    private func horizontalOverlapRatio(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let overlap = min(a.maxX, b.maxX) - max(a.minX, b.minX)
        guard overlap > 0 else { return 0 }
        return overlap / max(1.0, min(a.width, b.width))
    }

    private func verticalOverlapRatio(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let overlap = min(a.maxY, b.maxY) - max(a.minY, b.minY)
        guard overlap > 0 else { return 0 }
        return overlap / max(1.0, min(a.height, b.height))
    }

    private func findFallbackCaptionBlock(
        near bodyRect: CGRect,
        kind: HoverPeekTargetKind,
        lines: [PDFTextLine],
        upBounds: CGRect
    ) -> (rect: CGRect, numberToken: String?)? {
        let searchZone: CGRect
        if kind == .figure {
            searchZone = CGRect(
                x: max(upBounds.minX, bodyRect.minX - 36.0),
                y: max(upBounds.minY, bodyRect.minY - 155.0),
                width: min(upBounds.width, bodyRect.width + 72.0),
                height: 168.0
            )
        } else {
            searchZone = CGRect(
                x: max(upBounds.minX, bodyRect.minX - 36.0),
                y: max(upBounds.minY, bodyRect.maxY - 16.0),
                width: min(upBounds.width, bodyRect.width + 72.0),
                height: 110.0
            )
        }

        let nearby = lines
            .filter { !$0.rect.intersection(searchZone).isNull }
            .sorted { $0.rect.midY > $1.rect.midY }

        for idx in nearby.indices {
            if let num = Self.isFormalCaptionHeaderLine(nearby[idx].text, kind: kind) {
                var block = nearby[idx].rect
                var lastY = nearby[idx].rect.minY
                for nextIdx in (idx + 1)..<nearby.count {
                    let cand = nearby[nextIdx]
                    let gap = lastY - cand.rect.maxY
                    if gap <= 9.0 && gap >= -4.0 && (abs(cand.rect.minX - block.minX) < 38.0 || abs(cand.rect.midX - block.midX) < 42.0) {
                        if Self.isFormalCaptionHeaderLine(cand.text, kind: .figure) != nil ||
                           Self.isFormalCaptionHeaderLine(cand.text, kind: .table) != nil {
                            break
                        }
                        block = block.union(cand.rect)
                        lastY = cand.rect.minY
                    } else if gap > 9.0 {
                        break
                    }
                }
                return (block, num)
            }
        }
        return nil
    }

    // MARK: - Caption & Equation Number Parsers

    static func isFormalCaptionHeaderLine(_ text: String, kind: HoverPeekTargetKind) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let kwPattern: String
        switch kind {
        case .figure:
            kwPattern = #"(?:Extended\s+Data\s+|Supplementary\s+)?(?:Figures?|Figs?\.?|Schemes?|图|附图)"#
        case .table:
            kwPattern = #"(?:Extended\s+Data\s+|Supplementary\s+)?(?:Tables?|Tabs?\.?|表|附表)"#
        default:
            return nil
        }
        let pattern = #"^(?:[•▪\-\*\s])*"# + kwPattern +
            #"[ \t]*([A-Za-z]?(?:\.\d+|\d+(?:\.\d+)?)|[IVX]{1,4}\b)(?![0-9a-zA-Z])(?:[ \t]*[\|:\.\-—–：]|[ \t]+[A-Z\p{Han}\(0-9]|[ \t]*$)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        guard let m = regex.firstMatch(in: trimmed, options: [], range: range),
              m.numberOfRanges >= 2,
              let r = Range(m.range(at: 1), in: trimmed) else {
            return nil
        }
        let num = HoverPeekLinkClassifier.stripSubpanelSuffix(String(trimmed[r]))
        let afterMatch = String(trimmed[Range(m.range, in: trimmed)!.upperBound...]).trimmingCharacters(in: .whitespaces)
        let matchedPrefix = String(trimmed[Range(m.range, in: trimmed)!])
        let hasDelimiter = (matchedPrefix.contains(".") && !matchedPrefix.lowercased().hasSuffix("fig.") && !matchedPrefix.lowercased().hasSuffix("figs.") && !matchedPrefix.lowercased().hasSuffix("tab.") && !matchedPrefix.lowercased().hasSuffix("tabs."))
            || matchedPrefix.contains(":") || matchedPrefix.contains("：") || matchedPrefix.contains("|") || matchedPrefix.contains("—") || matchedPrefix.contains("–")
        if !hasDelimiter && !afterMatch.isEmpty {
            let fullAfterNum: String = {
                let numEnd = Range(m.range(at: 1), in: trimmed)!.upperBound
                return String(trimmed[numEnd...]).trimmingCharacters(in: .whitespaces)
            }()
            if fullAfterNum.range(
                of: #"^(?:shows?|illustrates?|depicts?|presents?|summarizes?|lists?|compares?|demonstrates?|indicates?|reveals?|plots?|displays?|gives?|provides?|is|are|was|were|has|have|can|may|will)\b"#,
                options: .regularExpression
            ) != nil {
                return nil
            }
        }
        return num
    }

    static func extractFloatNumber(from text: String, kind: HoverPeekTargetKind, allowAnywhere: Bool = false) -> String? {
        if !allowAnywhere, let strict = isFormalCaptionHeaderLine(text, kind: kind) {
            return strict
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let anchor = allowAnywhere ? #"(?:^|\b)"# : #"^(?:[•▪\-\*\s])*"#
        let pattern: String
        switch kind {
        case .figure:
            pattern = anchor + #"(?:Extended\s+Data\s+|Supplementary\s+)?(?:Figures?|Figs?\.?|Schemes?|图|附图)\s*([A-Za-z]?(?:\.\d+|\d+(?:\.\d+)?)|[IVXLCDM]+)\b"#
        case .table:
            pattern = anchor + #"(?:Extended\s+Data\s+|Supplementary\s+)?(?:Tables?|Tabs?\.?|表|附表)\s*([A-Za-z]?(?:\.\d+|\d+(?:\.\d+)?)|[IVXLCDM]+)\b"#
        default:
            return nil
        }
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        guard let match = regex.firstMatch(in: trimmed, options: [], range: range),
              match.numberOfRanges >= 2,
              let r = Range(match.range(at: 1), in: trimmed) else {
            return nil
        }
        return HoverPeekLinkClassifier.stripSubpanelSuffix(String(trimmed[r]))
    }

    static func extractEquationNumber(from text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let pattern = #"(?:^|[\s\]\)\}\|√/+\-−=0-9.,])[\(\[ð]\s*([A-Za-z]?\d+(?:\.\d+)?[a-z]?)\s*[\)\]Þ]\s*$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return nil
        }
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        guard let m = regex.firstMatch(in: trimmed, options: [], range: range),
              m.numberOfRanges >= 2,
              let r = Range(m.range(at: 1), in: trimmed) else {
            return nil
        }
        let tok = String(trimmed[r])
        if tok.range(of: #"^(?:19|20)\d{2}[a-z]?$"#, options: .regularExpression) != nil {
            return nil
        }
        return tok
    }

    static func extractRequestedNumber(from label: String?, kind: HoverPeekTargetKind) -> String? {
        guard let label = label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty else {
            return nil
        }
        switch kind {
        case .figure, .table:
            if let direct = extractFloatNumber(from: label, kind: kind, allowAnywhere: true) {
                return direct
            }
        case .equation:
            if let direct = extractEquationNumber(from: label) {
                return direct
            }
            let pattern = #"(?:Eqs?\.?|Equations?|式|公式)\s*[\(\[]?\s*([A-Za-z]?\d+(?:\.\d+)?[a-z]?)"#
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
               let m = regex.firstMatch(in: label, range: NSRange(label.startIndex..<label.endIndex, in: label)),
               m.numberOfRanges >= 2,
               let r = Range(m.range(at: 1), in: label) {
                return String(label[r])
            }
        default:
            break
        }
        return nil
    }
}
