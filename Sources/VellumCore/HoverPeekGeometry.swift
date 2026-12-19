import CoreGraphics
import Foundation
import PDFKit

// MARK: - 1. Externalized Fail-Closed Configuration (SSOT)

/// Centralized, validated configuration for Vellum's Layout & Hover Peek subsystem.
/// Loads optional user overrides from `~/.config/vellum/config.json` (or `$XDG_CONFIG_HOME/vellum/config.json`)
/// and `VELLUM_*` environment variables, enforcing strict fail-closed bounds on every parameter.
public struct HoverPeekConfig: Sendable, Equatable, Codable {
    public enum ComputeUnitsPolicy: String, Sendable, Equatable, Codable {
        case auto
        case all
        case cpuAndGPU
        case cpuOnly
    }

    public var maxSimultaneousItems: Int
    public var maxGridColumns: Int
    public var floatBreathingMarginPts: CGFloat
    public var equationBreathingMarginPts: CGFloat
    public var renderDPI: CGFloat
    public var singleMaxPixelEdge: CGFloat
    public var multiGridMaxPixelEdge: CGFloat
    public var maxCachedPages: Int
    public var computeUnitsPolicy: ComputeUnitsPolicy

    public static let `default` = HoverPeekConfig(
        maxSimultaneousItems: 9,
        maxGridColumns: 3,
        floatBreathingMarginPts: 12.5,
        equationBreathingMarginPts: 8.0,
        renderDPI: 300.0,
        singleMaxPixelEdge: 3400.0,
        multiGridMaxPixelEdge: 2400.0,
        maxCachedPages: 256,
        computeUnitsPolicy: .auto
    )

    public init(
        maxSimultaneousItems: Int = 9,
        maxGridColumns: Int = 3,
        floatBreathingMarginPts: CGFloat = 12.5,
        equationBreathingMarginPts: CGFloat = 8.0,
        renderDPI: CGFloat = 300.0,
        singleMaxPixelEdge: CGFloat = 3400.0,
        multiGridMaxPixelEdge: CGFloat = 2400.0,
        maxCachedPages: Int = 256,
        computeUnitsPolicy: ComputeUnitsPolicy = .auto
    ) {
        self.maxSimultaneousItems = maxSimultaneousItems
        self.maxGridColumns = maxGridColumns
        self.floatBreathingMarginPts = floatBreathingMarginPts
        self.equationBreathingMarginPts = equationBreathingMarginPts
        self.renderDPI = renderDPI
        self.singleMaxPixelEdge = singleMaxPixelEdge
        self.multiGridMaxPixelEdge = multiGridMaxPixelEdge
        self.maxCachedPages = maxCachedPages
        self.computeUnitsPolicy = computeUnitsPolicy
        self = self.validated()
    }

    /// Enforces fail-closed finite & bounded invariants regardless of config file or env input.
    public func validated() -> HoverPeekConfig {
        func clampFloat(_ v: CGFloat, fallback: CGFloat, range: ClosedRange<CGFloat>) -> CGFloat {
            guard v.isFinite else { return fallback }
            return min(max(v, range.lowerBound), range.upperBound)
        }
        var copy = self
        copy.maxSimultaneousItems = min(max(maxSimultaneousItems, 1), 12)
        copy.maxGridColumns = min(max(maxGridColumns, 1), 6)
        copy.floatBreathingMarginPts = clampFloat(floatBreathingMarginPts, fallback: 12.5, range: 0.0...36.0)
        copy.equationBreathingMarginPts = clampFloat(equationBreathingMarginPts, fallback: 8.0, range: 0.0...24.0)
        copy.renderDPI = clampFloat(renderDPI, fallback: 300.0, range: 144.0...600.0)
        copy.singleMaxPixelEdge = clampFloat(singleMaxPixelEdge, fallback: 3400.0, range: 800.0...6000.0)
        copy.multiGridMaxPixelEdge = clampFloat(multiGridMaxPixelEdge, fallback: 2400.0, range: 600.0...4800.0)
        copy.maxCachedPages = min(max(maxCachedPages, 16), 2048)
        return copy
    }

    public static let shared: HoverPeekConfig = loadFromEnvironmentAndDisk()

    public static func loadFromEnvironmentAndDisk(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        configFileURL: URL? = nil
    ) -> HoverPeekConfig {
        var cfg = HoverPeekConfig.default
        let resolvedURL: URL = configFileURL ?? {
            if let xdg = environment["XDG_CONFIG_HOME"], !xdg.isEmpty {
                return URL(fileURLWithPath: xdg).appendingPathComponent("vellum/config.json")
            }
            return FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".config/vellum/config.json")
        }()

        if let data = try? Data(contentsOf: resolvedURL),
           let decoded = try? JSONDecoder().decode(HoverPeekConfig.self, from: data) {
            cfg = decoded.validated()
        }

        if let v = environment["VELLUM_HOVER_MAX_ITEMS"].flatMap(Int.init) { cfg.maxSimultaneousItems = v }
        if let v = environment["VELLUM_HOVER_GRID_COLS"].flatMap(Int.init) { cfg.maxGridColumns = v }
        if let v = environment["VELLUM_FLOAT_MARGIN_PTS"].flatMap(Double.init) { cfg.floatBreathingMarginPts = CGFloat(v) }
        if let v = environment["VELLUM_EQ_MARGIN_PTS"].flatMap(Double.init) { cfg.equationBreathingMarginPts = CGFloat(v) }
        if let v = environment["VELLUM_HOVER_DPI"].flatMap(Double.init) { cfg.renderDPI = CGFloat(v) }
        if let v = environment["VELLUM_LAYOUT_CACHE_LIMIT"].flatMap(Int.init) { cfg.maxCachedPages = v }
        if let rawPolicy = environment["VELLUM_COREML_UNITS"],
           let policy = ComputeUnitsPolicy(rawValue: rawPolicy) {
            cfg.computeUnitsPolicy = policy
        }
        return cfg.validated()
    }
}

// MARK: - 2. Formal Coordinate Bijection (Raw .cropBox <-> Upright Display Space)

/// Exact bijective coordinate space mapping between a PDF page's raw `.cropBox`
/// (`[x0, x0 + W] × [y0, y0 + H]`, where `PDFSelection.bounds(for:)` and `PDFDestination.point` live)
/// and Upright Display Space (`[0, W_rot] × [0, H_rot]`, where `PDFPage.draw(with: .cropBox)` renders).
public struct UprightPageSpace: Sendable, Equatable {
    public let rawBounds: CGRect
    public let rotation: Int
    public let uprightBounds: CGRect

    public static func normalizeRotation(_ degrees: Int) -> Int {
        let mod = ((degrees % 360) + 360) % 360
        switch mod {
        case 90, 180, 270: return mod
        default: return 0
        }
    }

    public init(rawBounds: CGRect, rotation: Int) {
        self.rawBounds = rawBounds
        let rot = Self.normalizeRotation(rotation)
        self.rotation = rot
        let size = (rot == 90 || rot == 270)
            ? CGSize(width: max(0, rawBounds.height), height: max(0, rawBounds.width))
            : CGSize(width: max(0, rawBounds.width), height: max(0, rawBounds.height))
        self.uprightBounds = CGRect(origin: .zero, size: size)
    }

    public init(page: PDFPage) {
        self.init(rawBounds: page.bounds(for: .cropBox), rotation: page.rotation)
    }

