import CoreGraphics
import Foundation
import PDFKit

/// Semantic target kind inferred from the hovered cross-reference link text.
public enum HoverPeekTargetKind: String, Sendable, Equatable {
    case figure
    case table
    case equation
    case reference
    case generic

    public var showsFocusBand: Bool {
        switch self {
        case .figure, .table, .equation:
            return false
        case .reference, .generic:
            return true
        }
    }

    /// Hover Peek is strictly scoped to Figures, Tables, and Equations.
    public var isHoverPeekEnabled: Bool {
        switch self {
        case .figure, .table, .equation:
            return true
        case .reference, .generic:
            return false
        }
    }
}

public struct HoverPeekLinkClassification: Sendable, Equatable {
    public let kind: HoverPeekTargetKind
    public let displayLabel: String?
    public let targetNumber: String?
    /// Canonical figure/table/equation/reference number with trailing subpanel letters stripped (e.g. "4a–c" -> "4").
    public let baseNumber: String?
    /// True when classified as `.equation` solely from a bare parenthesized token `(N)` without an explicit `Eq.`/`Equation` keyword.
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

/// Ordered multi-item classification result for range & conjunction cross-references
/// (e.g. `Figs. 2–4`, `Fig. 2 and 4`, `Tables 1–3`, `Equations (2) and (3)`, `Fig. 2 and Table 1`).
public struct HoverPeekMultiClassification: Sendable, Equatable {
    public static let maxSimultaneousItems: Int = 9

    public let items: [HoverPeekLinkClassification]
    public let groupSummaryLabel: String?

    public init(items: [HoverPeekLinkClassification], groupSummaryLabel: String? = nil) {
        self.items = items
        self.groupSummaryLabel = groupSummaryLabel
    }

    public var enabledItems: [HoverPeekLinkClassification] {
        items.filter { $0.kind.isHoverPeekEnabled }
    }
}

public enum HoverPeekLinkClassifier {
    private static let figureRegex = try! NSRegularExpression(
        pattern: #"(?i)(?:\b(?:extended\s+data\s+|supplementary\s+)?(?:figures?|figs?\.?|schemes?)[ \t\r\n]*([A-Z]?(?:\.\d+|\d+(?:\.\d+)?)(?:[a-zA-Z](?:[–\-,\s]+[a-zA-Z])*)?|[IVX]{1,4}\b)|(?:图|附图)[ \t]*([A-Z]?\d+(?:\.\d+)?[a-zA-Z]?))"#
    )
    private static let tableRegex = try! NSRegularExpression(
        pattern: #"(?i)(?:\b(?:extended\s+data\s+|supplementary\s+)?(?:tables?|tabs?\.?)[ \t\r\n]*([A-Z]?(?:\.\d+|\d+(?:\.\d+)?)[a-zA-Z]?|[IVX]{1,4}\b)|(?:表|附表)[ \t]*([A-Z]?\d+(?:\.\d+)?[a-zA-Z]?))"#
    )
    private static let explicitEquationRegex = try! NSRegularExpression(
        pattern: #"(?i)(?:\b(?:equations?|eqs?\.?)[ \t\r\n]*\(?([A-Z]?(?:\.\d+|\d+(?:\.\d+)?)[a-z]?)\)?|(?:式|公式)[ \t]*\(?([A-Z]?\d+(?:\.\d+)?[a-z]?)\)?)"#
    )
    private static let figureKeywordOnlyRegex = try! NSRegularExpression(
        pattern: #"(?i)(?:\b(?:extended\s+data\s+|supplementary\s+)?(?:figures?|figs?\.?|schemes?)\b|图|附图)"#
    )
    private static let tableKeywordOnlyRegex = try! NSRegularExpression(
        pattern: #"(?i)(?:\b(?:extended\s+data\s+|supplementary\s+)?(?:tables?|tabs?\.?)\b|表|附表)"#
    )
    private static let equationKeywordOnlyRegex = try! NSRegularExpression(
        pattern: #"(?i)(?:\b(?:equations?|eqs?\.?)\b|式|公式)"#
    )
    private static let bareTokenRegex = try! NSRegularExpression(
        pattern: #"^\s*[\(\[]?\s*([A-Z]?(?:\.\d+|\d+(?:\.\d+)?)(?:[a-zA-Z](?:[–\-,\s]+[a-zA-Z])*)?|[IVX]{1,4})\s*[\)\]]?[.,;:]?\s*$"#
    )
    private static let bareParenEquationRegex = try! NSRegularExpression(
        pattern: #"^\s*\(\s*([A-Z]?\d+(?:\.\d+)?[a-z]?)\s*\)[.,;:]?\s*$"#
    )
    private static let numericRefRegex = try! NSRegularExpression(
        pattern: #"^\s*\[?\s*(\d{1,3})\s*\]?\s*$"#
    )
    private static let authorYearRefRegex = try! NSRegularExpression(
        pattern: #"\b(?:19|20)\d{2}[a-z]?\b"#
    )