    public func toUpright(_ r: CGRect) -> CGRect {
        let dxMin = r.minX - rawBounds.minX
        let dxMax = r.maxX - rawBounds.minX
        let dyMin = r.minY - rawBounds.minY
        let dyMax = r.maxY - rawBounds.minY
        switch rotation {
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

    public func toRaw(_ u: CGRect) -> CGRect {
        switch rotation {
        case 90:
            return CGRect(x: rawBounds.minX + (rawBounds.width - u.maxY), y: rawBounds.minY + u.minX, width: u.height, height: u.width)
        case 180:
            return CGRect(x: rawBounds.minX + (rawBounds.width - u.maxX), y: rawBounds.minY + (rawBounds.height - u.maxY), width: u.width, height: u.height)
        case 270:
            return CGRect(x: rawBounds.minX + u.minY, y: rawBounds.minY + (rawBounds.height - u.maxX), width: u.height, height: u.width)
        default:
            return CGRect(x: rawBounds.minX + u.minX, y: rawBounds.minY + u.minY, width: u.width, height: u.height)
        }
    }

    public func pointToUpright(_ pt: CGPoint) -> CGPoint {
        let u = toUpright(CGRect(origin: pt, size: .zero))
        return CGPoint(x: u.minX, y: u.minY)
    }

    public func pointToRaw(_ pt: CGPoint) -> CGPoint {
        let r = toRaw(CGRect(origin: pt, size: .zero))
        return CGPoint(x: r.minX, y: r.minY)
    }

    public func clampedUprightPoint(fromRaw rawPoint: CGPoint?) -> CGPoint? {
        guard let pt = rawPoint,
              pt.x.isFinite, pt.y.isFinite,
              abs(pt.x) < 1e7, abs(pt.y) < 1e7,
              uprightBounds.width > 0, uprightBounds.height > 0 else {
            return nil
        }
        let u = pointToUpright(pt)
        return CGPoint(
            x: min(max(u.x, uprightBounds.minX), uprightBounds.maxX),
            y: min(max(u.y, uprightBounds.minY), uprightBounds.maxY)
        )
    }
}

// MARK: - 3. Semantic Types & Cross-Reference Contracts

public enum HoverPeekTargetKind: String, Sendable, Equatable, CaseIterable {
    case figure
    case table
    case equation
    case reference
    case generic

    public var showsFocusBand: Bool {
        switch self {
        case .figure, .table, .equation: return false
        case .reference, .generic: return true
        }
    }

    public var isHoverPeekEnabled: Bool {
        switch self {
        case .figure, .table, .equation: return true
        case .reference, .generic: return false
        }
    }

    /// Canonical number lookup policy (SSOT): equations preserve sub-equation tags (`3a`),
    /// whereas figures/tables normalize subpanels (`1a` -> `1`) onto the whole float.
    public func preferredLookupNumber(
        baseNumber: String?,
        targetNumber: String?,
        fallbackLabel: String? = nil
    ) -> String? {
        let direct = (self == .equation ? (targetNumber ?? baseNumber) : (baseNumber ?? targetNumber))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let direct, !direct.isEmpty { return direct }
        return AcademicLayoutGrammar.extractRequestedNumber(from: fallbackLabel, kind: self)
    }
}

public struct HoverPeekLinkClassification: Sendable, Equatable {
    public let kind: HoverPeekTargetKind
    public let displayLabel: String?
    public let targetNumber: String?
    public let baseNumber: String?
    public let isBareParenthesizedEquation: Bool

    public init(
        kind: HoverPeekTargetKind,
        displayLabel: String?,
        targetNumber: String?,
        baseNumber: String? = nil,
        isBareParenthesizedEquation: Bool = false
    ) {
        self.kind = kind
        self.displayLabel = displayLabel
        self.targetNumber = targetNumber
        self.baseNumber = baseNumber ?? targetNumber.map(HoverPeekLinkClassifier.stripSubpanelSuffix)
        self.isBareParenthesizedEquation = isBareParenthesizedEquation
    }
}

public struct HoverPeekMultiClassification: Sendable, Equatable {
    public static var maxSimultaneousItems: Int { HoverPeekConfig.shared.maxSimultaneousItems }

    public let items: [HoverPeekLinkClassification]
    public let groupSummaryLabel: String?

    public init(items: [HoverPeekLinkClassification], groupSummaryLabel: String? = nil) {
        self.items = items
        self.groupSummaryLabel = groupSummaryLabel
    }

    public var enabledItems: [HoverPeekLinkClassification] {
        items.filter(\.kind.isHoverPeekEnabled)
    }
}

public struct HoverPeekCropResult: Equatable, Sendable {
    public let cropRect: CGRect
    public let focusRatioFromTop: CGFloat
    public let targetKind: HoverPeekTargetKind
    public let displayLabel: String?
    public let isValidTarget: Bool
    public let displayRotationDegrees: Int

    public init(
        cropRect: CGRect,
        focusRatioFromTop: CGFloat,
        targetKind: HoverPeekTargetKind = .generic,
        displayLabel: String? = nil,
        isValidTarget: Bool = true,
        displayRotationDegrees: Int = 0
    ) {
        self.cropRect = cropRect
        self.focusRatioFromTop = min(max(focusRatioFromTop.isFinite ? focusRatioFromTop : 0.25, 0.0), 1.0)
        self.targetKind = targetKind
        self.displayLabel = displayLabel
        self.isValidTarget = isValidTarget
        self.displayRotationDegrees = UprightPageSpace.normalizeRotation(displayRotationDegrees)
    }
}

// MARK: - 4. Pre-Compiled Table-Driven Academic Layout Grammar (Zero Runtime Regex Compilation)

enum AcademicLayoutGrammar {
    static let romanTable: [(roman: String, value: Int)] = [
        ("I", 1), ("II", 2), ("III", 3), ("IV", 4), ("V", 5), ("VI", 6),
        ("VII", 7), ("VIII", 8), ("IX", 9), ("X", 10), ("XI", 11), ("XII", 12)
    ]

    static let romanOnlyRegex = try! NSRegularExpression(pattern: #"^[IVX]{1,4}$"#)
    static let coreNumberPrefixRegex = try! NSRegularExpression(pattern: #"^([A-Za-z]?(?:\.\d+|\d+(?:\.\d+)?))"#)
    static let splitPrefixIntRegex = try! NSRegularExpression(pattern: #"^([A-Za-z]?\.?)(\d+)$"#)
    static let fourDigitYearRegex = try! NSRegularExpression(pattern: #"^(?:19|20)\d{2}[a-z]?$"#)
    static let trailingYearLineRegex = try! NSRegularExpression(pattern: #"(?:19|20)\d{2}[a-z]?[\)\]\.,;:]*$"#)

    struct FloatKindPatternSpec {
        let formalHeader: NSRegularExpression
        let anchoredNumber: NSRegularExpression
        let anywhereNumber: NSRegularExpression

        init(keywordPattern kw: String) {
            let headerTail = #"[ \t]*([A-Za-z]?(?:\.\d+|\d+(?:\.\d+)?)|[IVX]{1,4}\b)(?![0-9a-zA-Z])(?:[ \t]*[\|:\.\-—–：]|[ \t]+[A-Z\p{Han}\(0-9]|[ \t]*$)"#
            let numTail = #"\s*([A-Za-z]?(?:\.\d+|\d+(?:\.\d+)?)|[IVXLCDM]+)\b"#
            self.formalHeader = try! NSRegularExpression(pattern: #"^(?:[•▪\-\*\s])*"# + kw + headerTail, options: [.caseInsensitive])
            self.anchoredNumber = try! NSRegularExpression(pattern: #"^(?:[•▪\-\*\s])*"# + kw + numTail, options: [.caseInsensitive])
            self.anywhereNumber = try! NSRegularExpression(pattern: #"(?:^|\b)"# + kw + numTail, options: [.caseInsensitive])
        }
    }

    static let floatPatterns: [HoverPeekTargetKind: FloatKindPatternSpec] = [
        .figure: FloatKindPatternSpec(keywordPattern: #"(?:Extended\s+Data\s+|Supplementary\s+)?(?:Figures?|Figs?\.?|Schemes?|图|附图)"#),
        .table: FloatKindPatternSpec(keywordPattern: #"(?:Extended\s+Data\s+|Supplementary\s+)?(?:Tables?|Tabs?\.?|表|附表)"#),
    ]
    static let inlineProseVerbAfterNumberRegex = try! NSRegularExpression(
        pattern: #"^(?:shows?|illustrates?|depicts?|presents?|summarizes?|lists?|compares?|demonstrates?|indicates?|reveals?|plots?|displays?|gives?|provides?|is|are|was|were|has|have|can|may|will)\b"#
    )
    static let equationRightTagRegex = try! NSRegularExpression(
        pattern: #"(?:^|[\s\]\)\}\|√/+\-−=0-9.,])[\(\[ð]\s*([A-Za-z]?\d+(?:\.\d+)?[a-z]?)\s*[\)\]Þ]\s*$"#
    )
    static let requestedEquationLabelRegex = try! NSRegularExpression(
        pattern: #"(?:Eqs?\.?|Equations?|式|公式)\s*[\(\[]?\s*([A-Za-z]?\d+(?:\.\d+)?[a-z]?)"#,
        options: [.caseInsensitive]
    )
    static let proseGrammarRegex = try! NSRegularExpression(
        pattern: #"\b(?:the|is|are|was|were|be|been|that|which|this|these|those|from|into|between|according|calculated|computed|defined|expressed|given|obtained|described|shown|represents|denotes|follows|during|under|using)\b"#,
        options: [.caseInsensitive]
    )
    static let whereLeadRegex = try! NSRegularExpression(
        pattern: #"^(?:where|with|here|for|and|or|in\s+which|subject\s+to|such\s+that|since|because|while|from|using|then|thus|hence|therefore|式中|其中)\b"#,
        options: [.caseInsensitive]
    )
    static let footnotePrefixRegex = try! NSRegularExpression(
        pattern: #"^(?:[\*\†\‡\§¶]|Note[s]?[:\.\s]|Source[s]?[:\.\s]|注[:：\s]|[a-f1-6][\s\.\)]|[1-6][A-Z]|[1-6]\s+[A-Z])"#
    )
    static let standalonePageNumRegex = try! NSRegularExpression(
        pattern: #"^(?:S?\d{1,4}|[ivxlcdm]{1,5}|-\s*\d{1,4}\s*-|Page\s+\d+(?:\s+of\s+\d+)?)$"#,
        options: [.caseInsensitive]
    )
    static let sidePageNumRegex = try! NSRegularExpression(
        pattern: #"^(?:S?\d{1,4}|[ivxlcdm]{1,5})$"#,
        options: [.caseInsensitive]
    )
    static let pureDigitsShortRegex = try! NSRegularExpression(pattern: #"^\d{1,4}$"#)
    static let referencesHeadingRegex = try! NSRegularExpression(
        pattern: #"^(?:\d+\.?\s*)?(?:References|Bibliography|Literature\s+Cited|Works\s+Cited|参考文献)$"#,
        options: [.caseInsensitive]
    )
    static let numberedRefLineRegex = try! NSRegularExpression(
        pattern: #"^\s*(?:\[(\d{1,3})\]|\((\d{1,3})\)|(\d{1,3})\.)\s+[A-Z\p{Han}]"#
    )

    private static let hardMathOps: Set<UnicodeScalar> = ["=", "∑", "∏", "∫", "∂", "∇", "√", "±", "×", "÷", "≤", "≥", "≠", "≈", "∝"]
    private static let softMathOps: Set<UnicodeScalar> = ["+", "−", "·", "⋅", "∙", "/", "{", "}", "μ", "ρ", "η", "θ", "λ", "Δ"]

    @inline(__always)
    static func matches(_ regex: NSRegularExpression, in text: String) -> Bool {
        let ns = text as NSString
        return regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) != nil
    }

    static func romanToInt(_ s: String) -> Int? {
        let up = s.uppercased()
        return romanTable.first(where: { $0.roman == up })?.value
    }

    static func intToRoman(_ n: Int) -> String? {
        romanTable.first(where: { $0.value == n })?.roman
    }

    static func isFourDigitYear(_ token: String) -> Bool {
        matches(fourDigitYearRegex, in: token)
    }

    static func stripSubpanelSuffix(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        if matches(romanOnlyRegex, in: trimmed) { return trimmed }
        let ns = trimmed as NSString
        guard let m = coreNumberPrefixRegex.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)),
              m.range(at: 1).location != NSNotFound else {
            return trimmed
        }
        return ns.substring(with: m.range(at: 1))
    }

    static func splitPrefixAndInt(_ raw: String) -> (prefix: String, value: Int)? {
        let base = stripSubpanelSuffix(raw)
        let ns = base as NSString
        guard let m = splitPrefixIntRegex.firstMatch(in: base, range: NSRange(location: 0, length: ns.length)),
              let v = Int(ns.substring(with: m.range(at: 2))) else {
            return nil
        }
        return (ns.substring(with: m.range(at: 1)), v)
    }

    static func formalCaptionHeader(_ text: String, kind: HoverPeekTargetKind) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let spec = floatPatterns[kind] else { return nil }
        let ns = trimmed as NSString
        guard let m = spec.formalHeader.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)),
              m.range(at: 1).location != NSNotFound else { return nil }
        let num = stripSubpanelSuffix(ns.substring(with: m.range(at: 1)))
        let matchedPrefix = ns.substring(with: m.range)
        let lower = matchedPrefix.lowercased()
        let hasDelim = (matchedPrefix.contains(".") && !lower.hasSuffix("fig.") && !lower.hasSuffix("figs.") && !lower.hasSuffix("tab.") && !lower.hasSuffix("tabs."))
            || [":", "：", "|", "—", "–"].contains(where: matchedPrefix.contains)
        if !hasDelim && (m.range.location + m.range.length) < ns.length {
            let tail = ns.substring(from: m.range(at: 1).location + m.range(at: 1).length).trimmingCharacters(in: .whitespaces)
            if matches(inlineProseVerbAfterNumberRegex, in: tail) { return nil }
        }
        return num
    }

    static func extractFloatNumber(from text: String, kind: HoverPeekTargetKind, allowAnywhere: Bool = false) -> String? {
        if !allowAnywhere, let strict = formalCaptionHeader(text, kind: kind) { return strict }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let spec = floatPatterns[kind] else { return nil }
        let rx = allowAnywhere ? spec.anywhereNumber : spec.anchoredNumber
        let ns = trimmed as NSString
        guard let m = rx.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)),
              m.range(at: 1).location != NSNotFound else { return nil }
        return stripSubpanelSuffix(ns.substring(with: m.range(at: 1)))
    }

    static func extractEquationNumber(from text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let last = trimmed.last, last == "." || last == "," || last == ";" || last == ":" { return nil }
        let ns = trimmed as NSString
        guard let m = equationRightTagRegex.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)),
              m.range(at: 1).location != NSNotFound else { return nil }
        let tok = ns.substring(with: m.range(at: 1))
        return isFourDigitYear(tok) ? nil : tok
    }

    static func extractRequestedNumber(from label: String?, kind: HoverPeekTargetKind) -> String? {
        guard let label = label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty else { return nil }
        switch kind {
        case .figure, .table:
            return extractFloatNumber(from: label, kind: kind, allowAnywhere: true)
        case .equation:
            if let direct = extractEquationNumber(from: label) { return direct }
            let ns = label as NSString
            if let m = requestedEquationLabelRegex.firstMatch(in: label, range: NSRange(location: 0, length: ns.length)),
               m.range(at: 1).location != NSNotFound {
                let tok = ns.substring(with: m.range(at: 1))
                return isFourDigitYear(tok) ? nil : tok
            }
            return nil
        default:
            return nil
        }
    }

    static func plainAlphabeticWordCount(_ text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == ";" || $0 == ":" || $0 == "." })
            .filter { tok in
                tok.count >= 3 && tok.unicodeScalars.allSatisfy { CharacterSet.letters.contains($0) || $0 == "-" }
            }
            .count
    }

    static func cjkCount(_ text: String) -> Int {
        text.unicodeScalars.filter { $0.value >= 0x4E00 && $0.value <= 0x9FFF }.count
    }

    static func hasProseSentenceGrammar(_ text: String) -> Bool {
        matches(proseGrammarRegex, in: text)
    }

    static func hasDisplayedMathSignature(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !hasProseSentenceGrammar(t) else { return false }
        let plainWords = plainAlphabeticWordCount(t), cjk = cjkCount(t)
        guard cjk < 8 else { return false }

        var hard = 0, soft = 0
        for sc in t.unicodeScalars {
            if hardMathOps.contains(sc) { hard += 1 }
            if softMathOps.contains(sc) { soft += 1 }
        }
        if hard >= 1 && (hard + soft) >= 2 && cjk <= 4 { return true }
        if soft >= 3 && plainWords <= 8 && cjk <= 4 { return true }
        if hard >= 1 && plainWords <= 4 && cjk <= 4 { return true }
        if soft >= 2 && plainWords <= 4 && cjk <= 4 { return true }
        if let f = t.first, (f == "+" || f == "−" || f == "=" || f == "×" || f == "·"), plainWords <= 7 { return true }
        return false
    }

    static func isProseOrWhereBarrierLine(
        _ text: String,
        lineRect: CGRect,
        colMinX: CGFloat,
        colWidth: CGFloat,
        insideYOLOFormula: Bool = false
    ) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return false }
        if formalCaptionHeader(t, kind: .figure) != nil || formalCaptionHeader(t, kind: .table) != nil {
            return true
        }
        let plainWords = plainAlphabeticWordCount(t), cjk = cjkCount(t)
        if matches(whereLeadRegex, in: t) && (plainWords >= 2 || cjk >= 2) { return true }
        if insideYOLOFormula { return hasProseSentenceGrammar(t) && plainWords >= 5 }
        if hasDisplayedMathSignature(t) { return false }
        if plainWords >= 5 || (cjk >= 7 && (t.contains("，") || t.contains("。") || t.contains("：") || cjk >= 9)) {
            return true
        }
        if abs(lineRect.minX - colMinX) <= 26.0
            && (t.hasSuffix(":") || t.hasSuffix(".") || t.hasSuffix("：") || t.hasSuffix("。"))
            && (plainWords >= 1 || cjk >= 3) { return true }
        if abs(lineRect.minX - colMinX) <= 16.0 && !t.contains("=") && matches(trailingYearLineRegex, in: t) {
            return true
        }
        return lineRect.width >= colWidth * 0.72 && plainWords >= 3 && !t.contains("=")
            && (hasProseSentenceGrammar(t) || plainWords >= 5)
    }
}

// MARK: - 5. Single & Multi-Target Cross-Reference Link Classifier

public enum HoverPeekLinkClassifier {
    private struct ExplicitRule {
        let kind: HoverPeekTargetKind
        let matchRegex: NSRegularExpression
        let keywordRegex: NSRegularExpression
    }

    private static let explicitRules: [ExplicitRule] = [
        ExplicitRule(
            kind: .figure,
            matchRegex: try! NSRegularExpression(
                pattern: #"(?i)(?:\b(?:extended\s+data\s+|supplementary\s+)?(?:figures?|figs?\.?|schemes?)[ \t\r\n]*([A-Z]?(?:\.\d+|\d+(?:\.\d+)?)(?:[a-zA-Z](?:[–\-,\s]+[a-zA-Z])*)?|[IVX]{1,4}\b)|(?:图|附图)[ \t]*([A-Z]?\d+(?:\.\d+)?[a-zA-Z]?))"#
            ),
            keywordRegex: try! NSRegularExpression(
                pattern: #"(?i)(?:\b(?:extended\s+data\s+|supplementary\s+)?(?:figures?|figs?\.?|schemes?)\b|图|附图)"#
            )
        ),
        ExplicitRule(
            kind: .table,
            matchRegex: try! NSRegularExpression(
                pattern: #"(?i)(?:\b(?:extended\s+data\s+|supplementary\s+)?(?:tables?|tabs?\.?)[ \t\r\n]*([A-Z]?(?:\.\d+|\d+(?:\.\d+)?)[a-zA-Z]?|[IVX]{1,4}\b)|(?:表|附表)[ \t]*([A-Z]?\d+(?:\.\d+)?[a-zA-Z]?))"#
            ),
            keywordRegex: try! NSRegularExpression(
                pattern: #"(?i)(?:\b(?:extended\s+data\s+|supplementary\s+)?(?:tables?|tabs?\.?)\b|表|附表)"#
            )
        ),
        ExplicitRule(
            kind: .equation,
            matchRegex: try! NSRegularExpression(
                pattern: #"(?i)(?:\b(?:equations?|eqs?\.?)[ \t\r\n]*\(?([A-Z]?(?:\.\d+|\d+(?:\.\d+)?)[a-z]?)\)?|(?:式|公式)[ \t]*\(?([A-Z]?\d+(?:\.\d+)?[a-z]?)\)?)"#
            ),
            keywordRegex: try! NSRegularExpression(
                pattern: #"(?i)(?:\b(?:equations?|eqs?\.?)\b|式|公式)"#
            )
        )
    ]