    /// Strips trailing subpanel designators ("4a", "1A", "2a–c", "S4B") down to the core whole-float number ("4", "1", "2", "S4").
    public static func stripSubpanelSuffix(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.range(of: #"^[IVX]{1,4}$"#, options: .regularExpression) != nil {
            return trimmed
        }
        // Keep S1 / A.1 / 1.2 / 4, strip trailing subpanel letters (a, B, a-c)
        guard let regex = try? NSRegularExpression(pattern: #"^([A-Z]?(?:\.\d+|\d+(?:\.\d+)?))"#),
              let m = regex.firstMatch(in: trimmed, range: NSRange(location: 0, length: (trimmed as NSString).length)) else {
            return trimmed
        }
        return (trimmed as NSString).substring(with: m.range(at: 1))
    }

    private static func isFourDigitYear(_ token: String) -> Bool {
        token.range(of: #"^(?:19|20)\d{2}[a-z]?$"#, options: .regularExpression) != nil
    }

    public static func classify(linkText: String?, exactText: String? = nil) -> HoverPeekLinkClassification {
        let exact = exactText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let context = linkText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        // 1. Exact link text explicitly names Figure/Table/Equation ("Figure 1", "Fig. 1a", "Table 4", "Eq. (6)")
        if !exact.isEmpty {
            if let hit = matchExplicitKind(in: exact, preferLast: false) {
                return hit
            }
        }

        // 2. Exact text is a bare number/subpanel/parenthesized token ("6", "6d", "4", "(19)", "S2", "II"):
        // inherit semantic kind from the nearest preceding keyword while keeping exact's own target number!
        if !exact.isEmpty {
            let nsExact = exact as NSString
            if let m = bareTokenRegex.firstMatch(in: exact, range: NSRange(location: 0, length: nsExact.length)),
               let exactToken = firstCaptured(m, in: nsExact, groups: [1]),
               !isFourDigitYear(exactToken) {
                let scopedContext: String = {
                    guard !context.isEmpty, let r = context.range(of: exact, options: .backwards) else {
                        return context
                    }
                    return String(context[..<r.upperBound])
                }()
                if !scopedContext.isEmpty,
                   let kwHit = nearestPrecedingKeywordKind(in: scopedContext) {
                    return buildClassification(kind: kwHit.kind, isZh: kwHit.isZh, number: exactToken)
                }
            }
        }

        // 3. Inspect context for explicit Figure/Table/Equation keywords
        if !context.isEmpty {
            let scopedContext: String = {
                guard !exact.isEmpty, let r = context.range(of: exact, options: .backwards) else {
                    return context
                }
                return String(context[..<r.upperBound])
            }()
            if let hit = matchExplicitKind(in: scopedContext, preferLast: true) {
                return hit
            }
        }

        // 4. Bare parenthesized equation link "(19)" (when exactText itself includes parentheses, or standalone "(3)")
        let bareEqSource: String? = {
            if !exact.isEmpty {
                return (exact.contains("(") && exact.contains(")")) ? exact : nil
            }
            return context
        }()
        if let src = bareEqSource, !src.isEmpty {
            let ns = src as NSString
            if let m = bareParenEquationRegex.firstMatch(in: src, range: NSRange(location: 0, length: ns.length)),
               let num = firstCaptured(m, in: ns, groups: [1]),
               !isFourDigitYear(num) {
                let base = stripSubpanelSuffix(num)
                return HoverPeekLinkClassification(
                    kind: .equation,
                    displayLabel: "Eq. (\(num))",
                    targetNumber: num,
                    baseNumber: base,
                    isBareParenthesizedEquation: true
                )
            }
        }

        // 5. Pure numeric superscript / bracketed citation ("[12]", "12")
        let refCandidate = !exact.isEmpty ? exact : context
        if !refCandidate.isEmpty {
            let ns = refCandidate as NSString
            if let m = numericRefRegex.firstMatch(in: refCandidate, range: NSRange(location: 0, length: ns.length)),
               let num = firstCaptured(m, in: ns, groups: [1]) {
                return HoverPeekLinkClassification(kind: .reference, displayLabel: "[\(num)]", targetNumber: num, baseNumber: num)
            }
        }

        // 6. Author-year citation
        let ayCandidate = !exact.isEmpty ? exact : context
        if !ayCandidate.isEmpty {
            let ns = ayCandidate as NSString
            if authorYearRefRegex.firstMatch(in: ayCandidate, range: NSRange(location: 0, length: ns.length)) != nil {
                return HoverPeekLinkClassification(kind: .reference, displayLabel: String(ayCandidate.prefix(24)), targetNumber: nil, baseNumber: nil)
            }
        }

        return HoverPeekLinkClassification(kind: .generic, displayLabel: nil, targetNumber: nil, baseNumber: nil)
    }

    /// Whole-float display label: `Fig. 1a` -> `Fig. 1`, `Table 2b` -> `Table 2`, always previewing the entire figure/table.
    private static func buildClassification(kind: HoverPeekTargetKind, isZh: Bool, number: String) -> HoverPeekLinkClassification {
        let base = stripSubpanelSuffix(number)
        switch kind {
        case .figure:
            let label = isZh ? "图 \(base)" : "Fig. \(base)"
            return HoverPeekLinkClassification(kind: .figure, displayLabel: label, targetNumber: number, baseNumber: base)
        case .table:
            let label = isZh ? "表 \(base)" : "Table \(base)"
            return HoverPeekLinkClassification(kind: .table, displayLabel: label, targetNumber: number, baseNumber: base)
        case .equation:
            return HoverPeekLinkClassification(kind: .equation, displayLabel: "Eq. (\(number))", targetNumber: number, baseNumber: base)
        default:
            return HoverPeekLinkClassification(kind: kind, displayLabel: number, targetNumber: number, baseNumber: base)
        }
    }

    private static func nearestPrecedingKeywordKind(in scopedContext: String) -> (kind: HoverPeekTargetKind, isZh: Bool)? {
        let ns = scopedContext as NSString
        let range = NSRange(location: 0, length: ns.length)

        struct Hit {
            let kind: HoverPeekTargetKind
            let range: NSRange
        }
        var hits: [Hit] = []
        if let m = figureKeywordOnlyRegex.matches(in: scopedContext, range: range).last {
            hits.append(Hit(kind: .figure, range: m.range))
        }
        if let m = tableKeywordOnlyRegex.matches(in: scopedContext, range: range).last {
            hits.append(Hit(kind: .table, range: m.range))
        }
        if let m = equationKeywordOnlyRegex.matches(in: scopedContext, range: range).last {
            hits.append(Hit(kind: .equation, range: m.range))
        }
        guard let best = hits.max(by: { $0.range.location < $1.range.location }) else { return nil }

        let afterKwStart = best.range.location + best.range.length
        let bridge = ns.substring(from: afterKwStart)
        if bridge.count > 64 { return nil }
        if bridge.range(of: #"\.\s+[A-Z]"#, options: .regularExpression) != nil {
            return nil
        }
        let kwText = ns.substring(with: best.range)
        let isZh = kwText.contains("图") || kwText.contains("表") || kwText.contains("式")
        return (best.kind, isZh)
    }

    private static func matchExplicitKind(in text: String, preferLast: Bool) -> HoverPeekLinkClassification? {
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)

        let figMatches = figureRegex.matches(in: text, range: range)
        let tabMatches = tableRegex.matches(in: text, range: range)
        let eqMatches = explicitEquationRegex.matches(in: text, range: range)

        struct Candidate {
            let kind: HoverPeekTargetKind
            let match: NSTextCheckingResult
            let groups: [Int]
        }
        var candidates: [Candidate] = []
        if let m = preferLast ? figMatches.last : figMatches.first {
            candidates.append(Candidate(kind: .figure, match: m, groups: [1, 2]))
        }
        if let m = preferLast ? tabMatches.last : tabMatches.first {
            candidates.append(Candidate(kind: .table, match: m, groups: [1, 2]))
        }
        if let m = preferLast ? eqMatches.last : eqMatches.first {
            candidates.append(Candidate(kind: .equation, match: m, groups: [1, 2]))
        }
        guard !candidates.isEmpty else { return nil }

        let chosen = preferLast
            ? candidates.max(by: { $0.match.range.location < $1.match.range.location })!
            : candidates.min(by: { $0.match.range.location < $1.match.range.location })!

        guard let num = firstCaptured(chosen.match, in: ns, groups: chosen.groups) else { return nil }
        let matchedSubstr = ns.substring(with: chosen.match.range)
        let isZh = matchedSubstr.contains("图") || matchedSubstr.contains("表") || matchedSubstr.contains("式")
        return buildClassification(kind: chosen.kind, isZh: isZh, number: num)
    }

    private static func firstCaptured(_ match: NSTextCheckingResult, in ns: NSString, groups: [Int]) -> String? {
        for g in groups where g < match.numberOfRanges {
            let r = match.range(at: g)
            if r.location != NSNotFound && r.length > 0 {
                return ns.substring(with: r)
            }
        }
        return nil
    }

    // MARK: - Multi-Figure / Multi-Table / Multi-Equation / Mixed Reference Parser

    private static let romanValues: [(String, Int)] = [
        ("I", 1), ("II", 2), ("III", 3), ("IV", 4), ("V", 5),
        ("VI", 6), ("VII", 7), ("VIII", 8), ("IX", 9), ("X", 10),
        ("XI", 11), ("XII", 12)
    ]

    private static func romanToInt(_ s: String) -> Int? {
        let up = s.uppercased()
        return romanValues.first(where: { $0.0 == up })?.1
    }

    private static func intToRoman(_ n: Int) -> String? {
        romanValues.first(where: { $0.1 == n })?.0
    }

    /// Keyword clause matcher: captures (1) keyword prefix and (2) trailing coordinated number/range expression.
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

    private static func splitPrefixAndInt(_ raw: String) -> (prefix: String, value: Int)? {
        let base = stripSubpanelSuffix(raw)
        guard let rx = try? NSRegularExpression(pattern: #"^([A-Za-z]?\.?)(\d+)$"#),
              let m = rx.firstMatch(in: base, range: NSRange(location: 0, length: (base as NSString).length)) else {
            return nil
        }
        let ns = base as NSString
        let p = ns.substring(with: m.range(at: 1))
        let d = ns.substring(with: m.range(at: 2))
        guard let v = Int(d) else { return nil }
        return (p, v)
    }

    private static func isPureSubpanelLetter(_ tok: String, kind: HoverPeekTargetKind) -> Bool {
        guard tok.count == 1, let ch = tok.first, ch.isASCII && ch.isLetter else { return false }
        if kind == .table && (tok == "I" || tok == "V" || tok == "X") {
            return false
        }
        return true
    }

    private static func expandClauseItems(
        kind: HoverPeekTargetKind,
        isZh: Bool,
        expr: String
    ) -> [HoverPeekLinkClassification] {
        let ns = expr as NSString
        let matches = tokenOrRangeRegex.matches(in: expr, range: NSRange(location: 0, length: ns.length))
        var results: [HoverPeekLinkClassification] = []
        var lastHadNumber = false

        for m in matches {
            guard m.range(at: 1).location != NSNotFound else { continue }
            let startRaw = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            if startRaw.isEmpty || isFourDigitYear(startRaw) { continue }

            if isPureSubpanelLetter(startRaw, kind: kind) {
                if lastHadNumber { continue }
                if kind != .table { continue }
            }

            let hasRange = m.range(at: 2).location != NSNotFound && m.range(at: 3).location != NSNotFound
            if hasRange {
                let endRaw = ns.substring(with: m.range(at: 3)).trimmingCharacters(in: .whitespacesAndNewlines)
                if isPureSubpanelLetter(endRaw, kind: kind) {
                    results.append(buildClassification(kind: kind, isZh: isZh, number: startRaw))
                    lastHadNumber = true
                    continue
                }
                if let sParsed = splitPrefixAndInt(startRaw),
                   let eParsed = splitPrefixAndInt(endRaw),
                   (eParsed.prefix.isEmpty || eParsed.prefix.caseInsensitiveCompare(sParsed.prefix) == .orderedSame),
                   eParsed.value >= sParsed.value,
                   (eParsed.value - sParsed.value) <= 12 {
                    for v in sParsed.value...eParsed.value {
                        let tok = "\(sParsed.prefix)\(v)"
                        results.append(buildClassification(kind: kind, isZh: isZh, number: tok))
                    }
                    lastHadNumber = true
                    continue
                }
                if let rStart = romanToInt(startRaw),
                   let rEnd = romanToInt(endRaw),
                   rEnd >= rStart,
                   (rEnd - rStart) <= 10 {
                    for v in rStart...rEnd {
                        if let rTok = intToRoman(v) {
                            results.append(buildClassification(kind: kind, isZh: isZh, number: rTok))
                        }
                    }
                    lastHadNumber = true
                    continue
                }
                results.append(buildClassification(kind: kind, isZh: isZh, number: startRaw))
                if !isFourDigitYear(endRaw) && !isPureSubpanelLetter(endRaw, kind: kind) {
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

    private static func canonicalDedupKey(_ item: HoverPeekLinkClassification) -> String {
        let num = (item.kind == .equation ? (item.targetNumber ?? item.baseNumber) : (item.baseNumber ?? item.targetNumber)) ?? ""
        return "\(item.kind.rawValue):\(num.uppercased())"
    }

    /// Parses single, multi-range (`Figs. 2–4`, `Tables 1–3`, `Eqs. (19)–(21)`), multi-list (`Fig. 2 and 4`,
    /// `Equations (2) and (3)`), and mixed cross-kind (`Fig. 2 and Table 1`) cross-references around the hovered link.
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
        let fullRange = NSRange(location: 0, length: ns.length)
        let clauseMatches = multiClauseRegex.matches(in: source, range: fullRange)

        struct ClauseGroup {
            var span: NSRange
            var items: [HoverPeekLinkClassification]
        }

        var clauses: [ClauseGroup] = []
        for m in clauseMatches {
            let enKw = m.range(at: 1).location != NSNotFound ? ns.substring(with: m.range(at: 1)).lowercased() : ""
            let zhKw = m.range(at: 2).location != NSNotFound ? ns.substring(with: m.range(at: 2)) : ""
            guard m.range(at: 3).location != NSNotFound else { continue }
            var exprRange = m.range(at: 3)
            var expr = ns.substring(with: exprRange)

            if let tm = trailingConnectorTrimRegex.firstMatch(in: expr, range: NSRange(location: 0, length: (expr as NSString).length)) {
                let keepLen = tm.range.location
                if keepLen > 0 {
                    expr = (expr as NSString).substring(to: keepLen)
                    exprRange = NSRange(location: exprRange.location, length: keepLen)
                }
            }

            let isZh = !zhKw.isEmpty
            let kind: HoverPeekTargetKind = {
                if enKw.hasPrefix("tab") || zhKw.contains("表") { return .table }
                if enKw.hasPrefix("eq") || zhKw.contains("式") { return .equation }
                return .figure
            }()

            let expanded = expandClauseItems(kind: kind, isZh: isZh, expr: expr)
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
            var canMerge = false
            if bridgeLen >= 0 && bridgeLen <= 24 {
                let bridge = bridgeLen == 0 ? "," : ns.substring(with: NSRange(location: bridgeStart, length: bridgeLen))
                if pureCoordinatorBridgeRegex.firstMatch(in: bridge, range: NSRange(location: 0, length: (bridge as NSString).length)) != nil {
                    canMerge = true
                }
            }
            if canMerge {
                let unionSpan = NSRange(location: prev.span.location, length: (next.span.location + next.span.length) - prev.span.location)
                mergedGroups[mergedGroups.count - 1] = ClauseGroup(span: unionSpan, items: prev.items + next.items)
            } else {
                mergedGroups.append(next)
            }
        }

        let primaryKey = canonicalDedupKey(primary)
        let chosenGroup: ClauseGroup? = {
            if !exact.isEmpty {
                var searchRange = NSRange(location: 0, length: ns.length)
                var exactRanges: [NSRange] = []
                while searchRange.location < ns.length {
                    let found = ns.range(of: exact, options: [], range: searchRange)
                    if found.location == NSNotFound { break }
                    exactRanges.append(found)
                    let nextLoc = found.location + max(1, found.length)
                    searchRange = NSRange(location: nextLoc, length: ns.length - nextLoc)
                }
                for er in exactRanges {
                    if let hit = mergedGroups.first(where: {
                        NSIntersectionRange($0.span, er).length > 0 &&
                        $0.items.contains(where: { canonicalDedupKey($0) == primaryKey })
                    }) {
                        return hit
                    }
                }
                for er in exactRanges {
                    if let hit = mergedGroups.first(where: { NSIntersectionRange($0.span, er).length > 0 }) {
                        return hit
                    }
                }
            }
            return mergedGroups.first(where: { grp in
                grp.items.contains(where: { canonicalDedupKey($0) == primaryKey })
            })
        }()

        guard let activeGroup = chosenGroup else {
            return HoverPeekMultiClassification(items: [primary], groupSummaryLabel: primary.displayLabel)
        }

        var seen = Set<String>()
        var uniqueItems: [HoverPeekLinkClassification] = []
        for item in activeGroup.items where item.kind.isHoverPeekEnabled {
            let k = canonicalDedupKey(item)
            if !seen.contains(k) {
                seen.insert(k)
                uniqueItems.append(item)
                if uniqueItems.count >= HoverPeekMultiClassification.maxSimultaneousItems {
                    break
                }
            }
        }

        guard !uniqueItems.isEmpty else {
            return HoverPeekMultiClassification(items: [primary], groupSummaryLabel: primary.displayLabel)
        }

        if uniqueItems.count == 1 {
            return HoverPeekMultiClassification(items: uniqueItems, groupSummaryLabel: uniqueItems[0].displayLabel)
        }

        let summary = uniqueItems.compactMap(\.displayLabel).joined(separator: " · ")
        return HoverPeekMultiClassification(items: uniqueItems, groupSummaryLabel: summary)
    }
}

/// Pure crop rectangle computed for Cross-Reference Hover Peek cards.
public struct HoverPeekCropResult: Equatable, Sendable {
    public let cropRect: CGRect
    /// Normalized vertical focus band `[0, 1]` from top of the cropped preview image.
    public let focusRatioFromTop: CGFloat
    public let targetKind: HoverPeekTargetKind
    public let displayLabel: String?
    /// False when a bare `(N)` link lands on a References page rather than an actual equation.
    public let isValidTarget: Bool
    /// Clockwise rotation in degrees (`0`, `90`, `180`, `270`) so 90° landscape tables display upright.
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
        self.focusRatioFromTop = focusRatioFromTop
        self.targetKind = targetKind
        self.displayLabel = displayLabel
        self.isValidTarget = isValidTarget
        self.displayRotationDegrees = ((displayRotationDegrees % 360) + 360) % 360
    }
}

private struct PageTextLine {
    let rect: CGRect
    let text: String
    let isHeaderOrFooter: Bool
}

private struct CaptionBlockInfo {
    let rect: CGRect
    let kind: HoverPeekTargetKind
    let baseNumber: String
    let lineCount: Int
    let firstLine: PageTextLine
}

private struct HorizontalRuleInfo {
    let topRow: Int
    let botRow: Int
    let yPDF: CGFloat
    let leftCol: Int
    let rightCol: Int
    let isFullSpan: Bool
}

/// Whole-Float (Complete Figure / Complete Table) & Complete Multi-Line Equation Isolator.
public enum HoverPeekGeometry {
    /// Partitions `count` preview items into balanced multi-row grid rows with strictly `<= maxPerRow` (default 3) items per row:
    /// - 1 -> [[0]]
    /// - 2 -> [[0, 1]]
    /// - 3 -> [[0, 1, 2]]
    /// - 4 -> [[0, 1], [2, 3]] (balanced 2x2; <= 3 per row)
    /// - 5 -> [[0, 1, 2], [3, 4]]
    /// - 6 -> [[0, 1, 2], [3, 4, 5]]
    /// - 7..9 -> chunks of 3 per row.
    public static func partitionGridRows(count: Int, maxPerRow: Int = 3) -> [[Int]] {
        guard count > 0 else { return [] }
        let cap = max(1, maxPerRow)
        if count <= cap {
            return [Array(0..<count)]
        }
        if count == 4 && cap == 3 {
            return [[0, 1], [2, 3]]
        }
        var rows: [[Int]] = []
        var idx = 0
        while idx < count {
            let end = min(count, idx + cap)
            rows.append(Array(idx..<end))
            idx = end
        }
        return rows
    }

    /// Exact-number-verified single-page crop lookup used when resolving multi-figure / multi-table / multi-equation
    /// ranges across pages (`Figs. 2–4`, `Tables 1–3`, `Fig. 2 and Table 1`). Returns `nil` if the requested number is absent on `page`.
    public static func computeSmartCropExactNumber(
        forPage page: PDFPage,
        destinationPoint: CGPoint?,
        kind: HoverPeekTargetKind,
        baseNumber: String?,
        targetNumber: String?,
        displayLabel: String?
    ) -> HoverPeekCropResult? {
        guard kind.isHoverPeekEnabled else { return nil }
        let pageBounds = page.bounds(for: .cropBox)
        guard pageBounds.width > 1, pageBounds.height > 1 else { return nil }

        let desired = (kind == .equation ? (targetNumber ?? baseNumber) : (baseNumber ?? targetNumber))?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. Primary bundled CoreML + MinerU Vector-Snap layout index with strict number matching
        if let mlCrop = DocLayoutCoreMLEngine.shared.resolveSmartCrop(
            on: page,
            targetPoint: destinationPoint,
            kind: kind,
            baseNumber: baseNumber,
            targetNumber: targetNumber,
            displayLabel: displayLabel,
            requireExactNumberMatch: desired != nil && !(desired!.isEmpty)
        ) {
            return mlCrop
        }

        // 2. Hybrid vector-layout fallback ONLY if `page` actually contains the exact target caption / equation tag
        guard let num = desired, !num.isEmpty else { return nil }
        let maxDim: CGFloat = 420
        let scale = min(maxDim / max(pageBounds.width, pageBounds.height), 0.85)
        let pixW = max(32, Int((pageBounds.width * scale).rounded()))
        let pixH = max(32, Int((pageBounds.height * scale).rounded()))

        var pixels = [UInt8](repeating: 255, count: pixW * pixH)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        let rendered: Bool = pixels.withUnsafeMutableBytes { rawBuf in
            guard let ptr = rawBuf.baseAddress,
                  let ctx = CGContext(
                      data: ptr, width: pixW, height: pixH,
                      bitsPerComponent: 8, bytesPerRow: pixW,
                      space: colorSpace, bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else { return false }
            ctx.setShouldAntialias(true)
            ctx.setFillColor(gray: 1.0, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: pixW, height: pixH))
            ctx.scaleBy(x: CGFloat(pixW) / pageBounds.width, y: CGFloat(pixH) / pageBounds.height)
            ctx.translateBy(x: -pageBounds.minX, y: -pageBounds.minY)
            page.draw(with: .cropBox, to: ctx)
            return true
        }
        guard rendered else { return nil }

        let lines = extractTextLines(
            from: page,
            pageBounds: pageBounds,
            grayscalePixels: pixels,
            pixelWidth: pixW,
            pixelHeight: pixH
        )
        let validDest: CGPoint? = {
            guard let pt = destinationPoint, pt.x.isFinite, pt.y.isFinite, abs(pt.x) < 1e7, abs(pt.y) < 1e7 else { return nil }
            return CGPoint(
                x: min(max(pt.x, pageBounds.minX), pageBounds.maxX),
                y: min(max(pt.y, pageBounds.minY), pageBounds.maxY)
            )
        }()

        if kind == .figure || kind == .table {
            guard let targetCaption = findCaptionBlock(
                in: lines,
                kind: kind,
                baseNumber: stripSubpanelIfNeeded(num),
                destPoint: validDest,
                pageBounds: pageBounds,
                grayscalePixels: pixels,
                pixelWidth: pixW,
                pixelHeight: pixH
            ) else {
                return nil
            }
            return computeFloatCropUsingLayout(
                pageBounds: pageBounds,
                targetKind: kind,
                displayLabel: displayLabel,
                captionInfo: targetCaption,
                lines: lines,
                grayscalePixels: pixels,
                pixelWidth: pixW,
                pixelHeight: pixH
            )
        } else if kind == .equation {
            let hasTagOnPage = lines.contains {
                !$0.isHeaderOrFooter && isEquationTagLine($0.text, matchingNumber: num, rect: $0.rect, pageBounds: pageBounds)
            }
            guard hasTagOnPage else { return nil }
            return computeEquationCropUsingLayout(
                forPage: page,
                pageBounds: pageBounds,
                displayLabel: displayLabel,
                eqNumber: num,
                destPoint: validDest,
                lines: lines,
                grayscalePixels: pixels,
                pixelWidth: pixW,
                pixelHeight: pixH
            )
        }
        return nil
    }

    private static func stripSubpanelIfNeeded(_ s: String) -> String {
        HoverPeekLinkClassifier.stripSubpanelSuffix(s)
    }

    public static func computeCrop(
        pageBounds: CGRect,
        destinationPoint: CGPoint?,
        widthRatio: CGFloat = 0.90,
        aspectRatio: CGFloat = 0.54
    ) -> HoverPeekCropResult {
        guard pageBounds.width > 1, pageBounds.height > 1 else {
            return HoverPeekCropResult(cropRect: pageBounds, focusRatioFromTop: 0.25)
        }

        let clampedWidthRatio = min(max(widthRatio, 0.25), 1.0)
        let cropW = min(pageBounds.width, pageBounds.width * clampedWidthRatio)
        let cropH = min(pageBounds.height, max(80, cropW * max(0.25, aspectRatio)))

        let validX: CGFloat? = {
            guard let x = destinationPoint?.x, x.isFinite, abs(x) < 1e7 else { return nil }
            return min(max(x, pageBounds.minX), pageBounds.maxX)
        }()
        let validY: CGFloat? = {
            guard let y = destinationPoint?.y, y.isFinite, abs(y) < 1e7 else { return nil }
            return min(max(y, pageBounds.minY), pageBounds.maxY)
        }()

        let centerX = validX ?? pageBounds.midX
        let rawMinX = centerX - cropW * 0.5
        let clampedMinX = min(max(rawMinX, pageBounds.minX), pageBounds.maxX - cropW)

        let anchorY = validY ?? (pageBounds.maxY - cropH * 0.22)
        let rawMinY = anchorY - cropH * 0.74
        let clampedMinY = min(max(rawMinY, pageBounds.minY), pageBounds.maxY - cropH)

        let cropRect = CGRect(x: clampedMinX, y: clampedMinY, width: cropW, height: cropH)
        let distFromTop = max(0, min(cropH, cropRect.maxY - anchorY))
        let focusRatio = cropH > 0 ? distFromTop / cropH : 0.25

        return HoverPeekCropResult(cropRect: cropRect, focusRatioFromTop: focusRatio)
    }

    /// High-precision whole-float & multi-line equation isolator for a `PDFPage`.
    public static func computeSmartCrop(
        forPage page: PDFPage,
        destinationPoint: CGPoint?,
        linkText: String? = nil,
        exactLinkText: String? = nil
    ) -> HoverPeekCropResult {
        let pageBounds = page.bounds(for: .cropBox)
        guard pageBounds.width > 1, pageBounds.height > 1 else {
            return HoverPeekCropResult(cropRect: pageBounds, focusRatioFromTop: 0.25)
        }

        let classification = HoverPeekLinkClassifier.classify(linkText: linkText, exactText: exactLinkText)

        // Primary Engine: Native bundled DocLayout-YOLO (DocStructBench) CoreML detector.
        // Hits < 0.1 ms when background pre-indexing has cached the target page, or runs
        // on-demand ANE/GPU inference and caches the page for all subsequent hovers.
        if classification.kind.isHoverPeekEnabled,
           let mlCrop = DocLayoutCoreMLEngine.shared.resolveSmartCrop(
               on: page,
               targetPoint: destinationPoint,
               kind: classification.kind,
               baseNumber: classification.baseNumber,
               targetNumber: classification.targetNumber,
               displayLabel: classification.displayLabel
           ) {
            return mlCrop
        }

        // Render 420px antialiased grayscale bitmap (~315x420) for hybrid fallback & synthetic tests
        let maxDim: CGFloat = 420
        let scale = min(maxDim / max(pageBounds.width, pageBounds.height), 0.85)
        let pixW = max(32, Int((pageBounds.width * scale).rounded()))
        let pixH = max(32, Int((pageBounds.height * scale).rounded()))

        var pixels = [UInt8](repeating: 255, count: pixW * pixH)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        let rendered: Bool = pixels.withUnsafeMutableBytes { rawBuf in
            guard let ptr = rawBuf.baseAddress,
                  let ctx = CGContext(
                      data: ptr,
                      width: pixW,
                      height: pixH,
                      bitsPerComponent: 8,
                      bytesPerRow: pixW,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else { return false }
            ctx.setShouldAntialias(true)
            ctx.setFillColor(gray: 1.0, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: pixW, height: pixH))
            ctx.scaleBy(x: CGFloat(pixW) / pageBounds.width, y: CGFloat(pixH) / pageBounds.height)
            ctx.translateBy(x: -pageBounds.minX, y: -pageBounds.minY)
            page.draw(with: .cropBox, to: ctx)
            return true
        }

        guard rendered else {
            let fallback = computeCrop(pageBounds: pageBounds, destinationPoint: destinationPoint)
            return HoverPeekCropResult(
                cropRect: fallback.cropRect,
                focusRatioFromTop: fallback.focusRatioFromTop,
                targetKind: classification.kind,
                displayLabel: classification.displayLabel
            )
        }

        let lines = extractTextLines(
            from: page,
            pageBounds: pageBounds,
            grayscalePixels: pixels,
            pixelWidth: pixW,
            pixelHeight: pixH
        )
        let validDest: CGPoint? = {
            guard let pt = destinationPoint,
                  pt.x.isFinite, pt.y.isFinite,
                  abs(pt.x) < 1e7, abs(pt.y) < 1e7 else { return nil }
            return CGPoint(
                x: min(max(pt.x, pageBounds.minX), pageBounds.maxX),
                y: min(max(pt.y, pageBounds.minY), pageBounds.maxY)
            )
        }()

        // 1. Whole-Float layout path for Figures & Tables (always isolates the entire Figure / entire Table, never splitting subpanels A/B/C/D)
        if (classification.kind == .figure || classification.kind == .table),
           let baseNum = classification.baseNumber,
           let targetCaption = findCaptionBlock(
               in: lines,
               kind: classification.kind,
               baseNumber: baseNum,
               destPoint: validDest,
               pageBounds: pageBounds,
               grayscalePixels: pixels,
               pixelWidth: pixW,
               pixelHeight: pixH
           ) {
            if let precise = computeFloatCropUsingLayout(
                pageBounds: pageBounds,
                targetKind: classification.kind,
                displayLabel: classification.displayLabel,
                captionInfo: targetCaption,
                lines: lines,
                grayscalePixels: pixels,
                pixelWidth: pixW,
                pixelHeight: pixH
            ) {
                return precise
            }
        }

        // 2. Complete Multi-Line Equation path
        if classification.kind == .equation {
            if classification.isBareParenthesizedEquation,
               isLikelyBibliographicReferenceTarget(
                   eqNumber: classification.baseNumber ?? classification.targetNumber,
                   destPoint: validDest,
                   lines: lines,
                   pageBounds: pageBounds
               ) {
                let fallback = computeCrop(pageBounds: pageBounds, destinationPoint: destinationPoint)
                return HoverPeekCropResult(
                    cropRect: fallback.cropRect,
                    focusRatioFromTop: fallback.focusRatioFromTop,
                    targetKind: .reference,
                    displayLabel: classification.displayLabel,
                    isValidTarget: false
                )
            }
            if let eqCrop = computeEquationCropUsingLayout(
                forPage: page,
                pageBounds: pageBounds,
                displayLabel: classification.displayLabel,
                eqNumber: classification.targetNumber ?? classification.baseNumber,
                destPoint: validDest,
                lines: lines,
                grayscalePixels: pixels,
                pixelWidth: pixW,
                pixelHeight: pixH
            ) {
                return eqCrop
            }
        }

        // 3. Layout-aware path for numbered References
        if classification.kind == .reference,
           let refNum = classification.baseNumber {
            if let refCrop = computeReferenceCropUsingLayout(
                pageBounds: pageBounds,
                displayLabel: classification.displayLabel,
                refNumber: refNum,
                destPoint: validDest,
                lines: lines
            ) {
                return refCrop
            }
        }

        // 4. Content-aware bitmap fallback (handles synthetic bitmap tests & captionless targets)
        let captionBounds = (classification.kind == .figure || classification.kind == .table)
            ? classification.baseNumber.flatMap {
                findCaptionBlock(
                    in: lines,
                    kind: classification.kind,
                    baseNumber: $0,
                    destPoint: validDest,
                    pageBounds: pageBounds,
                    grayscalePixels: pixels,
                    pixelWidth: pixW,
                    pixelHeight: pixH
                )?.rect
            }
            : nil

        return computeContentAwareCrop(
            pageBounds: pageBounds,
            destinationPoint: destinationPoint,
            targetKind: classification.kind,
            displayLabel: classification.displayLabel,
            grayscalePixels: pixels,
            pixelWidth: pixW,
            pixelHeight: pixH,
            captionBounds: captionBounds
        )
    }

    // MARK: - Column-Pure & Coalesced Line Extraction

    private static func hasBlankCenterStrip(
        yMin: CGFloat,
        yMax: CGFloat,
        pageBounds: CGRect,
        grayscalePixels: [UInt8],
        pixelWidth: Int,
        pixelHeight: Int,
        inkThreshold: UInt8 = 250
    ) -> CGFloat? {
        guard yMax > yMin + 1.5, pageBounds.width >= 380, pageBounds.width <= pageBounds.height * 1.02 else { return nil }
        let rTop = max(0, min(pixelHeight - 1, Int(((pageBounds.maxY - yMax) / pageBounds.height * CGFloat(pixelHeight)).rounded(.down))))
        let rBot = max(rTop, min(pixelHeight - 1, Int(((pageBounds.maxY - yMin) / pageBounds.height * CGFloat(pixelHeight)).rounded(.down))))
        let cStart = max(0, Int((CGFloat(pixelWidth) * 0.44).rounded(.down)))
        let cEnd = min(pixelWidth - 1, Int((CGFloat(pixelWidth) * 0.56).rounded(.up)))
        guard cEnd > cStart else { return nil }

        let ptsPerPxX = pageBounds.width / CGFloat(pixelWidth)
        let minGutterPx = max(2, Int((5.0 / ptsPerPxX).rounded(.down)))

        var runStart = -1
        var bestStart = -1
        var bestLen = 0
        for c in cStart...cEnd {
            var hasInk = false
            for r in rTop...rBot {
                if grayscalePixels[r * pixelWidth + c] < inkThreshold {
                    hasInk = true
                    break
                }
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

        guard bestLen >= minGutterPx, bestStart >= 0 else { return nil }
        let midCol = CGFloat(bestStart) + CGFloat(bestLen) * 0.5
        return pageBounds.minX + (midCol / CGFloat(pixelWidth)) * pageBounds.width
    }

    private static func extractTextLines(
        from page: PDFPage,
        pageBounds: CGRect,
        grayscalePixels: [UInt8],
        pixelWidth: Int,
        pixelHeight: Int
    ) -> [PageTextLine] {
        guard let lineSelections = page.selection(for: pageBounds)?.selectionsByLine(),
              !lineSelections.isEmpty else { return [] }

        struct RawFragment {
            var rect: CGRect
            var text: String
        }
        var rawFragments: [RawFragment] = []
        rawFragments.reserveCapacity(lineSelections.count + 16)

        for sel in lineSelections {
            let text = (sel.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let r = sel.bounds(for: page)
            guard r.width > 0.5, r.height > 0.5 else { continue }

            // Ignore rotated vertical outer-margin publisher download watermarks ("Downloaded from https://...")
            let isVerticalOuterWatermark = (r.maxX <= pageBounds.minX + 24.0 || r.minX >= pageBounds.maxX - 24.0)
                && r.width < 18.0 && r.height > 40.0
            if isVerticalOuterWatermark { continue }

            // Split lines that PDFKit merged across a 2-column white center gutter!
            if r.minX < pageBounds.midX - 24.0,
               r.maxX > pageBounds.midX + 24.0,
               let gutterX = hasBlankCenterStrip(
                   yMin: max(pageBounds.minY + 12.0, r.minY - 12.0),
                   yMax: min(pageBounds.maxY - 12.0, r.maxY + 12.0),
                   pageBounds: pageBounds,
                   grayscalePixels: grayscalePixels,
                   pixelWidth: pixelWidth,
                   pixelHeight: pixelHeight,
                   inkThreshold: 251
               ),
               r.minX < gutterX - 8.0,
               r.maxX > gutterX + 8.0 {
                let leftBox = CGRect(x: r.minX - 1, y: r.minY - 0.5, width: max(2, gutterX - r.minX), height: r.height + 1)
                let rightBox = CGRect(x: gutterX + 1, y: r.minY - 0.5, width: max(2, r.maxX - gutterX), height: r.height + 1)
                var splitSucceeded = false
                if let lSel = page.selection(for: leftBox),
                   let lStr = lSel.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !lStr.isEmpty {
                    let lr = lSel.bounds(for: page)
                    if lr.width > 0.5 && lr.maxX <= gutterX + 4.0 {
                        rawFragments.append(RawFragment(rect: lr, text: lStr))
                        splitSucceeded = true
                    }
                }
                if let rSel = page.selection(for: rightBox),
                   let rStr = rSel.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !rStr.isEmpty {
                    let rr = rSel.bounds(for: page)
                    if rr.width > 0.5 && rr.minX >= gutterX - 4.0 {
                        rawFragments.append(RawFragment(rect: rr, text: rStr))
                        splitSucceeded = true
                    }
                }
                if splitSucceeded { continue }
            }

            rawFragments.append(RawFragment(rect: r, text: text))
        }

        guard !rawFragments.isEmpty else { return [] }

        let sorted = rawFragments.sorted {
            if abs($0.rect.midY - $1.rect.midY) > 4.0 {
                return $0.rect.midY > $1.rect.midY
            }
            return $0.rect.minX < $1.rect.minX
        }

        var merged: [RawFragment] = []
        merged.reserveCapacity(sorted.count)
        for frag in sorted {
            if var last = merged.last {
                let maxH = max(last.rect.height, frag.rect.height)
                let sameLineY = abs(last.rect.midY - frag.rect.midY) <= max(3.5, maxH * 0.48)
                let hGap = frag.rect.minX - last.rect.maxX
                let crossesMid = last.rect.maxX <= pageBounds.midX + 4.0 && frag.rect.minX >= pageBounds.midX - 4.0
                if sameLineY && hGap >= -3.0 && hGap <= 9.5 && !crossesMid {
                    last.rect = last.rect.union(frag.rect)
                    last.text = hGap > 1.2 ? (last.text + " " + frag.text) : (last.text + frag.text)
                    merged[merged.count - 1] = last
                    continue
                }
            }
            merged.append(frag)
        }

        let headerY = pageBounds.maxY - 56.0
        let footerY = pageBounds.minY + 44.0
        let pageNumFooterY = pageBounds.minY + 80.0
        var result: [PageTextLine] = []
        result.reserveCapacity(merged.count)
        for item in merged {
            let r = item.rect
            let text = item.text
            let isCaption = isAnyCaptionStart(text)
            let isStandalonePageNum = r.maxY <= pageNumFooterY
                && r.height < 20
                && text.range(of: #"^(?:S?\d{1,4}|[ivxlcdm]{1,5}|-\s*\d{1,4}\s*-|Page\s+\d+(?:\s+of\s+\d+)?)$"#, options: [.regularExpression, .caseInsensitive]) != nil
            let isHF = !isCaption && (
                (r.minY >= headerY && r.height < 19.5)
                || (r.maxY <= footerY && r.height < 19.5)
                || isStandalonePageNum
            )
            result.append(PageTextLine(rect: r, text: text, isHeaderOrFooter: isHF))
        }
        return result
    }

    private static let captionHeaderParseRegex = try! NSRegularExpression(
        pattern: #"^(?:Extended\s+Data\s+|Supplementary\s+)?(Figures?|Figs?\.?|Schemes?|图|附图|Tables?|Tabs?\.?|表|附表)[ \t]*([A-Z]?(?:\.\d+|\d+(?:\.\d+)?)|[IVX]{1,4}\b)(?![0-9a-zA-Z])(?:[ \t]*[\|:\.\-—–：]|[ \t]+[A-Z\p{Han}\(0-9]|[ \t]*$)"#,
        options: [.caseInsensitive]
    )

    private static func captionHeaderInfo(_ text: String) -> (kind: HoverPeekTargetKind, baseNumber: String)? {
        let ns = text as NSString
        guard let m = captionHeaderParseRegex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              m.range(at: 1).location != NSNotFound,
              m.range(at: 2).location != NSNotFound else { return nil }
        let kw = ns.substring(with: m.range(at: 1)).lowercased()
        let num = HoverPeekLinkClassifier.stripSubpanelSuffix(ns.substring(with: m.range(at: 2)))
        let isTable = kw.hasPrefix("tab") || kw.contains("表")
        return (isTable ? .table : .figure, num.uppercased())
    }

    private static func isAnyCaptionStart(_ text: String) -> Bool {
        captionHeaderInfo(text) != nil
    }

    private static func cjkCharCount(_ text: String) -> Int {
        text.unicodeScalars.filter { $0.value >= 0x4E00 && $0.value <= 0x9FFF }.count
    }

    private static func isGenuineChineseProseText(_ text: String) -> Bool {
        let total = cjkCharCount(text)
        guard total >= 8 else { return false }
        let punct: Set<Character> = ["，", "。", "；", "、", "：", "（", "）"]
        if text.contains(where: { punct.contains($0) }) { return true }
        var run = 0
        var best = 0
        for sc in text.unicodeScalars {
            if sc.value >= 0x4E00 && sc.value <= 0x9FFF {
                run += 1
                if run > best { best = run }
            } else if !sc.properties.isWhitespace {
                // digits/ASCII break contiguous CJK run
                run = 0
            } else {
                run = 0
            }
        }
        return best >= 6
    }

    /// Plain alphabetic prose words (>= 3 pure ASCII/Latin letters, no digits/math symbols) to distinguish prose from multi-line equations!
    private static func plainAlphabeticWordCount(_ text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == ";" || $0 == ":" || $0 == "." })
            .filter { tok in
                guard tok.count >= 3 else { return false }
                return tok.unicodeScalars.allSatisfy { CharacterSet.letters.contains($0) || $0 == "-" }
            }
            .count
    }

    /// Detects displayed math expression lines (`M_C = ...`, `+ S_ic · 44) · V_Global`, `∑ ...`) so they are NEVER misclassified as body prose!
    private static func hasDisplayedMathSignature(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return false }
        let plainWords = plainAlphabeticWordCount(t)
        let cjk = cjkCharCount(t)
        if plainWords >= 6 || cjk >= 9 {
            return false
        }
        let hardMathOps: Set<UnicodeScalar> = ["=", "∑", "∏", "∫", "∂", "∇", "√", "±", "×", "÷", "≤", "≥", "≠", "≈", "∝"]
        let softMathOps: Set<UnicodeScalar> = ["+", "−", "·", "⋅", "·", "∙", "/", "{", "}", "μ", "ρ", "η", "θ", "λ", "Δ"]
        var hardCount = 0
        var softCount = 0
        for sc in t.unicodeScalars {
            if hardMathOps.contains(sc) { hardCount += 1 }
            if softMathOps.contains(sc) { softCount += 1 }
        }
        if hardCount >= 1 && plainWords <= 4 && cjk <= 4 { return true }
        if softCount >= 2 && plainWords <= 4 && cjk <= 4 { return true }
        if let first = t.first, (first == "+" || first == "−" || first == "=" || first == "×" || first == "·"), plainWords <= 5 {
            return true
        }
        if t.contains(")·") || t.contains(") ·") || t.contains(")⋅") || t.contains(")/(") || t.contains(") /") {
            return plainWords <= 4
        }
        return false
    }

    /// Dynamically discovers the page's active column left margins (handles 1-col, 2-col, Chinese CJK, and AGU wide 150pt left margins).
    private static func detectColumnLeftMargins(in lines: [PageTextLine], pageBounds: CGRect) -> [CGFloat] {
        var anchors: [CGFloat] = [pageBounds.minX + 38.0]
        let longLines = lines.filter { line in
            guard !line.isHeaderOrFooter,
                  !isAnyCaptionStart(line.text),
                  line.rect.width >= pageBounds.width * 0.28 else { return false }
            let cjk = cjkCharCount(line.text)
            let maxH: CGFloat = cjk >= 6 ? 22.5 : 18.0
            guard line.rect.height >= 6.5 && line.rect.height <= maxH else { return false }
            let wordCount = line.text.split(whereSeparator: \.isWhitespace).count + cjk / 2
            return wordCount >= 4
        }
        var buckets: [(x: CGFloat, count: Int)] = []
        for l in longLines {
            if let idx = buckets.firstIndex(where: { abs($0.x - l.rect.minX) <= 22.0 }) {
                let c = buckets[idx].count + 1
                let avg = (buckets[idx].x * CGFloat(buckets[idx].count) + l.rect.minX) / CGFloat(c)
                buckets[idx] = (avg, c)
            } else {
                buckets.append((l.rect.minX, 1))
            }
        }
        let dominant = buckets.filter { $0.count >= 2 }.sorted { $0.count > $1.count }.prefix(3).map(\.x)
        if !dominant.isEmpty {
            anchors = dominant
        }
        return anchors
    }

    private static func isNearDetectedColumnMargin(_ x: CGFloat, margins: [CGFloat], pageBounds: CGRect) -> Bool {
        if x <= pageBounds.minX + 82.0 { return true }
        if x >= pageBounds.midX - 6.0 && x <= pageBounds.midX + 42.0 { return true }
        return margins.contains { abs(x - $0) <= 28.0 }
    }

    private static func isSectionHeading(_ line: PageTextLine, margins: [CGFloat], pageBounds: CGRect) -> Bool {
        guard !line.isHeaderOrFooter, !isAnyCaptionStart(line.text) else { return false }
        guard isNearDetectedColumnMargin(line.rect.minX, margins: margins, pageBounds: pageBounds) else { return false }
        let t = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= 4 && t.count <= 96 else { return false }
        let dottedPat = #"^(?:[A-Z]\.\d+(?:\.\d+)*|\d+\.(?:\d+\.?)*)[ \t]+[A-Z\p{Han}][^\n]{1,76}$"#
        let undottedSubPat = #"^\d+(?:\.\d+)+[ \t]+[A-Z\p{Han}][^\n]{1,76}$"#
        if t.range(of: dottedPat, options: .regularExpression) != nil || t.range(of: undottedSubPat, options: .regularExpression) != nil {
            let tokens = t.split(whereSeparator: \.isWhitespace)
            let hasFormulaOrNumericCol = tokens.dropFirst().contains {
                $0.range(of: #"^(?:[+-]?\d+(?:\.\d+)?%?|.*[=+−±].*)$"#, options: .regularExpression) != nil
            }
            if !hasFormulaOrNumericCol && tokens.count <= 11 {
                return true
            }
        }
        let namedPat = #"^(?:Abstract|Introduction|Background|Methods|Methodology|Materials\s+and\s+[Mm]ethods|Experimental(?:\s+[Ss]ection)?|Results|Discussion|Results\s+and\s+[Dd]iscussion|Conclusions?|Summary|References|Bibliography|Literature\s+Cited|Acknowledgements?|Acknowledgments?|Appendix|Supplementary\s+(?:Information|Material|Data)|Data\s+Availability|Code\s+Availability)$"#
        return t.range(of: namedPat, options: [.regularExpression, .caseInsensitive]) != nil
    }

    // MARK: - Bitmap-Verified Shaded Box & Tabular Column-Gap Rejection

    /// Checks if a text line sits on a non-white shaded fill (e.g. AGU/Wiley shaded table boxes) OR has wide tabular horizontal column gaps.
    private static func isShadedOrTabularLine(
        _ rect: CGRect,
        pageBounds: CGRect,
        grayscalePixels: [UInt8],
        pixelWidth: Int,
        pixelHeight: Int
    ) -> Bool {
        guard rect.width > 30, rect.height > 2 else { return false }
        let rTop = max(0, min(pixelHeight - 1, Int(((pageBounds.maxY - rect.maxY) / pageBounds.height * CGFloat(pixelHeight)).rounded(.down))))
        let rBot = max(rTop, min(pixelHeight - 1, Int(((pageBounds.maxY - rect.minY) / pageBounds.height * CGFloat(pixelHeight)).rounded(.up))))
        let cLeft = max(0, min(pixelWidth - 1, Int(((rect.minX - pageBounds.minX) / pageBounds.width * CGFloat(pixelWidth)).rounded(.down))))
        let cRight = max(cLeft, min(pixelWidth - 1, Int(((rect.maxX - pageBounds.minX) / pageBounds.width * CGFloat(pixelWidth)).rounded(.up))))
        guard cRight > cLeft + 10 else { return false }

        // 1. Shaded background check (78th percentile brightness across the line box: white paper is 255, shaded table box is 220..247)
        var bgSamples: [UInt8] = []
        let step = max(1, (cRight - cLeft) / 24)
        for r in [rTop, (rTop + rBot) / 2, rBot] {
            let base = r * pixelWidth
            var c = cLeft
            while c <= cRight {
                bgSamples.append(grayscalePixels[base + c])
                c += step
            }
        }
        if !bgSamples.isEmpty {
            bgSamples.sort()
            let p78 = bgSamples[(bgSamples.count * 78) / 100]
            if p78 < 248 {
                return true
            }
        }

        // 2. Tabular multi-column gap check: body prose word spaces are ~2.5..6pt; table columns have >= 14.5pt blank gaps (or >= 2 gaps of >= 10.5pt)
        let ptsPerPxX = pageBounds.width / CGFloat(pixelWidth)
        var seenInk = false
        var curBlankPx = 0
        var internalGapsPts: [CGFloat] = []
        for c in cLeft...cRight {
            var colHasGlyph = false
            for r in rTop...rBot {
                if grayscalePixels[r * pixelWidth + c] < 228 {
                    colHasGlyph = true
                    break
                }
            }
            if colHasGlyph {
                if seenInk && curBlankPx > 0 {
                    let gapPts = CGFloat(curBlankPx) * ptsPerPxX
                    if gapPts >= 10.5 {
                        internalGapsPts.append(gapPts)
                    }
                }
                seenInk = true
                curBlankPx = 0
            } else if seenInk {
                curBlankPx += 1
            }
        }
        if let maxGap = internalGapsPts.max(), maxGap >= 15.5 {
            return true
        }
        if internalGapsPts.count >= 2 {
            return true
        }
        return false
    }

    // MARK: - Full Multi-Line (Including Bilingual Chinese+English) Caption Block Builder

    private static func growCaptionBlock(
        from chosen: PageTextLine,
        kind: HoverPeekTargetKind,
        baseNumber: String,
        in lines: [PageTextLine],
        margins: [CGFloat],
        pageBounds: CGRect,
        grayscalePixels: [UInt8],
        pixelWidth: Int,
        pixelHeight: Int
    ) -> CaptionBlockInfo {
        var capLines: [PageTextLine] = [chosen]
        let normBase = baseNumber.uppercased()
        let isBareHeaderLine = chosen.text.count <= 16

        let sameColCandidates = lines
            .filter { !$0.isHeaderOrFooter && $0.rect.maxY < chosen.rect.maxY - 0.8 }
            .filter {
                (abs($0.rect.minX - chosen.rect.minX) <= 44.0 || abs($0.rect.midX - chosen.rect.midX) <= 48.0)
                    && abs($0.rect.height - chosen.rect.height) <= 4.2
            }
            .sorted { $0.rect.maxY > $1.rect.maxY }

        var curMinY = chosen.rect.minY
        var refHeight = chosen.rect.height
        let isFullWidthCaption = chosen.rect.width > pageBounds.width * 0.56
        let baseMaxGap = min(9.5, max(5.2, chosen.rect.height * 0.80))

        for (idx, cand) in sameColCandidates.enumerated() {
            let gap = curMinY - cand.rect.maxY
            let isBilingualTwin: Bool = {
                if let info = captionHeaderInfo(cand.text) {
                    return info.kind == kind && info.baseNumber == normBase
                }
                return false
            }()
            let allowedGap = (idx == 0 && (isBareHeaderLine || isBilingualTwin)) ? max(baseMaxGap, 11.5) : baseMaxGap
            if gap > allowedGap { break }
            if gap < -refHeight { continue }

            if let otherInfo = captionHeaderInfo(cand.text),
               !(otherInfo.kind == kind && otherInfo.baseNumber == normBase) {
                break
            }
            if isSectionHeading(cand, margins: margins, pageBounds: pageBounds) { break }

            if kind == .table {
                let colStart = max(0, Int(((min(chosen.rect.minX, cand.rect.minX) - pageBounds.minX) / pageBounds.width * CGFloat(pixelWidth)).rounded(.down)))
                let colEnd = min(pixelWidth - 1, colStart + max(18, Int((pageBounds.width * 0.36 / pageBounds.width * CGFloat(pixelWidth)).rounded())))
                if hasHorizontalTableRuleBetween(
                    yTop: curMinY + 0.5,
                    yBot: cand.rect.minY + 1.0,
                    colMin: colStart,
                    colMax: colEnd,
                    pageBounds: pageBounds,
                    grayscalePixels: grayscalePixels,
                    pixelWidth: pixelWidth,
                    pixelHeight: pixelHeight
                ) {
                    break
                }
            }

            if isFullWidthCaption && cand.rect.width < pageBounds.width * 0.48 && !isBilingualTwin {
                let hasRightSibling = lines.contains {
                    !$0.isHeaderOrFooter && $0.rect.minX >= pageBounds.midX - 8.0 && abs($0.rect.midY - cand.rect.midY) <= 4.5
                }
                if hasRightSibling { break }
            }
            if !isBilingualTwin && cand.rect.height > refHeight + 1.5 && gap > 3.0 { break }
            capLines.append(cand)
            curMinY = min(curMinY, cand.rect.minY)
            if idx == 0 && isBareHeaderLine {
                refHeight = cand.rect.height
            }
        }

        // Nature-style 2-column figure caption continuation when graphic above spans both columns
        if kind == .figure,
           chosen.rect.maxX <= pageBounds.midX + 14.0 {
            let rightColStarts = lines
                .filter { !$0.isHeaderOrFooter && $0.rect.minX >= pageBounds.midX - 14.0 && $0.rect.minX <= pageBounds.midX + 36.0 }
                .filter { abs($0.rect.maxY - chosen.rect.maxY) <= 6.5 && abs($0.rect.height - chosen.rect.height) <= 1.8 }
                .sorted { $0.rect.maxY > $1.rect.maxY }

            if let rightFirst = rightColStarts.first,
               !isAnyCaptionStart(rightFirst.text),
               !isSectionHeading(rightFirst, margins: margins, pageBounds: pageBounds) {
                // Verify graphic ink exists above BOTH left and right halves
                let probeTop = min(pageBounds.maxY - 24.0, chosen.rect.maxY + 130.0)
                let rTop = max(0, min(pixelHeight - 1, Int(((pageBounds.maxY - probeTop) / pageBounds.height * CGFloat(pixelHeight)).rounded(.down))))
                let rBot = max(rTop, min(pixelHeight - 1, Int(((pageBounds.maxY - (chosen.rect.maxY + 5.0)) / pageBounds.height * CGFloat(pixelHeight)).rounded(.down))))
                var rightInk = 0
                for r in rTop...rBot {
                    let base = r * pixelWidth
                    for c in (pixelWidth / 2 + 4)..<pixelWidth where grayscalePixels[base + c] < 238 {
                        rightInk += 1
                    }
                }
                let rightHasOwnCapAbove = lines.contains {
                    guard !$0.isHeaderOrFooter, $0.rect.minX >= pageBounds.midX - 10.0,
                          $0.rect.minY > rightFirst.rect.maxY && $0.rect.maxY <= probeTop + 20.0 else { return false }
                    return isAnyCaptionStart($0.text)
                }
                if rightInk >= 80 && !rightHasOwnCapAbove {
                    capLines.append(rightFirst)
                    var rightCurMinY = rightFirst.rect.minY
                    let rightColRest = lines
                        .filter { !$0.isHeaderOrFooter && $0.rect.maxY < rightFirst.rect.maxY - 0.8 }
                        .filter { abs($0.rect.minX - rightFirst.rect.minX) <= 28.0 && abs($0.rect.height - rightFirst.rect.height) <= 2.2 }
                        .sorted { $0.rect.maxY > $1.rect.maxY }
                    for cand in rightColRest {
                        let gap = rightCurMinY - cand.rect.maxY
                        if gap > baseMaxGap { break }
                        if gap < -rightFirst.rect.height { continue }
                        if isAnyCaptionStart(cand.text) || isSectionHeading(cand, margins: margins, pageBounds: pageBounds) { break }
                        if cand.rect.minY < curMinY - chosen.rect.height * 2.2 { break }
                        capLines.append(cand)
                        rightCurMinY = min(rightCurMinY, cand.rect.minY)
                    }
                }
            }
        }

        let fullRect = capLines.reduce(chosen.rect) { $0.union($1.rect) }
        return CaptionBlockInfo(rect: fullRect, kind: kind, baseNumber: normBase, lineCount: capLines.count, firstLine: chosen)
    }

    private static func findCaptionBlock(
        in lines: [PageTextLine],
        kind: HoverPeekTargetKind,
        baseNumber: String,
        destPoint: CGPoint?,
        pageBounds: CGRect,
        grayscalePixels: [UInt8],
        pixelWidth: Int,
        pixelHeight: Int
    ) -> CaptionBlockInfo? {
        let normTarget = baseNumber.uppercased()
        let matches = lines.filter { line in
            guard !line.isHeaderOrFooter, let info = captionHeaderInfo(line.text) else { return false }
            guard info.kind == kind && info.baseNumber == normTarget else { return false }
            // Reject mid-paragraph line-wrapped inline citations (e.g. "...reported in\nFig. 2. The selected days...")
            let isWrappedInsideProseParagraph = lines.contains { prev in
                guard !prev.isHeaderOrFooter, prev.rect.midY > line.rect.midY + 1.0 else { return false }
                let vGap = prev.rect.minY - line.rect.maxY
                guard vGap >= -1.8 && vGap <= max(6.2, line.rect.height * 0.70) else { return false }
                guard abs(prev.rect.height - line.rect.height) <= 1.1 else { return false }
                guard abs(prev.rect.minX - line.rect.minX) <= 24.0 else { return false }
                if isAnyCaptionStart(prev.text) { return false }
                return plainAlphabeticWordCount(prev.text) >= 3 || cjkCharCount(prev.text) >= 5
            }
            return !isWrappedInsideProseParagraph
        }
        guard !matches.isEmpty else { return nil }

        let sortedTopDown = matches.sorted { $0.rect.maxY > $1.rect.maxY }
        let chosen: PageTextLine = {
            if let dp = destPoint, sortedTopDown.count > 1 {
                let closest = sortedTopDown.min(by: { abs($0.rect.midY - dp.y) < abs($1.rect.midY - dp.y) })!
                if let upperTwin = sortedTopDown.first(where: { $0.rect.maxY > closest.rect.maxY && ($0.rect.minY - closest.rect.maxY) <= 16.0 }) {
                    return upperTwin
                }
                return closest
            }
            return sortedTopDown[0]
        }()

        let margins = detectColumnLeftMargins(in: lines, pageBounds: pageBounds)
        return growCaptionBlock(
            from: chosen,
            kind: kind,
            baseNumber: normTarget,
            in: lines,
            margins: margins,
            pageBounds: pageBounds,
            grayscalePixels: grayscalePixels,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight
        )
    }

    private static func findAllOtherCaptionBlocks(
        in lines: [PageTextLine],
        excluding targetCaptionRect: CGRect,
        targetKind: HoverPeekTargetKind? = nil,
        targetBaseNumber: String? = nil,
        margins: [CGFloat],
        pageBounds: CGRect,
        grayscalePixels: [UInt8],
        pixelWidth: Int,
        pixelHeight: Int
    ) -> [CaptionBlockInfo] {
        var blocks: [CaptionBlockInfo] = []
        let sortedTopDown = lines.filter { !$0.isHeaderOrFooter }.sorted { $0.rect.maxY > $1.rect.maxY }
        for line in sortedTopDown {
            if line.rect.intersects(targetCaptionRect.insetBy(dx: -2, dy: -2)) { continue }
            guard let info = captionHeaderInfo(line.text) else { continue }
            if let tk = targetKind, let tb = targetBaseNumber?.uppercased(),
               info.kind == tk && info.baseNumber == tb,
               abs(line.rect.midY - targetCaptionRect.midY) <= 32.0 {
                continue
            }
            if blocks.contains(where: { $0.rect.intersects(line.rect.insetBy(dx: -2, dy: -2)) }) { continue }
            let grown = growCaptionBlock(
                from: line,
                kind: info.kind,
                baseNumber: info.baseNumber,
                in: lines,
                margins: margins,
                pageBounds: pageBounds,
                grayscalePixels: grayscalePixels,
                pixelWidth: pixelWidth,
                pixelHeight: pixelHeight
            )
            blocks.append(grown)
        }
        return blocks
    }

    // MARK: - Math-Safe & Shaded-Table-Safe Prose Paragraph Detector

    private static func identifyBodyTextLines(
        in lines: [PageTextLine],
        excluding excludedRects: [CGRect],
        margins: [CGFloat],
        pageBounds: CGRect,
        grayscalePixels: [UInt8],
        pixelWidth: Int,
        pixelHeight: Int
    ) -> [PageTextLine] {
        let minProseWidth = pageBounds.width * 0.31
        func isExcluded(_ r: CGRect) -> Bool {
            excludedRects.contains { ex in
                let hOverlap = min(r.maxX, ex.maxX) - max(r.minX, ex.minX) > 4.0
                let vOverlap = min(r.maxY, ex.maxY) - max(r.minY, ex.minY) > 1.5
                return hOverlap && vOverlap
            }
        }
        func sameColumn(_ a: CGRect, _ b: CGRect) -> Bool {
            let aRight = pageBounds.width >= 380 && a.minX >= pageBounds.midX - 6.0 && margins.contains(where: { $0 < pageBounds.midX - 30.0 })
            let bRight = pageBounds.width >= 380 && b.minX >= pageBounds.midX - 6.0 && margins.contains(where: { $0 < pageBounds.midX - 30.0 })
            return aRight == bRight && abs(a.minX - b.minX) <= 28.0
        }

        var confirmedIndices = Set<Int>()

        // Pass 1: Core full-width prose lines + academic section headings (strictly rejecting shaded boxes, tabular column gaps, and math lines)
        for (i, line) in lines.enumerated() {
            guard !line.isHeaderOrFooter, !isExcluded(line.rect), !isAnyCaptionStart(line.text) else { continue }
            if isSectionHeading(line, margins: margins, pageBounds: pageBounds) {
                if !isShadedOrTabularLine(line.rect, pageBounds: pageBounds, grayscalePixels: grayscalePixels, pixelWidth: pixelWidth, pixelHeight: pixelHeight) {
                    confirmedIndices.insert(i)
                }
                continue
            }
            let cjk = cjkCharCount(line.text)
            let maxLineH: CGFloat = cjk >= 7 ? 22.5 : 18.2
            guard isNearDetectedColumnMargin(line.rect.minX, margins: margins, pageBounds: pageBounds),
                  line.rect.width >= minProseWidth,
                  line.rect.height >= 6.5 && line.rect.height <= maxLineH else { continue }

            if hasDisplayedMathSignature(line.text) { continue }
            if isEquationTagLine(line.text, matchingNumber: nil, rect: line.rect, pageBounds: pageBounds) { continue }
            if !(isGenuineChineseProseText(line.text) && (line.text.contains("，") || line.text.contains("。"))), isShadedOrTabularLine(line.rect, pageBounds: pageBounds, grayscalePixels: grayscalePixels, pixelWidth: pixelWidth, pixelHeight: pixelHeight) {
                continue
            }

            let words = line.text.split(whereSeparator: \.isWhitespace)
            guard (line.text.count >= 28 && words.count >= 5 && plainAlphabeticWordCount(line.text) >= 3) || isGenuineChineseProseText(line.text) else {
                continue
            }
            let digitsAndMath = line.text.unicodeScalars.filter {
                CharacterSet.decimalDigits.contains($0) || $0 == "%" || $0 == "±" || $0 == "="
            }.count
            let letters = line.text.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
            let maxAllowedRatio: Double = (cjk >= 8 || (words.count >= 7 && letters >= 26)) ? 0.36 : 0.25
            if letters == 0 || Double(digitsAndMath) / Double(max(1, letters + digitsAndMath)) > maxAllowedRatio {
                continue
            }

            var hasNeighbor = false
            for (j, other) in lines.enumerated() where i != j && !other.isHeaderOrFooter && !isExcluded(other.rect) {
                guard sameColumn(line.rect, other.rect),
                      other.rect.width >= minProseWidth * 0.80,
                      abs(other.rect.height - line.rect.height) <= 3.5 else { continue }
                let vGap = min(abs(line.rect.minY - other.rect.maxY), abs(other.rect.minY - line.rect.maxY))
                if vGap <= max(9.5, line.rect.height * 0.92) {
                    hasNeighbor = true
                    break
                }
            }
            if hasNeighbor || (line.rect.width >= pageBounds.width * 0.38 && (line.text.count >= 45 || cjk >= 12)) {
                confirmedIndices.insert(i)
            }
        }

        // Pass 2: Propagate confirmed paragraphs ONLY to genuine prose tail lines — NEVER into multi-line equations or table rows!
        var changed = true
        var passes = 0
        while changed && passes < 4 {
            changed = false
            passes += 1
            for (i, cand) in lines.enumerated() where !confirmedIndices.contains(i) {
                guard !cand.isHeaderOrFooter,
                      !isExcluded(cand.rect),
                      !isAnyCaptionStart(cand.text),
                      isNearDetectedColumnMargin(cand.rect.minX, margins: margins, pageBounds: pageBounds) else { continue }
                let cjk = cjkCharCount(cand.text)
                let maxLineH: CGFloat = cjk >= 4 ? 22.5 : 18.2
                guard cand.rect.height >= 6.5 && cand.rect.height <= maxLineH else { continue }
                if isEquationTagLine(cand.text, matchingNumber: nil, rect: cand.rect, pageBounds: pageBounds) {
                    continue
                }
                if hasDisplayedMathSignature(cand.text) {
                    continue
                }
                if !(isGenuineChineseProseText(cand.text) && (cand.text.contains("，") || cand.text.contains("。"))), isShadedOrTabularLine(cand.rect, pageBounds: pageBounds, grayscalePixels: grayscalePixels, pixelWidth: pixelWidth, pixelHeight: pixelHeight) {
                    continue
                }
                let plainWords = plainAlphabeticWordCount(cand.text)
                guard plainWords >= 2 || (cjk >= 5 && (cand.text.contains("，") || cand.text.contains("。") || cand.text.contains("；") || cand.text.contains("、") || cjk >= 7)) else { continue }

                for idx in confirmedIndices {
                    let neighbor = lines[idx]
                    guard sameColumn(cand.rect, neighbor.rect),
                          abs(cand.rect.height - neighbor.rect.height) <= 3.0 else { continue }
                    let vGap = min(abs(cand.rect.minY - neighbor.rect.maxY), abs(neighbor.rect.minY - cand.rect.maxY))
                    if vGap <= max(7.2, neighbor.rect.height * 0.65) {
                        confirmedIndices.insert(i)
                        changed = true
                        break
                    }
                }
            }
        }

        return confirmedIndices.sorted().map { lines[$0] }
    }

    /// Filters confirmed prose lines to multi-line paragraphs (or section headings / top-of-column prose separated by whitespace)
    /// so isolated single text labels inside multi-panel schematic Figures (A, B, C, D) NEVER split a figure!
    private static func filterParagraphBarriersForFigure(
        _ proseLines: [PageTextLine],
        margins: [CGFloat],
        pageBounds: CGRect,
        contentTopY: CGFloat
    ) -> [PageTextLine] {
        guard !proseLines.isEmpty else { return [] }
        var kept: [PageTextLine] = []
        for (i, line) in proseLines.enumerated() {
            if isSectionHeading(line, margins: margins, pageBounds: pageBounds) {
                kept.append(line)
                continue
            }
            let hasSameColProseNeighbor = proseLines.enumerated().contains { j, other in
                guard i != j else { return false }
                let sameCol = abs(line.rect.minX - other.rect.minX) <= 28.0
                let vGap = min(abs(line.rect.minY - other.rect.maxY), abs(other.rect.minY - line.rect.maxY))
                return sameCol && vGap <= max(10.5, line.rect.height * 0.95)
            }
            if hasSameColProseNeighbor || line.rect.maxY >= contentTopY - 22.0 {
                kept.append(line)
            }
        }
        return kept
    }

    // MARK: - Horizontal Table Rule Detector (Distinguishes Full-Span `toprule`/`midrule`/`bottomrule` from Partial `cmidrule`s)

    private static func findHorizontalTableRules(
        yTop: CGFloat,
        yBot: CGFloat,
        colMin: Int,
        colMax: Int,
        pageBounds: CGRect,
        grayscalePixels: [UInt8],
        pixelWidth: Int,
        pixelHeight: Int
    ) -> [HorizontalRuleInfo] {
        guard yTop > yBot + 2.0, colMax > colMin + 8 else { return [] }
        let startRow = max(0, min(pixelHeight - 1, Int(((pageBounds.maxY - yTop) / pageBounds.height * CGFloat(pixelHeight)).rounded(.down))))
        let endRow = max(startRow, min(pixelHeight - 1, Int(((pageBounds.maxY - yBot) / pageBounds.height * CGFloat(pixelHeight)).rounded(.up))))
        let spanCols = colMax - colMin + 1
        let minContinuousRun = max(14, Int(Double(spanCols) * 0.50))
        let minTotalDark = max(16, Int(Double(spanCols) * 0.58))

        func localBgGray(around row: Int) -> UInt8 {
            let rA = max(0, row - 3)
            let rB = min(pixelHeight - 1, row + 3)
            let step = max(1, spanCols / 16)
            var samples: [UInt8] = []
            samples.reserveCapacity(36)
            for rr in [rA, rB] where rr != row {
                let base = rr * pixelWidth
                var c = colMin
                while c <= colMax {
                    samples.append(grayscalePixels[base + c])
                    c += step
                }
            }
            guard !samples.isEmpty else { return 255 }
            samples.sort()
            return samples[(samples.count * 3) / 4]
        }

        func evaluateRow(_ r: Int) -> (ok: Bool, leftC: Int, rightC: Int, totalDark: Int)? {
            let bg = localBgGray(around: r)
            let thresh: UInt8 = UInt8(max(40, min(240, Int(bg) - 13)))
            let base = r * pixelWidth
            var totalDark = 0
            var curRun = 0
            var bestRun = 0
            var gapBudget = 0
            var firstDark = -1
            var lastDark = -1
            for c in colMin...colMax {
                if grayscalePixels[base + c] < thresh {
                    if firstDark < 0 { firstDark = c }
                    lastDark = c
                    totalDark += 1
                    curRun += 1
                    gapBudget = 2
                    if curRun > bestRun { bestRun = curRun }
                } else if gapBudget > 0 && curRun > 0 {
                    gapBudget -= 1
                    curRun += 1
                } else {
                    curRun = 0
                    gapBudget = 0
                }
            }
            guard totalDark >= minTotalDark, bestRun >= minContinuousRun, firstDark >= 0, lastDark > firstDark else {
                return nil
            }
            return (true, firstDark, lastDark, totalDark)
        }

        var rules: [HorizontalRuleInfo] = []
        var r = startRow
        while r <= endRow {
            if let first = evaluateRow(r) {
                var bot = r
                var minLeft = first.leftC
                var maxRight = first.rightC
                var maxDark = first.totalDark
                while bot + 1 <= endRow && (bot - r + 1) <= 5, let nxt = evaluateRow(bot + 1) {
                    bot += 1
                    minLeft = min(minLeft, nxt.leftC)
                    maxRight = max(maxRight, nxt.rightC)
                    maxDark = max(maxDark, nxt.totalDark)
                }
                let thickness = bot - r + 1
                if thickness <= 7 {
                    let yPDF = pageBounds.maxY - (CGFloat(bot + 1) / CGFloat(pixelHeight)) * pageBounds.height
                    // A full-span table rule (`toprule`, `midrule`, `bottomrule`) spans >= 72% of the column/page width
                    // and reaches within 19% of BOTH left and right edges (never a partial right-aligned `cmidrule`!).
                    let edgeAllowance = Int(Double(spanCols) * 0.19)
                    let fullSpan = (minLeft <= colMin + edgeAllowance)
                        && (maxRight >= colMax - edgeAllowance)
                        && (Double(maxDark) >= Double(spanCols) * 0.72)
                    rules.append(HorizontalRuleInfo(
                        topRow: r,
                        botRow: bot,
                        yPDF: yPDF,
                        leftCol: minLeft,
                        rightCol: maxRight,
                        isFullSpan: fullSpan
                    ))
                }
                r = bot + 1
            } else {
                r += 1
            }
        }
        return rules
    }

    private static func hasHorizontalTableRuleBetween(
        yTop: CGFloat,
        yBot: CGFloat,
        colMin: Int,
        colMax: Int,
        pageBounds: CGRect,
        grayscalePixels: [UInt8],
        pixelWidth: Int,
        pixelHeight: Int
    ) -> Bool {
        !findHorizontalTableRules(
            yTop: yTop,
            yBot: yBot,
            colMin: colMin,
            colMax: colMax,
            pageBounds: pageBounds,
            grayscalePixels: grayscalePixels,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight
        ).isEmpty
    }

    // MARK: - Complete Whole-Table Bottom Finder (Never Stops at `cmidrule` or `midrule`)

    private static func estimateTableBottomY(
        captionRect: CGRect,
        colMin: Int,
        colMax: Int,
        horizMinX: CGFloat,
        horizMaxX: CGFloat,
        hardBottomY: CGFloat,
        allLines: [PageTextLine],
        proseBarriers: [PageTextLine],
        pageBounds: CGRect,
        grayscalePixels: [UInt8],
        pixelWidth: Int,
        pixelHeight: Int
    ) -> CGFloat {
        let glyphInkThreshold: UInt8 = 226
        func pdfYToRow(_ y: CGFloat) -> Int {
            let norm = (pageBounds.maxY - y) / pageBounds.height
            return max(0, min(pixelHeight - 1, Int((norm * CGFloat(pixelHeight)).rounded(.down))))
        }
        func rowToPDFY(_ r: Int) -> CGFloat {
            pageBounds.maxY - (CGFloat(r + 1) / CGFloat(pixelHeight)) * pageBounds.height
        }

        let scanTopY = captionRect.minY - 0.5
        guard scanTopY > hardBottomY + 8.0 else { return hardBottomY }

        let allRules = findHorizontalTableRules(
            yTop: scanTopY,
            yBot: hardBottomY,
            colMin: colMin,
            colMax: colMax,
            pageBounds: pageBounds,
            grayscalePixels: grayscalePixels,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight
        )
        let fullSpanRules = allRules.filter(\.isFullSpan)

        let ptsPerPxY = pageBounds.height / CGFloat(pixelHeight)
        let startRow = pdfYToRow(scanTopY)
        let endRow = max(startRow, pdfYToRow(hardBottomY))
        let overlappingProse = proseBarriers
            .filter { min($0.rect.maxX, horizMaxX) - max($0.rect.minX, horizMinX) > 24.0 }
            .sorted { $0.rect.maxY > $1.rect.maxY }

        // Helper: check if >= 2 consecutive same-column confirmed body-prose lines sit in (yLow .. yHigh)
        func hasMultiLineProseBlockBetween(yHigh: CGFloat, yLow: CGFloat) -> Bool {
            let between = overlappingProse.filter { $0.rect.maxY <= yHigh - 1.0 && $0.rect.minY >= yLow + 1.0 }
            guard between.count >= 2 else { return false }
            for i in 0..<(between.count - 1) {
                for j in (i + 1)..<between.count {
                    let a = between[i], b = between[j]
                    let sameCol = abs(a.rect.minX - b.rect.minX) <= 28.0
                    let gap = min(abs(a.rect.minY - b.rect.maxY), abs(b.rect.minY - a.rect.maxY))
                    if sameCol && gap <= max(10.5, a.rect.height * 0.95) {
                        return true
                    }
                }
            }
            return false
        }

        // Helper: attach genuine table footnotes (`^a`, `*`, `Note.`, `注：`, smaller font) immediately below a table bottom Y
        func attachFootnotesBelow(tableBottomY: CGFloat, tableBottomRow: Int) -> CGFloat {
            let sortedProseHeights = proseBarriers.map(\.rect.height).sorted()
            let medianBodyHeight: CGFloat = sortedProseHeights.isEmpty ? 10.5 : sortedProseHeights[sortedProseHeights.count / 2]

            let immediateLinesBelow = allLines.filter { line in
                !line.isHeaderOrFooter
                    && min(line.rect.maxX, horizMaxX) - max(line.rect.minX, horizMinX) > 12.0
                    && line.rect.maxY <= tableBottomY + 1.5
                    && (tableBottomY - line.rect.maxY) <= 15.0
            }

            let hasGenuineFootnoteStart: Bool = {
                guard !immediateLinesBelow.isEmpty else { return false }
                return immediateLinesBelow.contains { line in
                    let t = line.text.trimmingCharacters(in: .whitespaces)
                    let hasExplicitPrefix = t.range(of: #"^(?:[\*\†\‡\§¶]|Note[s]?[:\.\s]|Source[s]?[:\.\s]|注[:：\s]|[a-d1-4][\s\.\)])"#, options: .regularExpression) != nil
                    if hasExplicitPrefix { return true }
                    // Plain Chinese sentence without `注：` / `*` is always a body paragraph, never a table footnote!
                    if cjkCharCount(t) >= 4 { return false }
                    let smallerFont = line.rect.height <= medianBodyHeight - 0.85
                    let tinySuperscript = t.count <= 2 && line.rect.height <= medianBodyHeight * 0.82
                    return smallerFont || tinySuperscript
                }
            }()

            guard hasGenuineFootnoteStart else {
                return max(hardBottomY, tableBottomY + 0.2)
            }

            // Stop above the first non-footnote multi-line prose paragraph
            let proseStopY: CGFloat = {
                let belowProse = overlappingProse.filter { line in
                    guard line.rect.maxY <= tableBottomY + 1.0 else { return false }
                    let t = line.text.trimmingCharacters(in: .whitespaces)
                    let hasPrefix = t.range(of: #"^(?:[\*\†\‡\§¶]|Note[s]?[:\.\s]|Source[s]?[:\.\s]|注[:：\s]|[a-d1-4][\s\.\)])"#, options: .regularExpression) != nil
                    let smaller = cjkCharCount(t) < 4 && line.rect.height <= medianBodyHeight - 0.85
                    if (tableBottomY - line.rect.maxY) <= 15.0 && (hasPrefix || smaller) {
                        return false
                    }
                    return true
                }
                for (idx, pLine) in belowProse.enumerated() {
                    let hasNext = belowProse.dropFirst(idx + 1).contains {
                        abs($0.rect.minX - pLine.rect.minX) <= 28.0 && (pLine.rect.minY - $0.rect.maxY) <= max(10.5, pLine.rect.height * 0.95)
                    }
                    if hasNext || cjkCharCount(pLine.text) >= 8 {
                        return max(hardBottomY, pLine.rect.maxY + 2.5)
                    }
                }
                return hardBottomY
            }()

            let footStartMaxGapPx = max(3, Int((13.5 / ptsPerPxY).rounded()))
            let footContMaxGapPx = max(3, Int((10.0 / ptsPerPxY).rounded()))
            var lastFootRow = tableBottomRow
            var startedFootnote = false
            var blankRun = 0
            let limitRow = max(tableBottomRow, min(endRow, pdfYToRow(proseStopY)))

            if tableBottomRow + 1 <= limitRow {
                for r in (tableBottomRow + 1)...limitRow {
                    let base = r * pixelWidth
                    var rowHasGlyphs = false
                    for c in colMin...colMax {
                        if grayscalePixels[base + c] < glyphInkThreshold { rowHasGlyphs = true; break }
                    }
                    if rowHasGlyphs {
                        startedFootnote = true
                        lastFootRow = r
                        blankRun = 0
                    } else {
                        blankRun += 1
                        let maxAllowed = startedFootnote ? footContMaxGapPx : footStartMaxGapPx
                        if blankRun >= maxAllowed { break }
                    }
                }
            }
            return max(proseStopY, rowToPDFY(lastFootRow) - 2.5)
        }

        // Path A: Ruled academic table (`toprule` + `midrule` + `bottomrule`, ignoring partial `cmidrule`s!).
        // Keep accepting every full-span rule of this table until a true multi-line body-prose paragraph intervenes!
        if let firstRule = fullSpanRules.first,
           captionRect.minY - firstRule.yPDF <= 42.0 {
            var acceptedRules: [HorizontalRuleInfo] = [firstRule]
            for nextRule in fullSpanRules.dropFirst() {
                let prev = acceptedRules.last!
                // Only stop before `nextRule` if a genuine multi-line body-prose paragraph sits between `prev` and `nextRule`
                if (firstRule.yPDF - prev.yPDF > 28.0) && hasMultiLineProseBlockBetween(yHigh: prev.yPDF, yLow: nextRule.yPDF) {
                    break
                }
                acceptedRules.append(nextRule)
            }

            if let lastRule = acceptedRules.last,
               acceptedRules.count >= 2,
               (firstRule.yPDF - lastRule.yPDF > 32.0) {
                // Only when count == 2 (a deep 2-deck header with no 3rd rule), check if a shaded table box continues immediately within 12pt below rule #2.
                // When acceptedRules.count >= 3 (toprule + midrule + bottomrule), lastRule is ALWAYS bottomrule!
                let shadedTableContinuesBelowSecondRule: Bool = {
                    guard acceptedRules.count == 2 else { return false }
                    let rProbe = min(pixelHeight - 1, lastRule.botRow + max(2, Int((8.0 / ptsPerPxY).rounded())))
                    guard rProbe > lastRule.botRow else { return false }
                    var shaded = 0
                    let span = max(1, colMax - colMin + 1)
                    for c in colMin...colMax where grayscalePixels[rProbe * pixelWidth + c] < 248 {
                        shaded += 1
                    }
                    return Double(shaded) >= Double(span) * 0.55
                }()

                if !shadedTableContinuesBelowSecondRule {
                    return attachFootnotesBelow(tableBottomY: lastRule.yPDF, tableBottomRow: lastRule.botRow)
                }
            }
        }

        // Path B: Shaded-box tables (e.g. AGU/Wiley shaded fill without dark bottomrule) & unruled tables
        // Stop at the first genuine multi-line post-table prose paragraph (below any header rules) or >= 20pt white gap.
        let searchStartY = fullSpanRules.last.map { min(captionRect.minY - 14.0, $0.yPDF - 2.0) } ?? (captionRect.minY - 14.0)
        let proseLimitY: CGFloat = {
            let belowProse = overlappingProse.filter { $0.rect.maxY <= searchStartY }
            for (idx, pLine) in belowProse.enumerated() {
                let hasNext = belowProse.dropFirst(idx + 1).contains {
                    abs($0.rect.minX - pLine.rect.minX) <= 28.0 && (pLine.rect.minY - $0.rect.maxY) <= max(10.5, pLine.rect.height * 0.95)
                }
                if hasNext {
                    return max(hardBottomY, pLine.rect.maxY + 3.0)
                }
            }
            return hardBottomY
        }()

        let limitRow = max(startRow, min(endRow, pdfYToRow(proseLimitY)))
        let spanCols = max(1, colMax - colMin + 1)
        let gapPx = max(6, Int((19.0 / ptsPerPxY).rounded()))
        var seenContent = false
        var lastContentRow = startRow
        var blankWhiteRun = 0

        for r in startRow...limitRow {
            let base = r * pixelWidth
            var glyphCount = 0
            var shadedCount = 0
            for c in colMin...colMax {
                let v = grayscalePixels[base + c]
                if v < glyphInkThreshold { glyphCount += 1 }
                if v < 248 { shadedCount += 1 }
            }
            let rowIsShadedBox = Double(shadedCount) >= Double(spanCols) * 0.55
            if glyphCount > 0 || rowIsShadedBox {
                seenContent = true
                lastContentRow = r
                blankWhiteRun = 0
            } else if seenContent {
                blankWhiteRun += 1
                if blankWhiteRun >= gapPx { break }
            }
        }

        if seenContent {
            let rawBotY = rowToPDFY(lastContentRow)
            return attachFootnotesBelow(tableBottomY: rawBotY, tableBottomRow: lastContentRow)
        }
        return proseLimitY
    }

    // MARK: - Whole-Float (Complete Figure & Complete Table) Layout Isolation

    private static func computeFloatCropUsingLayout(
        pageBounds: CGRect,
        targetKind: HoverPeekTargetKind,
        displayLabel: String?,
        captionInfo: CaptionBlockInfo,
        lines: [PageTextLine],
        grayscalePixels: [UInt8],
        pixelWidth: Int,
        pixelHeight: Int
    ) -> HoverPeekCropResult? {
        let captionRect = captionInfo.rect
        let inkThreshold: UInt8 = 238
        func pdfXToCol(_ x: CGFloat) -> Int {
            let norm = (x - pageBounds.minX) / pageBounds.width
            return max(0, min(pixelWidth - 1, Int((norm * CGFloat(pixelWidth)).rounded(.down))))
        }
        func pdfYToRow(_ y: CGFloat) -> Int {
            let norm = (pageBounds.maxY - y) / pageBounds.height
            return max(0, min(pixelHeight - 1, Int((norm * CGFloat(pixelHeight)).rounded(.down))))
        }

        let headerBottomY = lines
            .filter { $0.isHeaderOrFooter && $0.rect.minY > pageBounds.midY }
            .map(\.rect.minY)
            .min() ?? (pageBounds.maxY - 8.0)
        let footerTopY = lines
            .filter { $0.isHeaderOrFooter && $0.rect.maxY < pageBounds.midY }
            .map(\.rect.maxY)
            .max() ?? (pageBounds.minY + 8.0)

        let hasDetectedHeader = lines.contains { $0.isHeaderOrFooter && $0.rect.minY > pageBounds.midY }
        let hasDetectedFooter = lines.contains { $0.isHeaderOrFooter && $0.rect.maxY < pageBounds.midY }
        let contentTopY = max(
            captionRect.maxY + 2.0,
            min(pageBounds.maxY - 6.0, headerBottomY - (hasDetectedHeader ? 9.0 : 4.0))
        )
        let contentBottomY = min(
            captionRect.minY - 2.0,
            max(pageBounds.minY + 6.0, footerTopY + (hasDetectedFooter ? 8.0 : 4.0))
        )

        let margins = detectColumnLeftMargins(in: lines, pageBounds: pageBounds)
        let otherCaptionBlocks = findAllOtherCaptionBlocks(
            in: lines,
            excluding: captionRect,
            targetKind: captionInfo.kind,
            targetBaseNumber: captionInfo.baseNumber,
            margins: margins,
            pageBounds: pageBounds,
            grayscalePixels: grayscalePixels,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight
        )
        let allExcludedRects = [captionRect] + otherCaptionBlocks.map(\.rect)
        let rawProseBarriers = identifyBodyTextLines(
            in: lines,
            excluding: allExcludedRects,
            margins: margins,
            pageBounds: pageBounds,
            grayscalePixels: grayscalePixels,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight
        )
        let figureSafeProseBarriers = filterParagraphBarriersForFigure(
            rawProseBarriers,
            margins: margins,
            pageBounds: pageBounds,
            contentTopY: contentTopY
        )

        // Step 1: Single-Column vs Full-Width (Preserves 2x2 / Multi-Column A/B/C/D Subpanels Whole!)
        let captionSpansCenter = captionRect.minX < pageBounds.midX - 20.0 && captionRect.maxX > pageBounds.midX + 20.0
        var isFullWidth = captionSpansCenter || (pageBounds.width > pageBounds.height * 1.02)
        var detectedGutterX: CGFloat? = nil

        if !isFullWidth {
            let captionInLeftCol = captionRect.midX < pageBounds.midX
            let probeYMin: CGFloat = (targetKind == .figure)
                ? (captionRect.maxY + 3.0)
                : max(contentBottomY, captionRect.minY - 70.0)
            let probeYMax: CGFloat = (targetKind == .figure)
                ? min(contentTopY, captionRect.maxY + 210.0)
                : (captionRect.minY - 1.0)

            let checkZoneMinY = (targetKind == .table) ? max(contentBottomY, captionRect.minY - 120.0) : min(captionRect.minY, probeYMin)
            let checkZoneMaxY = (targetKind == .table) ? (captionRect.minY - 2.0) : max(captionRect.maxY, probeYMax)

            let oppositeColHasParagraphOrCaption: Bool = {
                let oppProseCount = figureSafeProseBarriers.filter { line in
                    guard line.rect.maxY > checkZoneMinY + 4.0 && line.rect.minY < checkZoneMaxY - 4.0 else { return false }
                    return captionInLeftCol ? (line.rect.minX >= pageBounds.midX - 8.0) : (line.rect.maxX <= pageBounds.midX + 8.0)
                }.count
                if oppProseCount >= 2 { return true }
                return otherCaptionBlocks.contains { blk in
                    guard blk.rect.maxY > checkZoneMinY + 4.0 && blk.rect.minY < checkZoneMaxY - 4.0 else { return false }
                    return captionInLeftCol ? (blk.rect.minX >= pageBounds.midX - 8.0) : (blk.rect.maxX <= pageBounds.midX + 8.0)
                }
            }()

            let tableTopRuleBridgesCenter: Bool = {
                guard targetKind == .table else { return false }
                let midCol = pixelWidth / 2
                let halfSpan = max(16, Int((75.0 / (pageBounds.width / CGFloat(pixelWidth))).rounded()))
                let cA = max(0, midCol - halfSpan)
                let cB = min(pixelWidth - 1, midCol + halfSpan)
                guard cB > cA + 20 else { return false }
                let rTop = max(0, min(pixelHeight - 1, pdfYToRow(captionRect.minY + 1.5)))
                let rBot = max(rTop, min(pixelHeight - 1, pdfYToRow(max(contentBottomY, captionRect.minY - 72.0))))
                for r in rTop...rBot {
                    let base = r * pixelWidth
                    var darkInBand = 0
                    var unbrokenAcrossMid = true
                    for c in (midCol - min(18, halfSpan))...(midCol + min(18, halfSpan)) {
                        if grayscalePixels[base + c] >= 251 {
                            unbrokenAcrossMid = false
                            break
                        }
                    }
                    guard unbrokenAcrossMid else { continue }
                    for c in cA...cB where grayscalePixels[base + c] < 250 {
                        darkInBand += 1
                    }
                    if Double(darkInBand) >= Double(cB - cA + 1) * 0.88 {
                        // Verify thin rule (white above & below within 3px) rather than a dark photo
                        let rAbove = max(0, r - 3), rBelow = min(pixelHeight - 1, r + 3)
                        let whiteAbove = grayscalePixels[rAbove * pixelWidth + midCol] >= 250
                        let whiteBelow = grayscalePixels[rBelow * pixelWidth + midCol] >= 250
                        if whiteAbove || whiteBelow {
                            return true
                        }
                    }
                }
                return false
            }()

                        let tableTextBridgesCenter: Bool = {
                guard targetKind == .table else { return false }
                let yScanBot = max(contentBottomY, captionRect.minY - 190.0)
                let bridgingLines = lines.filter { line in
                    !line.isHeaderOrFooter
                        && line.rect.maxY <= captionRect.minY + 1.0
                        && line.rect.minY >= yScanBot
                        && line.rect.minX < pageBounds.midX - 24.0
                        && line.rect.maxX > pageBounds.midX + 36.0
                }
                return !bridgingLines.isEmpty
            }()

            if tableTopRuleBridgesCenter || tableTextBridgesCenter {
                isFullWidth = true
            } else if let gx = hasBlankCenterStrip(
                yMin: probeYMin,
                yMax: probeYMax,
                pageBounds: pageBounds,
                grayscalePixels: grayscalePixels,
                pixelWidth: pixelWidth,
                pixelHeight: pixelHeight,
                inkThreshold: 251
            ) {
                detectedGutterX = gx
                // Even if a 2x2 subpanel grid (A, B / C, D) has a vertical white gap between left and right subpanels,
                // if the opposite half has graphic ink and NO rival caption or body-prose paragraph, it is ONE full-width figure!
                if (targetKind == .figure || targetKind == .table) && !oppositeColHasParagraphOrCaption {
                    let rTop = pdfYToRow(probeYMax)
                    let rBot = pdfYToRow(probeYMin)
                    let cFrom = captionInLeftCol ? min(pixelWidth - 1, pdfXToCol(gx + 6.0)) : 0
                    let cTo = captionInLeftCol ? (pixelWidth - 1) : max(0, pdfXToCol(gx - 6.0))
                    var oppInk = 0
                    if rBot >= rTop && cTo >= cFrom {
                        for r in rTop...rBot {
                            let base = r * pixelWidth
                            for c in cFrom...cTo where grayscalePixels[base + c] < inkThreshold {
                                oppInk += 1
                            }
                        }
                    }
                    let oppHasOwnCaption = otherCaptionBlocks.contains {
                        (captionInLeftCol ? ($0.rect.minX >= pageBounds.midX - 10.0) : ($0.rect.maxX <= pageBounds.midX + 10.0))
                            && $0.rect.maxY <= checkZoneMaxY + 15.0 && $0.rect.minY >= checkZoneMinY - 15.0
                    }
                    if oppInk >= 75 && !oppHasOwnCaption {
                        isFullWidth = true
                    }
                }
            } else if !oppositeColHasParagraphOrCaption {
                isFullWidth = true
            }
        }

        let splitX = detectedGutterX ?? pageBounds.midX
        let colMin: Int
        let colMax: Int
        let horizMinX: CGFloat
        let horizMaxX: CGFloat
        if isFullWidth {
            let sideMarginPx = max(0, Int((14.0 / (pageBounds.width / CGFloat(pixelWidth))).rounded()))
            colMin = min(pixelWidth / 10, sideMarginPx)
            colMax = max(colMin + 1, pixelWidth - 1 - min(pixelWidth / 10, sideMarginPx))
            horizMinX = pageBounds.minX + 14.0
            horizMaxX = pageBounds.maxX - 14.0
        } else if captionRect.midX < pageBounds.midX {
            let edgePx = max(0, Int((14.0 / (pageBounds.width / CGFloat(pixelWidth))).rounded()))
            colMin = min(pixelWidth / 12, edgePx)
            colMax = max(colMin + 1, pdfXToCol(splitX - 1.5))
            horizMinX = pageBounds.minX + 14.0
            horizMaxX = splitX - 1.5
        } else {
            let edgePx = max(0, Int((14.0 / (pageBounds.width / CGFloat(pixelWidth))).rounded()))
            colMin = min(pixelWidth - 2, pdfXToCol(splitX + 1.5))
            colMax = max(colMin + 1, pixelWidth - 1 - min(pixelWidth / 12, edgePx))
            horizMinX = splitX + 1.5
            horizMaxX = pageBounds.maxX - 14.0
        }

        func overlapsSpan(_ r: CGRect, minOverlap: CGFloat = 20.0) -> Bool {
            min(r.maxX, horizMaxX) - max(r.minX, horizMinX) >= minOverlap
        }

        var otherFloatRects: [CGRect] = otherCaptionBlocks.map(\.rect).filter { overlapsSpan($0) }
        for blk in otherCaptionBlocks where blk.kind == .table && overlapsSpan(blk.rect) {
            let nextCapBelow = otherCaptionBlocks
                .filter { overlapsSpan($0.rect) && $0.rect.maxY < blk.rect.minY - 4.0 }
                .map(\.rect.maxY)
                .max() ?? contentBottomY
            let hardBot = blk.rect.minY > captionRect.maxY
                ? max(captionRect.maxY + 6.0, nextCapBelow)
                : nextCapBelow
            let blkFull = blk.rect.minX < pageBounds.midX - 20.0 && blk.rect.maxX > pageBounds.midX + 20.0
            let blkLeft = blk.rect.midX < pageBounds.midX
            let blkHMinX: CGFloat = blkFull ? (pageBounds.minX + 14.0) : (blkLeft ? (pageBounds.minX + 14.0) : (splitX + 1.5))
            let blkHMaxX: CGFloat = blkFull ? (pageBounds.maxX - 14.0) : (blkLeft ? (splitX - 1.5) : (pageBounds.maxX - 14.0))
            let blkCMin = pdfXToCol(blkHMinX)
            let blkCMax = max(blkCMin + 8, pdfXToCol(blkHMaxX))
            let tabBotY = estimateTableBottomY(
                captionRect: blk.rect,
                colMin: blkCMin,
                colMax: blkCMax,
                horizMinX: blkHMinX,
                horizMaxX: blkHMaxX,
                hardBottomY: hardBot,
                allLines: lines,
                proseBarriers: rawProseBarriers,
                pageBounds: pageBounds,
                grayscalePixels: grayscalePixels,
                pixelWidth: pixelWidth,
                pixelHeight: pixelHeight
            )
            let fullTableRect = CGRect(
                x: blk.rect.minX,
                y: min(blk.rect.minY, tabBotY),
                width: blk.rect.width,
                height: max(4.0, blk.rect.maxY - min(blk.rect.minY, tabBotY))
            )
            otherFloatRects.append(fullTableRect)
        }

        let activeProseForBarriers = (targetKind == .figure) ? figureSafeProseBarriers : rawProseBarriers
        let overlappingProseRects = activeProseForBarriers.map(\.rect).filter { overlapsSpan($0) }
        let allBarrierRects = overlappingProseRects + otherFloatRects

        let upperBarrierY: CGFloat = {
            let above = allBarrierRects.filter { $0.minY >= captionRect.maxY + 3.0 }
            if let nearest = above.min(by: { $0.minY < $1.minY }) {
                return min(contentTopY, nearest.minY - 3.0)
            }
            return contentTopY
        }()

        func inkCount(yMin: CGFloat, yMax: CGFloat) -> Int {
            guard yMax > yMin + 4 else { return 0 }
            let rTop = pdfYToRow(yMax)
            let rBot = pdfYToRow(yMin)
            guard rBot >= rTop else { return 0 }
            var total = 0
            for r in rTop...rBot {
                let base = r * pixelWidth
                for c in colMin...colMax {
                    if grayscalePixels[base + c] < inkThreshold { total += 1 }
                }
            }
            return total
        }

        let finalYMax: CGFloat
        let finalYMin: CGFloat
        var hardClampMaxY: CGFloat? = nil
        var hardClampMinY: CGFloat? = nil

        if targetKind == .figure {
            let lowerBarrierY: CGFloat = {
                let below = allBarrierRects.filter { $0.maxY <= captionRect.minY - 3.0 }
                if let nearest = below.max(by: { $0.maxY < $1.maxY }) {
                    return max(contentBottomY, nearest.maxY + 3.0)
                }
                return contentBottomY
            }()
            let aboveInk = inkCount(yMin: captionRect.maxY + 3.5, yMax: upperBarrierY)
            let belowInk = inkCount(yMin: lowerBarrierY, yMax: captionRect.minY - 3.5)
            guard max(aboveInk, belowInk) >= 12 else { return nil }
            if aboveInk >= 45 || aboveInk >= belowInk / 2 {
                finalYMax = upperBarrierY
                finalYMin = max(pageBounds.minY + 4.0, captionRect.minY - 3.5)
                hardClampMaxY = upperBarrierY + 1.5
                hardClampMinY = max(lowerBarrierY, captionRect.minY - 12.5)
            } else {
                finalYMax = min(pageBounds.maxY - 4.0, captionRect.maxY + 3.5)
                finalYMin = lowerBarrierY
                hardClampMaxY = min(upperBarrierY, captionRect.maxY + 12.5)
                hardClampMinY = lowerBarrierY - 1.5
            }
        } else {
            let sectionRects = lines.filter {
                isSectionHeading($0, margins: margins, pageBounds: pageBounds)
                    && !isShadedOrTabularLine($0.rect, pageBounds: pageBounds, grayscalePixels: grayscalePixels, pixelWidth: pixelWidth, pixelHeight: pixelHeight)
                    && overlapsSpan($0.rect)
            }.map(\.rect)
            let hardStopRects = otherFloatRects + sectionRects
            let hardBottomY: CGFloat = {
                let below = hardStopRects.filter { $0.maxY <= captionRect.minY - 8.0 }
                if let nearest = below.max(by: { $0.maxY < $1.maxY }) {
                    return max(contentBottomY, nearest.maxY + 3.5)
                }
                return contentBottomY
            }()

            let estimatedBotY = estimateTableBottomY(
                captionRect: captionRect,
                colMin: colMin,
                colMax: colMax,
                horizMinX: horizMinX,
                horizMaxX: horizMaxX,
                hardBottomY: hardBottomY,
                allLines: lines,
                proseBarriers: rawProseBarriers,
                pageBounds: pageBounds,
                grayscalePixels: grayscalePixels,
                pixelWidth: pixelWidth,
                pixelHeight: pixelHeight
            )

            let belowInk = inkCount(yMin: estimatedBotY, yMax: captionRect.minY - 3.0)
            let aboveInk = inkCount(yMin: captionRect.maxY + 3.0, yMax: upperBarrierY)
            if belowInk >= 30 || belowInk >= aboveInk / 2 {
                finalYMax = min(pageBounds.maxY - 4.0, captionRect.maxY + 3.5)
                finalYMin = estimatedBotY
                hardClampMaxY = min(upperBarrierY, captionRect.maxY + 12.5)
                hardClampMinY = max(hardBottomY, estimatedBotY - 8.5)
            } else {
                finalYMax = upperBarrierY
                finalYMin = max(pageBounds.minY + 4.0, captionRect.minY - 3.5)
                hardClampMaxY = upperBarrierY + 1.5
                hardClampMinY = max(hardBottomY, captionRect.minY - 12.5)
            }
        }

        let segTop = max(0, min(pixelHeight - 1, pdfYToRow(finalYMax)))
        let segBot = max(segTop, min(pixelHeight - 1, pdfYToRow(finalYMin)))

        return trimAndBuildCrop(
            pageBounds: pageBounds,
            grayscalePixels: grayscalePixels,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            colMin: colMin,
            colMax: colMax,
            segTop: segTop,
            segBot: segBot,
            anchorPDFY: captionRect.midY,
            targetKind: targetKind,
            displayLabel: displayLabel,
            paddingPts: 12.0,
            clampMinX: isFullWidth ? nil : max(pageBounds.minX, horizMinX - 10.0),
            clampMaxX: isFullWidth ? nil : min(pageBounds.maxX, horizMaxX + 3.0),
            clampMinY: hardClampMinY,
            clampMaxY: hardClampMaxY
        )
    }

    // MARK: - Complete Multi-Line Displayed Equation Isolation

    private static func isLikelyBibliographicReferenceTarget(
        eqNumber: String?,
        destPoint: CGPoint?,
        lines: [PageTextLine],
        pageBounds: CGRect
    ) -> Bool {
        guard let num = eqNumber, !num.isEmpty else { return false }
        let hasEqTag = lines.contains { line in
            !line.isHeaderOrFooter && isEquationTagLine(line.text, matchingNumber: num, rect: line.rect, pageBounds: pageBounds)
        }
        if hasEqTag { return false }
        let hasRefHeading = lines.contains { line in
            line.text.range(of: #"^(?:\d+\.?\s*)?(?:References|Bibliography|Literature\s+Cited)$"#, options: [.regularExpression, .caseInsensitive]) != nil
        }
        if hasRefHeading { return true }
        let escaped = NSRegularExpression.escapedPattern(for: num)
        let refStartPat = #"^\s*(?:\["# + escaped + #"\]|\("# + escaped + #"\)|"# + escaped + #"\.)\s+[A-Z]"#
        return lines.contains { $0.text.range(of: refStartPat, options: .regularExpression) != nil }
    }

    private static func isEquationTagLine(
        _ text: String,
        matchingNumber eqNumber: String?,
        rect: CGRect,
        pageBounds: CGRect
    ) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let nearLeftColRight = rect.maxX >= pageBounds.midX - 58.0 && rect.maxX <= pageBounds.midX + 18.0
        let nearPageRight = rect.maxX >= pageBounds.maxX - 96.0
        guard nearLeftColRight || nearPageRight else { return false }

        if let lastChar = trimmed.last, lastChar == "." || lastChar == "," || lastChar == ";" || lastChar == ":" {
            return false
        }

        let numPattern: String
        if let num = eqNumber, !num.isEmpty {
            numPattern = NSRegularExpression.escapedPattern(for: num)
        } else {
            numPattern = #"[A-Z]?\d+(?:\.\d+)?[a-z]?"#
        }
        let pat = #"(?:^|[\s\]\)\}\|√/+\-−=0-9.,])[\(\[ð]\s*("# + numPattern + #")\s*[\)\]Þ]\s*$"#
        guard let regex = try? NSRegularExpression(pattern: pat),
              let m = regex.firstMatch(in: trimmed, range: NSRange(location: 0, length: (trimmed as NSString).length)) else {
            return false
        }
        let captured = (trimmed as NSString).substring(with: m.range(at: 1))
        if captured.range(of: #"^(?:19|20)\d{2}[a-z]?$"#, options: .regularExpression) != nil {
            return false
        }

        if trimmed.count <= 10 { return true }
        let hasMathCue = trimmed.contains("=") || trimmed.contains("−") || trimmed.contains("+")
            || trimmed.contains("√") || trimmed.contains("]") || trimmed.contains("∑")
            || trimmed.contains("∫") || trimmed.contains("·") || trimmed.contains("⋅")
            || (trimmed.contains("ð") && trimmed.contains("Þ"))
        if hasMathCue { return true }
        let colLeft = rect.maxX <= pageBounds.midX + 18.0 ? (pageBounds.minX + 38.0) : (pageBounds.midX + 8.0)
        return rect.minX >= colLeft + 14.0 || rect.width < pageBounds.width * 0.34
    }

    private static func computeEquationCropUsingLayout(
        forPage page: PDFPage,
        pageBounds: CGRect,
        displayLabel: String?,
        eqNumber: String?,
        destPoint: CGPoint?,
        lines: [PageTextLine],
        grayscalePixels: [UInt8],
        pixelWidth: Int,
        pixelHeight: Int
    ) -> HoverPeekCropResult? {
        let inkThreshold: UInt8 = 238
        func pdfXToCol(_ x: CGFloat) -> Int {
            let norm = (x - pageBounds.minX) / pageBounds.width
            return max(0, min(pixelWidth - 1, Int((norm * CGFloat(pixelWidth)).rounded(.down))))
        }
        func pdfYToRow(_ y: CGFloat) -> Int {
            let norm = (pageBounds.maxY - y) / pageBounds.height
            return max(0, min(pixelHeight - 1, Int((norm * CGFloat(pixelHeight)).rounded(.down))))
        }
        func rowToPDFY(_ r: Int) -> CGFloat {
            pageBounds.maxY - (CGFloat(r) / CGFloat(pixelHeight)) * pageBounds.height
        }

        var anchorLine: PageTextLine? = nil
        var exactTagRect: CGRect? = nil

        if let num = eqNumber, !num.isEmpty {
            let candidates = lines.filter { line in
                !line.isHeaderOrFooter && isEquationTagLine(line.text, matchingNumber: num, rect: line.rect, pageBounds: pageBounds)
            }
            if !candidates.isEmpty {
                if let dp = destPoint {
                    anchorLine = candidates.min(by: { abs($0.rect.midY - dp.y) < abs($1.rect.midY - dp.y) })
                } else {
                    anchorLine = candidates.first
                }
            }

            if let doc = page.document {
                for token in ["(\(num))", "[\(num)]", "ð\(num)Þ"] {
                    let hits = doc.findString(token, withOptions: [])
                        .filter { $0.pages.contains(page) }
                        .map { $0.bounds(for: page) }
                        .filter { r in
                            let nearLeftColRight = r.maxX >= pageBounds.midX - 58.0 && r.maxX <= pageBounds.midX + 18.0
                            let nearPageRight = r.maxX >= pageBounds.maxX - 96.0
                            return (nearLeftColRight || nearPageRight) && r.width > 1 && r.height > 1
                        }
                    if !hits.isEmpty {
                        if let al = anchorLine {
                            exactTagRect = hits.min(by: { abs($0.midY - al.rect.midY) < abs($1.midY - al.rect.midY) })
                        } else if let dp = destPoint {
                            exactTagRect = hits.min(by: { abs($0.midY - dp.y) < abs($1.midY - dp.y) })
                        } else {
                            exactTagRect = hits.first
                        }
                        if exactTagRect != nil { break }
                    }
                }
            }
        }

        let anchorRect: CGRect
        let tagMidY: CGFloat
        if let al = anchorLine {
            anchorRect = exactTagRect.map { al.rect.union($0) } ?? al.rect
            tagMidY = exactTagRect?.midY ?? al.rect.midY
        } else if let tr = exactTagRect {
            anchorRect = tr
            tagMidY = tr.midY
        } else if let dp = destPoint {
            anchorRect = CGRect(x: dp.x - 10, y: dp.y - 8, width: 20, height: 16)
            tagMidY = dp.y
        } else {
            return nil
        }

        // Determine column span: right-margin tag is right-column ONLY if a continuous white center gutter exists across the equation's vertical band!
        let tagIsLeftColumnRightEdge = anchorRect.maxX <= pageBounds.midX + 18.0
        let lineSpansAcrossCenter = anchorRect.minX < pageBounds.midX - 24.0 && anchorRect.maxX > pageBounds.midX + 24.0
        let gutterNearTag = hasBlankCenterStrip(
            yMin: max(pageBounds.minY + 10.0, tagMidY - 26.0),
            yMax: min(pageBounds.maxY - 10.0, tagMidY + 38.0),
            pageBounds: pageBounds,
            grayscalePixels: grayscalePixels,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            inkThreshold: 248
        )

        let colMin: Int
        let colMax: Int
        let horizMinX: CGFloat
        let horizMaxX: CGFloat
        let outerMarginPts: CGFloat = 26.0
        let edgeMarginPx = max(0, Int((outerMarginPts / (pageBounds.width / CGFloat(pixelWidth))).rounded()))

        if tagIsLeftColumnRightEdge {
            let splitX = gutterNearTag ?? pageBounds.midX
            colMin = min(pixelWidth / 6, edgeMarginPx)
            colMax = max(colMin + 1, pdfXToCol(splitX - 1.5))
            horizMinX = pageBounds.minX + outerMarginPts
            horizMaxX = splitX - 1.5
        } else if !lineSpansAcrossCenter, let splitX = gutterNearTag, anchorRect.minX >= splitX - 12.0 {
            colMin = min(pixelWidth - 2, pdfXToCol(splitX + 1.5))
            colMax = max(colMin + 1, pixelWidth - 1 - min(pixelWidth / 6, edgeMarginPx))
            horizMinX = splitX + 1.5
            horizMaxX = pageBounds.maxX - outerMarginPts
        } else {
            let sideMarginPx = max(0, Int((18.0 / (pageBounds.width / CGFloat(pixelWidth))).rounded()))
            colMin = min(pixelWidth / 8, sideMarginPx)
            colMax = max(colMin + 1, pixelWidth - 1 - min(pixelWidth / 8, sideMarginPx))
            horizMinX = pageBounds.minX + 18.0
            horizMaxX = pageBounds.maxX - 18.0
        }

        func overlapsCol(_ r: CGRect) -> Bool {
            min(r.maxX, horizMaxX) - max(r.minX, horizMinX) >= 12.0
        }

        let tightTagExclusion = CGRect(x: anchorRect.minX, y: tagMidY - 4.0, width: anchorRect.width, height: 8.0)
        let margins = detectColumnLeftMargins(in: lines, pageBounds: pageBounds)
        let captionBlocks = findAllOtherCaptionBlocks(
            in: lines,
            excluding: tightTagExclusion,
            margins: margins,
            pageBounds: pageBounds,
            grayscalePixels: grayscalePixels,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight
        )
        let proseLines = identifyBodyTextLines(
            in: lines,
            excluding: [tightTagExclusion] + captionBlocks.map(\.rect),
            margins: margins,
            pageBounds: pageBounds,
            grayscalePixels: grayscalePixels,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight
        )

        // Strict math-safe local prose barriers (NEVER marks upper/lower wrapped lines of a multi-line equation as prose!)
        let localProse = lines.filter { line in
            guard !line.isHeaderOrFooter, overlapsCol(line.rect) else { return false }
            if abs(line.rect.midY - tagMidY) <= 6.0 { return false }
            guard abs(line.rect.midY - tagMidY) <= 135.0 else { return false }
            if isEquationTagLine(line.text, matchingNumber: nil, rect: line.rect, pageBounds: pageBounds) { return false }
            if hasDisplayedMathSignature(line.text) { return false }
            guard isNearDetectedColumnMargin(line.rect.minX, margins: margins, pageBounds: pageBounds) else { return false }

            let t = line.text.trimmingCharacters(in: .whitespaces)
            let plainWords = plainAlphabeticWordCount(t)
            let cjk = cjkCharCount(t)
            let startsProseWord = t.range(of: #"^(?:where|with|and|or|for|here|since|because|while|subject\s+to|in\s+which|such\s+that|which|from|using|by|as|then|thus|hence|therefore)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
            let endsWithSentenceColonOrPeriod = (t.hasSuffix(":") || t.hasSuffix(".") || t.hasSuffix("：") || t.hasSuffix("。"))
            let lettersCount = t.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
            return (startsProseWord && plainWords >= 2)
                || (plainWords >= 5)
                || isGenuineChineseProseText(t)
                || (endsWithSentenceColonOrPeriod && (lettersCount >= 2 || cjk >= 3) && line.rect.minY > tagMidY + 8.0)
        }

        let proseAndCaptionBarriers = (proseLines + localProse).map(\.rect).filter(overlapsCol)
            + captionBlocks.map(\.rect).filter(overlapsCol)

        let otherEqLines = lines.filter { line in
            guard !line.isHeaderOrFooter, overlapsCol(line.rect) else { return false }
            if let num = eqNumber, isEquationTagLine(line.text, matchingNumber: num, rect: line.rect, pageBounds: pageBounds),
               abs(line.rect.midY - tagMidY) < 6.0 {
                return false
            }
            guard isEquationTagLine(line.text, matchingNumber: nil, rect: line.rect, pageBounds: pageBounds) else { return false }
            return abs(line.rect.midY - tagMidY) >= 10.5
        }

        func whitespaceValleyYBetween(yHigh: CGFloat, yLow: CGFloat) -> CGFloat {
            let rHigh = max(0, min(pixelHeight - 1, pdfYToRow(yHigh) + 1))
            let rLow = max(rHigh, min(pixelHeight - 1, pdfYToRow(yLow) - 1))
            var bestRow = (rHigh + rLow) / 2
            var minInk = Int.max
            let midRow = Double(rHigh + rLow) * 0.5
            for r in rHigh...rLow {
                let base = r * pixelWidth
                var count = 0
                for c in colMin...colMax {
                    if grayscalePixels[base + c] < inkThreshold { count += 1 }
                }
                if count < minInk || (count == minInk && abs(Double(r) - midRow) < abs(Double(bestRow) - midRow)) {
                    minInk = count
                    bestRow = r
                }
            }
            return rowToPDFY(bestRow)
        }

        // Generous multi-line equation window (+128pt up for bottom-tagged 3–5 line equations like Eq. 19; -96pt down for top/center-tagged equations)
        let headerFloorY = lines.filter { $0.isHeaderOrFooter && $0.rect.minY > pageBounds.midY }.map(\.rect.minY).min() ?? (pageBounds.maxY - 8.0)
        let footerCeilY = lines.filter { $0.isHeaderOrFooter && $0.rect.maxY < pageBounds.midY }.map(\.rect.maxY).max() ?? (pageBounds.minY + 8.0)

        var upperY = min(headerFloorY - 4.0, max(anchorRect.maxY + 6.0, tagMidY + 128.0))
        if let nearestProseAbove = proseAndCaptionBarriers
            .filter({ $0.minY >= tagMidY + 4.5 })
            .min(by: { $0.minY < $1.minY }) {
            upperY = min(upperY, nearestProseAbove.minY - 1.8)
        }
        if let nearestEqAbove = otherEqLines
            .filter({ $0.rect.midY > tagMidY + 10.5 })
            .min(by: { $0.rect.midY < $1.rect.midY }) {
            // Note: in bottom-tagged multi-line equations, `nearestEqAbove`'s tag `(18)` sits at the bottom of Eq. (18),
            // right above Line 1 of Eq. (19)! Splitting in the whitespace valley right below `(18)` keeps ALL lines of Eq. (19)!
            let valleyTop = nearestEqAbove.rect.midY - 2.0
            let valleyBot = max(tagMidY + 5.0, min(nearestEqAbove.rect.minY - 2.0, anchorRect.maxY + 2.0))
            let splitY = valleyTop > valleyBot + 2.0
                ? whitespaceValleyYBetween(yHigh: valleyTop, yLow: valleyBot)
                : whitespaceValleyYBetween(yHigh: nearestEqAbove.rect.midY, yLow: tagMidY)
            upperY = min(upperY, splitY)
        }
        upperY = max(tagMidY + 6.0, upperY)

        var lowerY = max(footerCeilY + 4.0, min(anchorRect.minY - 6.0, tagMidY - 96.0))
        if let nearestProseBelow = proseAndCaptionBarriers
            .filter({ $0.maxY <= tagMidY - 4.5 })
            .max(by: { $0.maxY < $1.maxY }) {
            lowerY = max(lowerY, nearestProseBelow.maxY + 1.8)
        }
        if let nearestEqBelow = otherEqLines
            .filter({ $0.rect.midY < tagMidY - 10.5 })
            .max(by: { $0.rect.midY < $1.rect.midY }) {
            // If Eq. (20) below is ALSO a multi-line bottom-tagged equation, its Line 1 sits ABOVE `(20)` and right below `(19)`!
            // Split in the whitespace valley immediately below `anchorRect.minY` (within 22pt below Eq. (19)'s bottom-aligned tag),
            // or across `(19)..(20)` when equations are single-line.
            let probeLow = max(nearestEqBelow.rect.midY + 3.0, anchorRect.minY - 22.0)
            let valleyTop = min(tagMidY - 4.0, anchorRect.minY + 1.0)
            let splitY = valleyTop > probeLow + 2.0
                ? whitespaceValleyYBetween(yHigh: valleyTop, yLow: probeLow)
                : whitespaceValleyYBetween(yHigh: tagMidY, yLow: nearestEqBelow.rect.midY)
            lowerY = max(lowerY, splitY)
        }
        lowerY = min(tagMidY - 6.0, lowerY)

        // Strip Elsevier full-width AND half-column (>= 32% span) outer horizontal float-separator rules above/below equations
        do {
            let rStart = max(0, min(pixelHeight - 1, pdfYToRow(upperY)))
            let rEnd = max(rStart, min(pixelHeight - 1, pdfYToRow(lowerY)))
            let minSepRun = max(14, Int(Double(colMax - colMin + 1) * 0.32))
            var r = rStart
            while r <= rEnd {
                let base = r * pixelWidth
                var run = 0
                var best = 0
                for c in colMin...colMax {
                    if grayscalePixels[base + c] < 236 {
                        run += 1
                        if run > best { best = run }
                    } else {
                        run = 0
                    }
                }
                if best >= minSepRun {
                    var bot = r
                    while bot + 1 <= rEnd && (bot - r + 1) <= 4 {
                        let b2 = (bot + 1) * pixelWidth
                        var r2 = 0, best2 = 0
                        for c in colMin...colMax {
                            if grayscalePixels[b2 + c] < 236 { r2 += 1; if r2 > best2 { best2 = r2 } } else { r2 = 0 }
                        }
                        if best2 >= minSepRun { bot += 1 } else { break }
                    }
                    let yRuleBot = rowToPDFY(bot + 1)
                    let yRuleTop = rowToPDFY(r)
                    if (bot - r + 1) <= 3 && abs(yRuleBot - tagMidY) >= 10.5 {
                        if yRuleBot > tagMidY {
                            upperY = min(upperY, yRuleBot - 2.0)
                        } else {
                            lowerY = max(lowerY, yRuleTop + 2.0)
                        }
                    }
                    r = bot + 1
                } else {
                    r += 1
                }
            }
        }

        // Connected vertical ink walk from the tag band outward: bridges multi-line equation line gaps (up to 16pt)
        // while stopping cleanly before distant unrelated elements across large empty space.
        let ptsPerPxY = pageBounds.height / CGFloat(pixelHeight)
        let maxBlankGapPx = max(5, Int((16.5 / ptsPerPxY).rounded()))
        let boundTopRow = max(0, min(pixelHeight - 1, pdfYToRow(upperY)))
        let boundBotRow = max(boundTopRow, min(pixelHeight - 1, pdfYToRow(lowerY)))
        let seedTopRow = max(boundTopRow, min(boundBotRow, pdfYToRow(max(tagMidY + 4.0, anchorRect.maxY))))
        let seedBotRow = max(seedTopRow, min(boundBotRow, pdfYToRow(min(tagMidY - 4.0, anchorRect.minY))))

        func rowHasMathInk(_ r: Int) -> Bool {
            let base = r * pixelWidth
            for c in colMin...colMax where grayscalePixels[base + c] < inkThreshold {
                return true
            }
            return false
        }

        var connectedTop = seedTopRow
        var blankUp = 0
        if seedTopRow > boundTopRow {
            for r in stride(from: seedTopRow - 1, through: boundTopRow, by: -1) {
                if rowHasMathInk(r) {
                    connectedTop = r
                    blankUp = 0
                } else {
                    blankUp += 1
                    if blankUp >= maxBlankGapPx { break }
                }
            }
        }

        var connectedBot = seedBotRow
        var blankDown = 0
        if seedBotRow < boundBotRow {
            for r in (seedBotRow + 1)...boundBotRow {
                if rowHasMathInk(r) {
                    connectedBot = r
                    blankDown = 0
                } else {
                    blankDown += 1
                    if blankDown >= maxBlankGapPx { break }
                }
            }
        }

        let finalUpperY = min(upperY, rowToPDFY(max(0, connectedTop - 1)))
        let finalLowerY = max(lowerY, rowToPDFY(min(pixelHeight - 1, connectedBot + 2)))

        return trimAndBuildCrop(
            pageBounds: pageBounds,
            grayscalePixels: grayscalePixels,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            colMin: colMin,
            colMax: colMax,
            segTop: connectedTop,
            segBot: connectedBot,
            anchorPDFY: tagMidY,
            targetKind: .equation,
            displayLabel: displayLabel,
            paddingPts: 4.5,
            clampMinX: max(pageBounds.minX, horizMinX - 8.0),
            clampMaxX: min(pageBounds.maxX, horizMaxX + 8.0),
            clampMinY: finalLowerY,
            clampMaxY: finalUpperY
        )
    }

    // MARK: - Single Reference Entry Isolation

    private static func computeReferenceCropUsingLayout(
        pageBounds: CGRect,
        displayLabel: String?,
        refNumber: String,
        destPoint: CGPoint?,
        lines: [PageTextLine]
    ) -> HoverPeekCropResult? {
        let escaped = NSRegularExpression.escapedPattern(for: refNumber)
        let pattern = #"^\s*(?:\["# + escaped + #"\]|\("# + escaped + #"\)|"# + escaped + #"\.)(?:\s+|$)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }

        let matches = lines.filter { line in
            guard !line.isHeaderOrFooter else { return false }
            let ns = line.text as NSString
            return regex.firstMatch(in: line.text, range: NSRange(location: 0, length: ns.length)) != nil
        }
        guard !matches.isEmpty else { return nil }

        let startLine: PageTextLine = {
            if let dp = destPoint {
                return matches.min(by: { abs($0.rect.midY - dp.y) < abs($1.rect.midY - dp.y) })!
            }
            return matches[0]
        }()

        let isLeftCol = startLine.rect.maxX < pageBounds.midX + 18.0
        let isRightCol = startLine.rect.minX > pageBounds.midX - 18.0
        let colLines = lines.filter { line in
            guard !line.isHeaderOrFooter else { return false }
            if isLeftCol { return line.rect.maxX < pageBounds.midX + 20.0 }
            if isRightCol { return line.rect.minX > pageBounds.midX - 20.0 }
            return true
        }.sorted { $0.rect.maxY > $1.rect.maxY }

        let nextNumRegex = try? NSRegularExpression(pattern: #"^\s*(?:\[\d{1,3}\]|\(\d{1,3}\)|\d{1,3}\.)\s+"#)
        var entryRect = startLine.rect
        var curMinY = startLine.rect.minY
        let maxGap = max(6.5, startLine.rect.height * 0.95)
        for line in colLines where line.rect.maxY < startLine.rect.maxY - 1.0 {
            let gap = curMinY - line.rect.maxY
            if gap > maxGap { break }
            if gap < -startLine.rect.height { continue }
            if let r = nextNumRegex,
               r.firstMatch(in: line.text, range: NSRange(location: 0, length: (line.text as NSString).length)) != nil {
                break
            }
            entryRect = entryRect.union(line.rect)
            curMinY = min(curMinY, line.rect.minY)
            if entryRect.height > 110 { break }
        }

        let cropRect = CGRect(
            x: max(pageBounds.minX, entryRect.minX - 8.0),
            y: max(pageBounds.minY, entryRect.minY - 6.0),
            width: max(1.0, min(pageBounds.maxX, entryRect.maxX + 8.0) - max(pageBounds.minX, entryRect.minX - 8.0)),
            height: max(1.0, min(pageBounds.maxY, entryRect.maxY + 3.0) - max(pageBounds.minY, entryRect.minY - 6.0))
        ).intersection(pageBounds)

        guard cropRect.width > 10, cropRect.height > 10 else { return nil }
        let distFromTop = max(0, min(cropRect.height, cropRect.maxY - startLine.rect.midY))
        return HoverPeekCropResult(
            cropRect: cropRect,
            focusRatioFromTop: distFromTop / cropRect.height,
            targetKind: .reference,
            displayLabel: displayLabel
        )
    }

    // MARK: - Pure Pixel Content-Aware Fallback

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
            let norm = (x - pageBounds.minX) / pageBounds.width
            return max(0, min(pixelWidth - 1, Int((norm * CGFloat(pixelWidth)).rounded(.down))))
        }
        func pdfYToRow(_ y: CGFloat) -> Int {
            let norm = (pageBounds.maxY - y) / pageBounds.height
            return max(0, min(pixelHeight - 1, Int((norm * CGFloat(pixelHeight)).rounded(.down))))
        }

        let validDestX: CGFloat? = {
            guard let x = destinationPoint?.x, x.isFinite, abs(x) < 1e7 else { return nil }
            return min(max(x, pageBounds.minX), pageBounds.maxX)
        }()
        let validDestY: CGFloat? = {
            guard let y = destinationPoint?.y, y.isFinite, abs(y) < 1e7 else { return nil }
            return min(max(y, pageBounds.minY), pageBounds.maxY)
        }()

        let anchorPDFY: CGFloat = {
            if (targetKind == .figure || targetKind == .table), let cap = captionBounds { return cap.midY }
            if let y = validDestY { return y }
            if let cap = captionBounds { return cap.midY }
            return pageBounds.maxY - pageBounds.height * 0.15
        }()
        let anchorPDFX: CGFloat = {
            if (targetKind == .figure || targetKind == .table), let cap = captionBounds { return cap.midX }
            if let x = validDestX, x > pageBounds.minX + 12 { return x }
            if let cap = captionBounds { return cap.midX }
            return pageBounds.midX
        }()

        let anchorRow = pdfYToRow(anchorPDFY)
        let anchorCol = pdfXToCol(anchorPDFX)

        let bandHalfPx = max(12, Int((90.0 / ptsPerPxY).rounded()))
        let probeTop = max(0, anchorRow - (targetKind == .figure ? bandHalfPx : bandHalfPx / 2))
        let probeBot = min(pixelHeight - 1, anchorRow + bandHalfPx)

        let centerStart = Int(CGFloat(pixelWidth) * 0.44)
        let centerEnd = Int(CGFloat(pixelWidth) * 0.56)
        var bestGutterCol: Int? = nil
        var runStart = -1
        var bestRunLen = 0
        let minGutterPx = max(2, Int((6.0 / ptsPerPxX).rounded()))

        for col in centerStart...centerEnd {
            var colInk = 0
            for row in probeTop...probeBot {
                if grayscalePixels[row * pixelWidth + col] < inkThreshold {
                    colInk += 1
                    if colInk > 1 { break }
                }
            }
            if colInk <= 1 {
                if runStart < 0 { runStart = col }
                let len = col - runStart + 1
                if len > bestRunLen {
                    bestRunLen = len
                    bestGutterCol = runStart + len / 2
                }
            } else {
                runStart = -1
            }
        }

        if let cap = captionBounds, let gCol = bestGutterCol {
            let capLeftCol = pdfXToCol(cap.minX)
            let capRightCol = pdfXToCol(cap.maxX)
            if capLeftCol < gCol - 2 && capRightCol > gCol + 2 {
                bestGutterCol = nil
            }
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
            for col in colMin...colMax {
                if grayscalePixels[base + col] < inkThreshold { count += 1 }
            }
            rowInk[row] = count
        }

        func nearestInkRow(from startRow: Int, preferDown: Bool, maxSearch: Int) -> Int {
            if rowInk[startRow] >= 2 { return startRow }
            for step in 1...maxSearch {
                if preferDown {
                    if startRow + step < pixelHeight, rowInk[startRow + step] >= 2 { return startRow + step }
                    if startRow - step >= 0, rowInk[startRow - step] >= 2 { return startRow - step }
                } else {
                    if startRow - step >= 0, rowInk[startRow - step] >= 2 { return startRow - step }
                    if startRow + step < pixelHeight, rowInk[startRow + step] >= 2 { return startRow + step }
                }
            }
            return startRow
        }

        func expandVertical(seed: Int, gapPx: Int, maxUpPx: Int, maxDownPx: Int) -> (top: Int, bottom: Int) {
            var top = seed
            var blankRun = 0
            var r = seed - 1
            let minRow = max(0, seed - maxUpPx)
            while r >= minRow {
                if rowInk[r] >= 2 {
                    top = r
                    blankRun = 0
                } else {
                    blankRun += 1
                    if blankRun >= gapPx { break }
                }
                r -= 1
            }

            var bottom = seed
            blankRun = 0
            r = seed + 1
            let maxRow = min(pixelHeight - 1, seed + maxDownPx)
            while r <= maxRow {
                if rowInk[r] >= 2 {
                    bottom = r
                    blankRun = 0
                } else {
                    blankRun += 1
                    if blankRun >= gapPx { break }
                }
                r += 1
            }
            return (top, bottom)
        }

        let seedRow = nearestInkRow(
            from: anchorRow,
            preferDown: targetKind != .figure || captionBounds == nil,
            maxSearch: max(8, Int((36.0 / ptsPerPxY).rounded()))
        )

        var segTop: Int
        var segBot: Int

        switch targetKind {
        case .figure:
            let gapPx = max(4, Int((18.0 / ptsPerPxY).rounded()))
            let maxSpanPx = Int((pageBounds.height * 0.85 / ptsPerPxY).rounded())
            let expanded = expandVertical(seed: seedRow, gapPx: gapPx, maxUpPx: maxSpanPx, maxDownPx: maxSpanPx)
            segTop = expanded.top
            segBot = expanded.bottom
            if let cap = captionBounds {
                let capTop = pdfYToRow(cap.maxY)
                let capBot = pdfYToRow(cap.minY)
                segTop = min(segTop, capTop)
                segBot = max(capBot, min(segBot, capBot + max(2, Int((6.0 / ptsPerPxY).rounded()))))
            }

        case .table:
            let gapPx = max(5, Int((18.0 / ptsPerPxY).rounded()))
            let maxSpanPx = Int((pageBounds.height * 0.85 / ptsPerPxY).rounded())
            let expanded = expandVertical(seed: seedRow, gapPx: gapPx, maxUpPx: maxSpanPx, maxDownPx: maxSpanPx)
            segTop = expanded.top
            segBot = expanded.bottom
            if let cap = captionBounds {
                segTop = min(segTop, pdfYToRow(cap.maxY))
            }

        case .equation:
            let gapPx = max(4, Int((14.0 / ptsPerPxY).rounded()))
            let maxHalfPx = max(20, Int((115.0 / ptsPerPxY).rounded()))
            let expanded = expandVertical(seed: seedRow, gapPx: gapPx, maxUpPx: maxHalfPx, maxDownPx: maxHalfPx)
            segTop = expanded.top
            segBot = expanded.bottom

        case .reference:
            let gapPx = max(2, Int((5.5 / ptsPerPxY).rounded()))
            let maxUpPx = max(4, Int((14.0 / ptsPerPxY).rounded()))
            let maxDownPx = max(16, Int((88.0 / ptsPerPxY).rounded()))
            let expanded = expandVertical(seed: seedRow, gapPx: gapPx, maxUpPx: maxUpPx, maxDownPx: maxDownPx)
            segTop = expanded.top
            segBot = expanded.bottom

        case .generic:
            let upPx = max(8, Int((42.0 / ptsPerPxY).rounded()))
            let downPx = max(24, Int((145.0 / ptsPerPxY).rounded()))
            segTop = max(0, seedRow - upPx)
            segBot = min(pixelHeight - 1, seedRow + downPx)
        }

        if let trimmed = trimAndBuildCrop(
            pageBounds: pageBounds,
            grayscalePixels: grayscalePixels,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            colMin: colMin,
            colMax: colMax,
            segTop: segTop,
            segBot: segBot,
            anchorPDFY: anchorPDFY,
            targetKind: targetKind,
            displayLabel: displayLabel,
            paddingPts: 4.5
        ) {
            return trimmed
        }

        let fallback = computeCrop(pageBounds: pageBounds, destinationPoint: destinationPoint)
        return HoverPeekCropResult(
            cropRect: fallback.cropRect,
            focusRatioFromTop: fallback.focusRatioFromTop,
            targetKind: targetKind,
            displayLabel: displayLabel
        )
    }

    private static func trimAndBuildCrop(
        pageBounds: CGRect,
        grayscalePixels: [UInt8],
        pixelWidth: Int,
        pixelHeight: Int,
        colMin: Int,
        colMax: Int,
        segTop: Int,
        segBot: Int,
        anchorPDFY: CGFloat,
        targetKind: HoverPeekTargetKind,
        displayLabel: String?,
        paddingPts: CGFloat,
        clampMinX: CGFloat? = nil,
        clampMaxX: CGFloat? = nil,
        clampMinY: CGFloat? = nil,
        clampMaxY: CGFloat? = nil
    ) -> HoverPeekCropResult? {
        let inkThreshold: UInt8 = 238
        let ptsPerPxX = pageBounds.width / CGFloat(pixelWidth)

        var effColMin = colMin
        var effColMax = colMax
        let outerEdgeCheckPx = max(4, Int((32.0 / ptsPerPxX).rounded()))
        let inwardSearchPx = max(12, Int((60.0 / ptsPerPxX).rounded()))
        let maxStripWidthPx = max(3, Int((18.0 / ptsPerPxX).rounded()))
        let minAlleyPx = max(3, Int((6.0 / ptsPerPxX).rounded(.down)))

        func colHasInk(_ c: Int) -> Bool {
            for r in segTop...segBot {
                if grayscalePixels[r * pixelWidth + c] < inkThreshold { return true }
            }
            return false
        }

        if pixelWidth - 1 - effColMax <= outerEdgeCheckPx && effColMax - effColMin > inwardSearchPx * 2 {
            let zoneLeft = max(effColMin + 16, pixelWidth - 1 - inwardSearchPx)
            var outerInkWidth = 0
            var seenOuterInk = false
            var alleyLen = 0
            for c in stride(from: pixelWidth - 1, through: zoneLeft, by: -1) {
                if colHasInk(c) {
                    if alleyLen == 0 {
                        seenOuterInk = true
                        outerInkWidth += 1
                        if outerInkWidth > maxStripWidthPx { break }
                    } else if seenOuterInk && alleyLen >= minAlleyPx {
                        effColMax = min(effColMax, c)
                        break
                    } else {
                        break
                    }
                } else if seenOuterInk {
                    alleyLen += 1
                }
            }
        }

        if effColMin <= outerEdgeCheckPx && effColMax - effColMin > inwardSearchPx * 2 {
            let zoneRight = min(effColMax - 16, inwardSearchPx)
            var outerInkWidth = 0
            var seenOuterInk = false
            var alleyLen = 0
            for c in 0...zoneRight {
                if colHasInk(c) {
                    if alleyLen == 0 {
                        seenOuterInk = true
                        outerInkWidth += 1
                        if outerInkWidth > maxStripWidthPx { break }
                    } else if seenOuterInk && alleyLen >= minAlleyPx {
                        effColMin = max(effColMin, c)
                        break
                    } else {
                        break
                    }
                } else if seenOuterInk {
                    alleyLen += 1
                }
            }
        }

        var tightTop = segBot
        var tightBot = segTop
        var tightLeft = effColMax
        var tightRight = effColMin
        var foundInk = false

        for row in segTop...segBot {
            let base = row * pixelWidth
            for col in effColMin...effColMax {
                if grayscalePixels[base + col] < inkThreshold {
                    foundInk = true
                    if row < tightTop { tightTop = row }
                    if row > tightBot { tightBot = row }
                    if col < tightLeft { tightLeft = col }
                    if col > tightRight { tightRight = col }
                }
            }
        }

        guard foundInk, tightRight > tightLeft, tightBot > tightTop else { return nil }

        let rawMinX = pageBounds.minX + (CGFloat(tightLeft) / CGFloat(pixelWidth)) * pageBounds.width - paddingPts
        let rawMaxX = pageBounds.minX + (CGFloat(tightRight + 1) / CGFloat(pixelWidth)) * pageBounds.width + paddingPts
        let rawMaxY = pageBounds.maxY - (CGFloat(tightTop) / CGFloat(pixelHeight)) * pageBounds.height + paddingPts
        let rawMinY = pageBounds.maxY - (CGFloat(tightBot + 1) / CGFloat(pixelHeight)) * pageBounds.height - paddingPts

        let peeledLeftMinX = effColMin > colMin
            ? (pageBounds.minX + (CGFloat(effColMin) / CGFloat(pixelWidth)) * pageBounds.width - 2.0)
            : pageBounds.minX
        let peeledRightMaxX = effColMax < colMax
            ? (pageBounds.minX + (CGFloat(effColMax + 1) / CGFloat(pixelWidth)) * pageBounds.width + 2.0)
            : pageBounds.maxX

        let minXBound = max(peeledLeftMinX, clampMinX.map { max(pageBounds.minX, $0) } ?? pageBounds.minX)
        let maxXBound = min(peeledRightMaxX, clampMaxX.map { min(pageBounds.maxX, $0) } ?? pageBounds.maxX)
        let minYBound = clampMinY.map { max(pageBounds.minY, $0) } ?? pageBounds.minY
        let maxYBound = clampMaxY.map { min(pageBounds.maxY, $0) } ?? pageBounds.maxY

        let clampedMinX = max(minXBound, rawMinX)
        let clampedMaxX = max(clampedMinX + 2.0, min(maxXBound, rawMaxX))
        let clampedMinY = max(minYBound, rawMinY)
        let clampedMaxY = max(clampedMinY + 2.0, min(maxYBound, rawMaxY))

        var finalW = max(1.0, clampedMaxX - clampedMinX)
        var finalH = max(1.0, clampedMaxY - clampedMinY)
        let minW = min(maxXBound - minXBound, 110.0)
        let minH = min(maxYBound - minYBound, targetKind == .equation ? 18.0 : 38.0)
        var finalMinX = clampedMinX
        var finalMinY = clampedMinY

        if finalW < minW && minW > 1 {
            let delta = (minW - finalW) * 0.5
            finalMinX = min(max(minXBound, finalMinX - delta), maxXBound - minW)
            finalW = minW
        }
        if finalH < minH && minH > 1 {
            let delta = (minH - finalH) * 0.5
            finalMinY = min(max(minYBound, finalMinY - delta), maxYBound - minH)
            finalH = minH
        }

        let cropRect = CGRect(x: finalMinX, y: finalMinY, width: finalW, height: finalH)
        let distFromTop = max(0, min(finalH, cropRect.maxY - anchorPDFY))
        let focusRatio = finalH > 0 ? distFromTop / finalH : 0.25

        return HoverPeekCropResult(
            cropRect: cropRect,
            focusRatioFromTop: focusRatio,
            targetKind: targetKind,
            displayLabel: displayLabel
        )
    }
}