    private static let bareTokenRegex = try! NSRegularExpression(
        pattern: #"^\s*[\(\[]?\s*([A-Z]?(?:\.\d+|\d+(?:\.\d+)?)(?:[a-zA-Z](?:[–\-,\s]+[a-zA-Z])*)?|[IVX]{1,4})\s*[\)\]]?[.,;:]?\s*$"#
    )
    private static let bareParenEquationRegex = try! NSRegularExpression(
        pattern: #"^\s*\(\s*([A-Z]?\d+(?:\.\d+)?[a-z]?)\s*\)[.,;:]?\s*$"#
    )
    private static let numericRefRegex = try! NSRegularExpression(pattern: #"^\s*\[?\s*(\d{1,3})\s*\]?\s*$"#)
    private static let authorYearRefRegex = try! NSRegularExpression(pattern: #"\b(?:19|20)\d{2}[a-z]?\b"#)
    private static let sentenceBoundaryRegex = try! NSRegularExpression(pattern: #"\.\s+[A-Z]"#)
    private static let multiClauseRegex = try! NSRegularExpression(
        pattern: #"(?i)(?:\b(?:extended\s+data\s+|supplementary\s+)?(figures?|figs?\s*\.?|schemes?|tables?|tabs?\s*\.?|equations?|eqs?\s*\.?)|(图|附图|表|附表|式|公式))[ \t\r\n]*((?:\(?\s*(?:[A-Z]?(?:\.\d+|\d+(?:\.\d+)?)[a-zA-Z]?\b|[IVX]{1,4}\b)\s*\)?(?:[ \t\r\n]*(?:[–\-—~〜至到]|to\b|,|、|&|\band\b|\bor\b|和|与|及|以及)[ \t\r\n]*(?!(?:extended\s+data\s+|supplementary\s+)?(?:figures?|figs?\b|schemes?|tables?|tabs?\b|equations?|eqs?\b)|图|附图|表|附表|式|公式)\(?\s*(?:[A-Z]?(?:\.\d+|\d+(?:\.\d+)?)[a-zA-Z]?\b|[IVX]{1,4}\b|[a-hA-H]\b)\s*\)?)*))"#
    )
    private static let tokenOrRangeRegex = try! NSRegularExpression(
        pattern: #"(?i)\(?\s*([A-Z]?(?:\.\d+|\d+(?:\.\d+)?)[a-zA-Z]?\b|[IVX]{1,4}\b|[a-hA-H]\b)\s*\)?(?:[ \t\r\n]*([–\-—~〜至到]|to\b)[ \t\r\n]*\(?\s*([A-Z]?(?:\.\d+|\d+(?:\.\d+)?)[a-zA-Z]?\b|[IVX]{1,4}\b|[a-hA-H]\b)\s*\)?)?"#
    )
    private static let pureCoordinatorBridgeRegex = try! NSRegularExpression(
        pattern: #"(?i)^[ \t\r\n]*(?:[,、&]|and\b|or\b|as\s+well\s+as\b|plus\b|with\b|和|与|及|以及|[ \t\r\n])+[ \t\r\n]*$"#
    )
    private static let trailingConnectorTrimRegex = try! NSRegularExpression(
        pattern: #"(?i)[ \t\r\n]*(?:[,、&]|\band\b|\bor\b|和|与|及|以及)[ \t\r\n]*$"#
    )

    public static func stripSubpanelSuffix(_ raw: String) -> String {
        AcademicLayoutGrammar.stripSubpanelSuffix(raw)
    }

    public static func canonicalDedupKey(_ item: HoverPeekLinkClassification) -> String {
        let num = item.kind.preferredLookupNumber(baseNumber: item.baseNumber, targetNumber: item.targetNumber) ?? ""
        return "\(item.kind.rawValue):\(num.uppercased())"
    }

    public static func classify(linkText: String?, exactText: String? = nil) -> HoverPeekLinkClassification {
        let exact = exactText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let context = linkText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if !exact.isEmpty, let hit = matchExplicitKind(in: exact, preferLast: false) {
            return hit
        }

        let scopedContext: String = {
            guard !context.isEmpty, !exact.isEmpty,
                  let r = context.range(of: exact, options: .backwards) else {
                return context
            }
            return String(context[..<r.upperBound])
        }()

        if !exact.isEmpty {
            let nsExact = exact as NSString
            if let m = bareTokenRegex.firstMatch(in: exact, range: NSRange(location: 0, length: nsExact.length)),
               let exactToken = firstCaptured(m, in: nsExact, groups: [1]),
               !AcademicLayoutGrammar.isFourDigitYear(exactToken),
               !scopedContext.isEmpty,
               let kwHit = nearestPrecedingKeywordKind(in: scopedContext) {
                return buildClassification(kind: kwHit.kind, isZh: kwHit.isZh, number: exactToken)
            }
        }

        if !scopedContext.isEmpty, let hit = matchExplicitKind(in: scopedContext, preferLast: true) {
            return hit
        }

        let bareEqSource: String? = !exact.isEmpty
            ? ((exact.contains("(") && exact.contains(")")) ? exact : nil)
            : context
        if let src = bareEqSource, !src.isEmpty {
            let ns = src as NSString
            if let m = bareParenEquationRegex.firstMatch(in: src, range: NSRange(location: 0, length: ns.length)),
               let num = firstCaptured(m, in: ns, groups: [1]),
               !AcademicLayoutGrammar.isFourDigitYear(num) {
                return HoverPeekLinkClassification(
                    kind: .equation,
                    displayLabel: "Eq. (\(num))",
                    targetNumber: num,
                    baseNumber: stripSubpanelSuffix(num),
                    isBareParenthesizedEquation: true
                )
            }
        }

        let candidate = !exact.isEmpty ? exact : context
        if !candidate.isEmpty {
            let ns = candidate as NSString
            let full = NSRange(location: 0, length: ns.length)
            if let m = numericRefRegex.firstMatch(in: candidate, range: full),
               let num = firstCaptured(m, in: ns, groups: [1]) {
                return HoverPeekLinkClassification(kind: .reference, displayLabel: "[\(num)]", targetNumber: num, baseNumber: num)
            }
            if authorYearRefRegex.firstMatch(in: candidate, range: full) != nil {
                return HoverPeekLinkClassification(kind: .reference, displayLabel: String(candidate.prefix(24)), targetNumber: nil, baseNumber: nil)
            }
        }

        return HoverPeekLinkClassification(kind: .generic, displayLabel: nil, targetNumber: nil, baseNumber: nil)
    }

    public static func classifyMulti(linkText: String?, exactText: String? = nil) -> HoverPeekMultiClassification {
        let primary = classify(linkText: linkText, exactText: exactText)
        guard primary.kind.isHoverPeekEnabled else {
            return HoverPeekMultiClassification(items: [primary], groupSummaryLabel: primary.displayLabel)
        }

        let exact = exactText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawContext = linkText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let source = !rawContext.isEmpty ? rawContext : exact
        guard !source.isEmpty else {
            return HoverPeekMultiClassification(items: [primary], groupSummaryLabel: primary.displayLabel)
        }

        let ns = source as NSString
        let clauseMatches = multiClauseRegex.matches(in: source, range: NSRange(location: 0, length: ns.length))
        struct ClauseGroup {
            var span: NSRange
            var items: [HoverPeekLinkClassification]
        }

        var clauses: [ClauseGroup] = []
        for m in clauseMatches where m.range(at: 3).location != NSNotFound {
            let enKw = m.range(at: 1).location != NSNotFound ? ns.substring(with: m.range(at: 1)).lowercased() : ""
            let zhKw = m.range(at: 2).location != NSNotFound ? ns.substring(with: m.range(at: 2)) : ""
            var exprRange = m.range(at: 3)
            var expr = ns.substring(with: exprRange)

            if let tm = trailingConnectorTrimRegex.firstMatch(in: expr, range: NSRange(location: 0, length: (expr as NSString).length)),
               tm.range.location > 0 {
                expr = (expr as NSString).substring(to: tm.range.location)
                exprRange = NSRange(location: exprRange.location, length: tm.range.location)
            }

            let kind: HoverPeekTargetKind = (enKw.hasPrefix("tab") || zhKw.contains("表")) ? .table
                : ((enKw.hasPrefix("eq") || zhKw.contains("式")) ? .equation : .figure)
            let expanded = expandClauseItems(kind: kind, isZh: !zhKw.isEmpty, expr: expr)
            guard !expanded.isEmpty else { continue }
            let actualSpan = NSRange(location: m.range.location, length: (exprRange.location + exprRange.length) - m.range.location)
            clauses.append(ClauseGroup(span: actualSpan, items: expanded))
        }
        guard !clauses.isEmpty else {
            return HoverPeekMultiClassification(items: [primary], groupSummaryLabel: primary.displayLabel)
        }

        var mergedGroups: [ClauseGroup] = [clauses[0]]
        for next in clauses.dropFirst() {
            let prev = mergedGroups[mergedGroups.count - 1]
            let bridgeStart = prev.span.location + prev.span.length
            let bridgeLen = next.span.location - bridgeStart
            let canMerge: Bool = {
                guard bridgeLen >= 0 && bridgeLen <= 24 else { return false }
                let bridge = bridgeLen == 0 ? "," : ns.substring(with: NSRange(location: bridgeStart, length: bridgeLen))
                return AcademicLayoutGrammar.matches(pureCoordinatorBridgeRegex, in: bridge)
            }()
            if canMerge {
                let unionSpan = NSRange(location: prev.span.location, length: (next.span.location + next.span.length) - prev.span.location)
                mergedGroups[mergedGroups.count - 1] = ClauseGroup(span: unionSpan, items: prev.items + next.items)
            } else {
                mergedGroups.append(next)
            }
        }

        let primaryKey = canonicalDedupKey(primary)
        let activeGroup: ClauseGroup? = {
            if !exact.isEmpty,
               let rx = try? NSRegularExpression(pattern: NSRegularExpression.escapedPattern(for: exact)) {
                let exactRanges = rx.matches(in: source, range: NSRange(location: 0, length: ns.length)).map(\.range)
                for requirePrimary in [true, false] {
                    for er in exactRanges {
                        if let hit = mergedGroups.first(where: {
                            NSIntersectionRange($0.span, er).length > 0
                                && (!requirePrimary || $0.items.contains { canonicalDedupKey($0) == primaryKey })
                        }) { return hit }
                    }
                }
            }
            return mergedGroups.first { $0.items.contains { canonicalDedupKey($0) == primaryKey } }
        }()

        guard let chosen = activeGroup else {
            return HoverPeekMultiClassification(items: [primary], groupSummaryLabel: primary.displayLabel)
        }

        let maxItems = HoverPeekMultiClassification.maxSimultaneousItems
        var seen = Set<String>()
        var uniqueItems: [HoverPeekLinkClassification] = []
        for item in chosen.items where item.kind.isHoverPeekEnabled {
            if seen.insert(canonicalDedupKey(item)).inserted {
                uniqueItems.append(item)
                if uniqueItems.count >= maxItems { break }
            }
        }
        guard !uniqueItems.isEmpty else {
            return HoverPeekMultiClassification(items: [primary], groupSummaryLabel: primary.displayLabel)
        }
        let summary = uniqueItems.count == 1
            ? uniqueItems[0].displayLabel
            : uniqueItems.compactMap(\.displayLabel).joined(separator: " · ")
        return HoverPeekMultiClassification(items: uniqueItems, groupSummaryLabel: summary)
    }

    // MARK: Private Classifier Helpers

    private static func buildClassification(kind: HoverPeekTargetKind, isZh: Bool, number: String) -> HoverPeekLinkClassification {
        let base = stripSubpanelSuffix(number)
        let label: String
        switch kind {
        case .figure:   label = isZh ? "图 \(base)" : "Fig. \(base)"
        case .table:    label = isZh ? "表 \(base)" : "Table \(base)"
        case .equation: label = "Eq. (\(number))"
        default:        label = number
        }
        return HoverPeekLinkClassification(kind: kind, displayLabel: label, targetNumber: number, baseNumber: base)
    }

    private static func nearestPrecedingKeywordKind(in scopedContext: String) -> (kind: HoverPeekTargetKind, isZh: Bool)? {
        let ns = scopedContext as NSString
        let range = NSRange(location: 0, length: ns.length)
        var best: (kind: HoverPeekTargetKind, range: NSRange)?
        for rule in explicitRules {
            if let m = rule.keywordRegex.matches(in: scopedContext, range: range).last,
               best == nil || m.range.location > best!.range.location {
                best = (rule.kind, m.range)
            }
        }
        guard let hit = best else { return nil }
        let bridge = ns.substring(from: hit.range.location + hit.range.length)
        guard bridge.count <= 64, !AcademicLayoutGrammar.matches(sentenceBoundaryRegex, in: bridge) else {
            return nil
        }
        let kw = ns.substring(with: hit.range)
        return (hit.kind, kw.contains("图") || kw.contains("表") || kw.contains("式"))
    }

    private static func matchExplicitKind(in text: String, preferLast: Bool) -> HoverPeekLinkClassification? {
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        var chosen: (kind: HoverPeekTargetKind, match: NSTextCheckingResult)?
        for rule in explicitRules {
            let matches = rule.matchRegex.matches(in: text, range: range)
            guard let m = preferLast ? matches.last : matches.first else { continue }
            if let cur = chosen {
                let better = preferLast ? (m.range.location > cur.match.range.location) : (m.range.location < cur.match.range.location)
                if better { chosen = (rule.kind, m) }
            } else {
                chosen = (rule.kind, m)
            }
        }
        guard let win = chosen, let num = firstCaptured(win.match, in: ns, groups: [1, 2]) else { return nil }
        let sub = ns.substring(with: win.match.range)
        return buildClassification(
            kind: win.kind,
            isZh: sub.contains("图") || sub.contains("表") || sub.contains("式"),
            number: num
        )
    }

    private static func firstCaptured(_ match: NSTextCheckingResult, in ns: NSString, groups: [Int]) -> String? {
        for g in groups where g < match.numberOfRanges {
            let r = match.range(at: g)
            if r.location != NSNotFound && r.length > 0 { return ns.substring(with: r) }
        }
        return nil
    }

    private static func isPureSubpanelLetter(_ tok: String, kind: HoverPeekTargetKind) -> Bool {
        guard tok.count == 1, let ch = tok.first, ch.isASCII && ch.isLetter else { return false }
        if kind == .table && (tok == "I" || tok == "V" || tok == "X") { return false }
        return true
    }

    private static func expandClauseItems(kind: HoverPeekTargetKind, isZh: Bool, expr: String) -> [HoverPeekLinkClassification] {
        let ns = expr as NSString
        let matches = tokenOrRangeRegex.matches(in: expr, range: NSRange(location: 0, length: ns.length))
        var results: [HoverPeekLinkClassification] = []
        var lastHadNumber = false

        for m in matches where m.range(at: 1).location != NSNotFound {
            let startRaw = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            if startRaw.isEmpty || AcademicLayoutGrammar.isFourDigitYear(startRaw) { continue }
            if isPureSubpanelLetter(startRaw, kind: kind) && (lastHadNumber || kind != .table) { continue }

            if m.range(at: 2).location != NSNotFound && m.range(at: 3).location != NSNotFound {
                let endRaw = ns.substring(with: m.range(at: 3)).trimmingCharacters(in: .whitespacesAndNewlines)
                if isPureSubpanelLetter(endRaw, kind: kind) {
                    results.append(buildClassification(kind: kind, isZh: isZh, number: startRaw))
                    lastHadNumber = true
                    continue
                }
                if let s = AcademicLayoutGrammar.splitPrefixAndInt(startRaw),
                   let e = AcademicLayoutGrammar.splitPrefixAndInt(endRaw),
                   (e.prefix.isEmpty || e.prefix.caseInsensitiveCompare(s.prefix) == .orderedSame),
                   e.value >= s.value, (e.value - s.value) <= 12 {
                    for v in s.value...e.value {
                        results.append(buildClassification(kind: kind, isZh: isZh, number: "\(s.prefix)\(v)"))
                    }
                    lastHadNumber = true
                    continue
                }
                if let rStart = AcademicLayoutGrammar.romanToInt(startRaw),
                   let rEnd = AcademicLayoutGrammar.romanToInt(endRaw),
                   rEnd >= rStart, (rEnd - rStart) <= 10 {
                    for v in rStart...rEnd {
                        if let rTok = AcademicLayoutGrammar.intToRoman(v) {
                            results.append(buildClassification(kind: kind, isZh: isZh, number: rTok))
                        }
                    }
                    lastHadNumber = true
                    continue
                }
                results.append(buildClassification(kind: kind, isZh: isZh, number: startRaw))
                if !AcademicLayoutGrammar.isFourDigitYear(endRaw) && !isPureSubpanelLetter(endRaw, kind: kind) {
                    results.append(buildClassification(kind: kind, isZh: isZh, number: endRaw))
                }
                lastHadNumber = true
            } else {
                results.append(buildClassification(kind: kind, isZh: isZh, number: startRaw))
                lastHadNumber = true
            }
        }
        return results
    }
}

// MARK: - 6. Unified Hover Peek Geometry Facade & Content-Aware Pixel Isolator

public enum HoverPeekGeometry {
    private static func clampFinite(_ value: CGFloat?, min minVal: CGFloat, max maxVal: CGFloat) -> CGFloat? {
        guard let v = value, v.isFinite, abs(v) < 1e7 else { return nil }
        return Swift.min(Swift.max(v, minVal), maxVal)
    }

    static func findLongestWhiteGutterRun(
        pixels: [UInt8], stride: Int, rows: ClosedRange<Int>, cols: ClosedRange<Int>,
        maxInkPerCol: Int, threshold: UInt8
    ) -> (start: Int, length: Int)? {
        guard cols.lowerBound <= cols.upperBound, rows.lowerBound <= rows.upperBound else { return nil }
        var runStart = -1, bestStart = -1, bestLen = 0
        for col in cols {
            var colInk = 0
            for row in rows where pixels[row * stride + col] < threshold {
                colInk += 1
                if colInk > maxInkPerCol { break }
            }
            if colInk <= maxInkPerCol {
                if runStart < 0 { runStart = col }
                let len = col - runStart + 1
                if len > bestLen { bestLen = len; bestStart = runStart }
            } else {
                runStart = -1
            }
        }
        return bestLen > 0 ? (bestStart, bestLen) : nil
    }

    static func tightInkPixelBounds(
        pixels: [UInt8], stride: Int, rows: ClosedRange<Int>, cols: ClosedRange<Int>, threshold: UInt8
    ) -> (top: Int, bot: Int, left: Int, right: Int)? {
        guard rows.lowerBound <= rows.upperBound, cols.lowerBound <= cols.upperBound else { return nil }
        var top = rows.upperBound, bot = rows.lowerBound, left = cols.upperBound, right = cols.lowerBound, found = false
        for r in rows {
            let base = r * stride
            for c in cols where pixels[base + c] < threshold {
                found = true
                if r < top { top = r }
                if r > bot { bot = r }
                if c < left { left = c }
                if c > right { right = c }
            }
        }
        return found ? (top, bot, left, right) : nil
    }

    /// Partitions `count` preview items into balanced multi-row grid rows with strictly `1 <= row.count <= maxPerRow`.
    public static func partitionGridRows(
        count: Int,
        maxPerRow: Int = HoverPeekConfig.shared.maxGridColumns
    ) -> [[Int]] {
        guard count > 0 else { return [] }
        let cap = max(1, maxPerRow)
        if count <= cap { return [Array(0..<count)] }
        if count == 4 && cap == 3 { return [[0, 1], [2, 3]] }
        var rows: [[Int]] = []
        var idx = 0
        while idx < count {
            let end = min(count, idx + cap)
            rows.append(Array(idx..<end))
            idx = end
        }
        return rows
    }

    /// Pure geometric fallback crop strictly bounded inside `pageBounds`.
    public static func computeCrop(
        pageBounds: CGRect,
        destinationPoint: CGPoint?,
        widthRatio: CGFloat = 0.90,
        aspectRatio: CGFloat = 0.54
    ) -> HoverPeekCropResult {
        guard pageBounds.width > 1, pageBounds.height > 1,
              pageBounds.minX.isFinite, pageBounds.minY.isFinite,
              pageBounds.width.isFinite, pageBounds.height.isFinite else {
            return HoverPeekCropResult(cropRect: CGRect(x: 0, y: 0, width: 1, height: 1), focusRatioFromTop: 0.25)
        }

        let clampedWidthRatio = min(max(widthRatio.isFinite ? widthRatio : 0.90, 0.25), 1.0)
        let safeAspect = aspectRatio.isFinite ? max(0.25, aspectRatio) : 0.54
        let cropW = min(pageBounds.width, pageBounds.width * clampedWidthRatio)
        let cropH = min(pageBounds.height, max(min(80, pageBounds.height), cropW * safeAspect))

        let centerX = clampFinite(destinationPoint?.x, min: pageBounds.minX, max: pageBounds.maxX) ?? pageBounds.midX
        let clampedMinX = min(max(centerX - cropW * 0.5, pageBounds.minX), pageBounds.maxX - cropW)
        let anchorY = clampFinite(destinationPoint?.y, min: pageBounds.minY, max: pageBounds.maxY) ?? (pageBounds.maxY - cropH * 0.22)
        let clampedMinY = min(max(anchorY - cropH * 0.74, pageBounds.minY), pageBounds.maxY - cropH)

        let cropRect = CGRect(x: clampedMinX, y: clampedMinY, width: cropW, height: cropH)
        let distFromTop = max(0, min(cropH, cropRect.maxY - anchorY))
        return HoverPeekCropResult(cropRect: cropRect, focusRatioFromTop: cropH > 0 ? distFromTop / cropH : 0.25)
    }

    /// Exact-number-verified single-page crop lookup in Upright Display Space.
    public static func computeSmartCropExactNumber(
        forPage page: PDFPage,
        destinationPoint: CGPoint?,
        kind: HoverPeekTargetKind,
        baseNumber: String?,
        targetNumber: String?,
        displayLabel: String?
    ) -> HoverPeekCropResult? {
        guard kind.isHoverPeekEnabled else { return nil }
        let space = UprightPageSpace(page: page)
        guard space.uprightBounds.width > 1, space.uprightBounds.height > 1 else { return nil }
        let desired = kind.preferredLookupNumber(baseNumber: baseNumber, targetNumber: targetNumber)

        return DocLayoutCoreMLEngine.shared.resolveSmartCrop(
            on: page,
            targetPoint: destinationPoint,
            kind: kind,
            baseNumber: baseNumber,
            targetNumber: targetNumber,
            displayLabel: displayLabel,
            requireExactNumberMatch: desired != nil,
            allowVectorOnlyWhenDetached: true
        )
    }

    /// High-precision whole-float & multi-line equation isolator returning Upright Display Space coordinates.
    public static func computeSmartCrop(
        forPage page: PDFPage,
        destinationPoint: CGPoint?,
        linkText: String? = nil,
        exactLinkText: String? = nil
    ) -> HoverPeekCropResult {
        let space = UprightPageSpace(page: page)
        let upBounds = space.uprightBounds
        guard upBounds.width > 1, upBounds.height > 1 else {
            return HoverPeekCropResult(cropRect: upBounds, focusRatioFromTop: 0.25)
        }

        let cls = HoverPeekLinkClassifier.classify(linkText: linkText, exactText: exactLinkText)

        if cls.kind == .equation && cls.isBareParenthesizedEquation,
           DocLayoutCoreMLEngine.isBibliographicReferenceTarget(on: page, eqNumber: cls.baseNumber ?? cls.targetNumber) {
            let fallback = computeCrop(pageBounds: upBounds, destinationPoint: space.clampedUprightPoint(fromRaw: destinationPoint))
            return HoverPeekCropResult(
                cropRect: fallback.cropRect,
                focusRatioFromTop: fallback.focusRatioFromTop,
                targetKind: .reference,
                displayLabel: cls.displayLabel,
                isValidTarget: false
            )
        }

        if cls.kind.isHoverPeekEnabled,
           let unifiedHit = DocLayoutCoreMLEngine.shared.resolveSmartCrop(
               on: page,
               targetPoint: destinationPoint,
               kind: cls.kind,
               baseNumber: cls.baseNumber,
               targetNumber: cls.targetNumber,
               displayLabel: cls.displayLabel
           ) {
            return unifiedHit
        }

        guard let (pixels, pixW, pixH) = renderUprightGrayscale(page: page, uprightBounds: upBounds, maxDim: 420) else {
            let fallback = computeCrop(pageBounds: upBounds, destinationPoint: space.clampedUprightPoint(fromRaw: destinationPoint))
            return HoverPeekCropResult(
                cropRect: fallback.cropRect,
                focusRatioFromTop: fallback.focusRatioFromTop,
                targetKind: cls.kind,
                displayLabel: cls.displayLabel
            )
        }

        return computeContentAwareCrop(
            pageBounds: upBounds,
            destinationPoint: space.clampedUprightPoint(fromRaw: destinationPoint),
            targetKind: cls.kind,
            displayLabel: cls.displayLabel,
            grayscalePixels: pixels,
            pixelWidth: pixW,
            pixelHeight: pixH
        )
    }

    private static func renderUprightGrayscale(
        page: PDFPage,
        uprightBounds: CGRect,
        maxDim: CGFloat
    ) -> (pixels: [UInt8], width: Int, height: Int)? {
        let scale = min(maxDim / max(uprightBounds.width, uprightBounds.height), 0.85)
        let pixW = max(32, Int((uprightBounds.width * scale).rounded()))
        let pixH = max(32, Int((uprightBounds.height * scale).rounded()))
        var pixels = [UInt8](repeating: 255, count: pixW * pixH)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        let ok: Bool = pixels.withUnsafeMutableBytes { rawBuf in
            guard let ptr = rawBuf.baseAddress,
                  let ctx = CGContext(
                      data: ptr, width: pixW, height: pixH,
                      bitsPerComponent: 8, bytesPerRow: pixW,
                      space: colorSpace, bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else { return false }
            ctx.setShouldAntialias(true)
            ctx.setFillColor(gray: 1.0, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: pixW, height: pixH))
            ctx.scaleBy(x: CGFloat(pixW) / uprightBounds.width, y: CGFloat(pixH) / uprightBounds.height)
            let prevAnnot = page.displaysAnnotations
            page.displaysAnnotations = false
            page.draw(with: .cropBox, to: ctx)
            page.displaysAnnotations = prevAnnot
            return true
        }
        return ok ? (pixels, pixW, pixH) : nil
    }

    // MARK: - Pure Pixel Content-Aware Connected-Ink Isolator

    public static func computeContentAwareCrop(
        pageBounds: CGRect,
        destinationPoint: CGPoint?,
        targetKind: HoverPeekTargetKind,
        displayLabel: String? = nil,
        grayscalePixels: [UInt8],
        pixelWidth: Int,
        pixelHeight: Int,
        captionBounds: CGRect? = nil
    ) -> HoverPeekCropResult {
        guard pageBounds.width > 1, pageBounds.height > 1,
              pixelWidth > 8, pixelHeight > 8,
              grayscalePixels.count >= pixelWidth * pixelHeight else {
            let fallback = computeCrop(pageBounds: pageBounds, destinationPoint: destinationPoint)
            return HoverPeekCropResult(
                cropRect: fallback.cropRect,
                focusRatioFromTop: fallback.focusRatioFromTop,
                targetKind: targetKind,
                displayLabel: displayLabel
            )
        }

        let inkThreshold: UInt8 = 238
        let ptsPerPxX = pageBounds.width / CGFloat(pixelWidth)
        let ptsPerPxY = pageBounds.height / CGFloat(pixelHeight)

        func pdfXToCol(_ x: CGFloat) -> Int {
            max(0, min(pixelWidth - 1, Int((((x - pageBounds.minX) / pageBounds.width) * CGFloat(pixelWidth)).rounded(.down))))
        }
        func pdfYToRow(_ y: CGFloat) -> Int {
            max(0, min(pixelHeight - 1, Int((((pageBounds.maxY - y) / pageBounds.height) * CGFloat(pixelHeight)).rounded(.down))))
        }

        let validDestX = clampFinite(destinationPoint?.x, min: pageBounds.minX, max: pageBounds.maxX)
        let validDestY = clampFinite(destinationPoint?.y, min: pageBounds.minY, max: pageBounds.maxY)

        let anchorPDFY: CGFloat = {
            if (targetKind == .figure || targetKind == .table), let cap = captionBounds { return cap.midY }
            return validDestY ?? captionBounds?.midY ?? (pageBounds.maxY - pageBounds.height * 0.15)
        }()
        let anchorPDFX: CGFloat = {
            if (targetKind == .figure || targetKind == .table), let cap = captionBounds { return cap.midX }
            if let x = validDestX, x > pageBounds.minX + 12 { return x }
            return captionBounds?.midX ?? pageBounds.midX
        }()

        let anchorRow = pdfYToRow(anchorPDFY)
        let anchorCol = pdfXToCol(anchorPDFX)
        let bandHalfPx = max(12, Int((90.0 / ptsPerPxY).rounded()))
        let probeTop = max(0, anchorRow - (targetKind == .figure ? bandHalfPx : bandHalfPx / 2))
        let probeBot = min(pixelHeight - 1, anchorRow + bandHalfPx)

        let centerStart = Int(CGFloat(pixelWidth) * 0.44)
        let centerEnd = Int(CGFloat(pixelWidth) * 0.56)
        let minGutterPx = max(2, Int((6.0 / ptsPerPxX).rounded()))
        let gutterRun = centerEnd >= centerStart
            ? findLongestWhiteGutterRun(pixels: grayscalePixels, stride: pixelWidth, rows: probeTop...probeBot, cols: centerStart...centerEnd, maxInkPerCol: 1, threshold: inkThreshold)
            : nil
        var bestGutterCol = gutterRun.map { $0.start + $0.length / 2 }
        let bestRunLen = gutterRun?.length ?? 0

        if let cap = captionBounds, let gCol = bestGutterCol,
           pdfXToCol(cap.minX) < gCol - 2 && pdfXToCol(cap.maxX) > gCol + 2 {
            bestGutterCol = nil
        }

        let colMin: Int
        let colMax: Int
        if let gutter = bestGutterCol, bestRunLen >= minGutterPx {
            let effectiveCol = captionBounds.map { pdfXToCol($0.midX) } ?? anchorCol
            if effectiveCol < gutter {
                colMin = 0
                colMax = max(0, gutter - 1)
            } else {
                colMin = min(pixelWidth - 1, gutter + 1)
                colMax = pixelWidth - 1
            }
        } else {
            colMin = 0
            colMax = pixelWidth - 1
        }

        var rowInk = [Int](repeating: 0, count: pixelHeight)
        for row in 0..<pixelHeight {
            let base = row * pixelWidth
            var count = 0
            for col in colMin...colMax where grayscalePixels[base + col] < inkThreshold {
                count += 1
            }
            rowInk[row] = count
        }

        let maxSearch = max(8, Int((36.0 / ptsPerPxY).rounded()))
        let preferDown = targetKind != .figure || captionBounds == nil
        let seedRow: Int = {
            if rowInk[anchorRow] >= 2 { return anchorRow }
            for step in 1...maxSearch {
                let first = preferDown ? anchorRow + step : anchorRow - step
                let second = preferDown ? anchorRow - step : anchorRow + step
                if first >= 0 && first < pixelHeight && rowInk[first] >= 2 { return first }
                if second >= 0 && second < pixelHeight && rowInk[second] >= 2 { return second }
            }
            return anchorRow
        }()

        func expandVertical(seed: Int, gapPx: Int, maxUpPx: Int, maxDownPx: Int) -> (top: Int, bottom: Int) {
            var top = seed, blankRun = 0
            let minRow = max(0, seed - maxUpPx)
            if seed > minRow {
                for r in stride(from: seed - 1, through: minRow, by: -1) {
                    if rowInk[r] >= 2 { top = r; blankRun = 0 }
                    else { blankRun += 1; if blankRun >= gapPx { break } }
                }
            }
            var bottom = seed
            blankRun = 0
            let maxRow = min(pixelHeight - 1, seed + maxDownPx)
            if seed < maxRow {
                for r in (seed + 1)...maxRow {
                    if rowInk[r] >= 2 { bottom = r; blankRun = 0 }
                    else { blankRun += 1; if blankRun >= gapPx { break } }
                }
            }
            return (top, bottom)
        }

        var segTop: Int
        var segBot: Int
        switch targetKind {
        case .figure, .table:
            let gapPx = max(targetKind == .table ? 5 : 4, Int((18.0 / ptsPerPxY).rounded()))
            let maxSpanPx = Int((pageBounds.height * 0.85 / ptsPerPxY).rounded())
            let exp = expandVertical(seed: seedRow, gapPx: gapPx, maxUpPx: maxSpanPx, maxDownPx: maxSpanPx)
            segTop = exp.top
            segBot = exp.bottom
            if let cap = captionBounds {
                segTop = min(segTop, pdfYToRow(cap.maxY))
                if targetKind == .figure {
                    let capBot = pdfYToRow(cap.minY)
                    segBot = max(capBot, min(segBot, capBot + max(2, Int((6.0 / ptsPerPxY).rounded()))))
                }
            }
        case .equation:
            let exp = expandVertical(
                seed: seedRow,
                gapPx: max(4, Int((14.0 / ptsPerPxY).rounded())),
                maxUpPx: max(20, Int((115.0 / ptsPerPxY).rounded())),
                maxDownPx: max(20, Int((115.0 / ptsPerPxY).rounded()))
            )
            segTop = exp.top; segBot = exp.bottom
        case .reference:
            let exp = expandVertical(
                seed: seedRow,
                gapPx: max(2, Int((5.5 / ptsPerPxY).rounded())),
                maxUpPx: max(4, Int((14.0 / ptsPerPxY).rounded())),
                maxDownPx: max(16, Int((88.0 / ptsPerPxY).rounded()))
            )
            segTop = exp.top; segBot = exp.bottom
        case .generic:
            segTop = max(0, seedRow - max(8, Int((42.0 / ptsPerPxY).rounded())))
            segBot = min(pixelHeight - 1, seedRow + max(24, Int((145.0 / ptsPerPxY).rounded())))
        }

        guard let tight = tightInkPixelBounds(pixels: grayscalePixels, stride: pixelWidth, rows: segTop...segBot, cols: colMin...colMax, threshold: inkThreshold),
              tight.right > tight.left, tight.bot > tight.top else {
            let fallback = computeCrop(pageBounds: pageBounds, destinationPoint: destinationPoint)
            return HoverPeekCropResult(cropRect: fallback.cropRect, focusRatioFromTop: fallback.focusRatioFromTop, targetKind: targetKind, displayLabel: displayLabel)
        }

        let padPts: CGFloat = 4.5
        let clampedMinX = max(pageBounds.minX, pageBounds.minX + (CGFloat(tight.left) / CGFloat(pixelWidth)) * pageBounds.width - padPts)
        let clampedMaxX = max(clampedMinX + 2.0, min(pageBounds.maxX, pageBounds.minX + (CGFloat(tight.right + 1) / CGFloat(pixelWidth)) * pageBounds.width + padPts))
        let clampedMinY = max(pageBounds.minY, pageBounds.maxY - (CGFloat(tight.bot + 1) / CGFloat(pixelHeight)) * pageBounds.height - padPts)
        let clampedMaxY = max(clampedMinY + 2.0, min(pageBounds.maxY, pageBounds.maxY - (CGFloat(tight.top) / CGFloat(pixelHeight)) * pageBounds.height + padPts))

        var finalMinX = clampedMinX
        var finalMinY = clampedMinY
        var finalW = max(1.0, clampedMaxX - clampedMinX)
        var finalH = max(1.0, clampedMaxY - clampedMinY)
        let minW = min(pageBounds.width, 110.0)
        let minH = min(pageBounds.height, targetKind == .equation ? 18.0 : 38.0)

        if finalW < minW && minW > 1 {
            finalMinX = min(max(pageBounds.minX, finalMinX - (minW - finalW) * 0.5), pageBounds.maxX - minW)
            finalW = minW
        }
        if finalH < minH && minH > 1 {
            finalMinY = min(max(pageBounds.minY, finalMinY - (minH - finalH) * 0.5), pageBounds.maxY - minH)
            finalH = minH
        }

        let cropRect = CGRect(x: finalMinX, y: finalMinY, width: finalW, height: finalH).intersection(pageBounds)
        let distFromTop = max(0, min(cropRect.height, cropRect.maxY - anchorPDFY))
        return HoverPeekCropResult(
            cropRect: cropRect,
            focusRatioFromTop: cropRect.height > 0 ? distFromTop / cropRect.height : 0.25,
            targetKind: targetKind,
            displayLabel: displayLabel
        )
    }
}
