import Foundation
import PDFKit

public enum AcademicAssetKind: String, Sendable, CaseIterable, Identifiable {
    case figure, table, equation
    public var id: String { rawValue }
}

public struct AcademicAssetEntry: Sendable, Identifiable, Equatable {
    public let id: String
    public let kind: AcademicAssetKind
    public let label: String
    public let caption: String
    public let pageIndex: Int
    public let searchToken: String

    public init(id: String, kind: AcademicAssetKind, label: String, caption: String, pageIndex: Int, searchToken: String) {
        self.id = id
        self.kind = kind
        self.label = label
        self.caption = caption
        self.pageIndex = pageIndex
        self.searchToken = searchToken
    }
}

public struct AcronymEntry: Sendable, Identifiable, Equatable {
    public let id: String
    public let acronym: String
    public let expansion: String
    public let contextSentence: String
    public let pageIndex: Int

    public init(id: String, acronym: String, expansion: String, contextSentence: String, pageIndex: Int) {
        self.id = id
        self.acronym = acronym
        self.expansion = expansion
        self.contextSentence = contextSentence
        self.pageIndex = pageIndex
    }
}

public struct CitationOccurrence: Sendable, Identifiable, Equatable {
    public let id: String
    public let pageIndex: Int
    public let snippet: String
    public let matchedToken: String

    public init(id: String, pageIndex: Int, snippet: String, matchedToken: String) {
        self.id = id
        self.pageIndex = pageIndex
        self.snippet = snippet
        self.matchedToken = matchedToken
    }
}

public struct ReferenceBacklinkEntry: Sendable, Identifiable, Equatable {
    public let id: String
    public let refNumber: Int?
    public let label: String
    public let referenceText: String
    public let referencePageIndex: Int
    public let citations: [CitationOccurrence]

    public init(id: String, refNumber: Int?, label: String, referenceText: String, referencePageIndex: Int, citations: [CitationOccurrence]) {
        self.id = id
        self.refNumber = refNumber
        self.label = label
        self.referenceText = referenceText
        self.referencePageIndex = referencePageIndex
        self.citations = citations
    }
}

public struct ResearchDocumentIndex: Sendable, Equatable {
    public let assets: [AcademicAssetEntry]
    public let acronyms: [AcronymEntry]
    public let references: [ReferenceBacklinkEntry]
    public let scannedPageCount: Int
    public let elapsedMs: Double

    public static let empty = ResearchDocumentIndex(assets: [], acronyms: [], references: [], scannedPageCount: 0, elapsedMs: 0)

    public init(assets: [AcademicAssetEntry], acronyms: [AcronymEntry], references: [ReferenceBacklinkEntry], scannedPageCount: Int, elapsedMs: Double) {
        self.assets = assets
        self.acronyms = acronyms
        self.references = references
        self.scannedPageCount = scannedPageCount
        self.elapsedMs = elapsedMs
    }
}

/// Zero-backtracking UTF-16 single-pass academic PDF indexer sharing `AcademicLayoutGrammar` (SSOT).
public enum ResearchDocumentIndexer {
    private static let inlineEquationRegex = try! NSRegularExpression(
        pattern: #"(?i)(?:\b(?:equations?|eqs?\.?)|公式|式)[ \t]*\(?([A-Z]?\d+(?:\.\d+)?[a-z]?)\)?"#
    )
    private static let authorYearInnerRegex = try! NSRegularExpression(
        pattern: #"^([A-Z][A-Za-z\-]{2,24})(?:[ \t]+(?:et[ \t]+al\.|&[ \t]+[A-Z][A-Za-z\-]{2,20}|and[ \t]+[A-Z][A-Za-z\-]{2,20}))?,[ \t]*((?:19|20)\d{2}[a-z]?)$"#
    )
    private static let captionPrefixStripRegex = try! NSRegularExpression(
        pattern: #"(?i)^(?:[•▪\-\*\s])*(?:extended\s+data\s+|supplementary\s+)?(?:figures?|figs?\.?|schemes?|tables?|tabs?\.?|附图|图|附表|表)[ \t]*(?:[A-Za-z]?(?:\.\d+|\d+(?:\.\d+)?)|[IVX]{1,4}\b)[ \t]*[\|:\.\-—–：]?[ \t]*"#
    )
    private static let yearRegex = try! NSRegularExpression(pattern: #"\b((?:19|20)\d{2}[a-z]?)\b"#)

    private static let acronymStopWords: Set<String> = [
        "PDF", "URL", "HTTP", "HTTPS", "USA", "UK", "EU", "DOI", "ISSN", "ISBN",
        "FIG", "TAB", "EQ", "NO", "VS", "IE", "EG", "ET", "AL", "INC", "LTD",
        "CO", "VOL", "PP", "ED", "EDS", "MAX", "MIN", "AVG", "SD", "SE", "CI",
        "JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"
    ]
    private static let mathHintUnits: Set<UInt16> = [61, 43, 0x2212, 0x2211, 0x220F, 0x222B, 0x2202, 0x2207, 0x221A, 0x00B1, 0x00D7, 0x00F7, 0x2264, 0x2265, 0x2260, 0x2248, 0x221D]

    public static func extractPageTexts(from document: PDFDocument) -> [String] {
        (0..<document.pageCount).map { document.page(at: $0)?.string ?? "" }
    }

    @inline(__always)
    public static func isASCIIWordUnit(_ u: UInt16) -> Bool {
        (u >= 48 && u <= 57) || (u >= 65 && u <= 90) || (u >= 97 && u <= 122) || u == 95
    }

    public static func matchesExactBoundaries(
        leadingText: String,
        leadingRange: NSRange,
        trailingText: String,
        trailingRange: NSRange,
        query: String
    ) -> Bool {
        guard let firstUnit = query.utf16.first, let lastUnit = query.utf16.last else { return false }
        let nsLead = leadingText as NSString
        if isASCIIWordUnit(firstUnit), leadingRange.location != NSNotFound, leadingRange.location > 0, leadingRange.location <= nsLead.length,
           isASCIIWordUnit(nsLead.character(at: leadingRange.location - 1)) { return false }
        let nsTrail = trailingText as NSString
        if isASCIIWordUnit(lastUnit), trailingRange.location != NSNotFound {
            let endPos = trailingRange.location + trailingRange.length
            if endPos >= 0, endPos < nsTrail.length, isASCIIWordUnit(nsTrail.character(at: endPos)) { return false }
        }
        return true
    }

    public static func findFirstSelectionOnPage(in document: PDFDocument, pageIndex: Int, token: String) -> PDFSelection? {
        guard pageIndex >= 0, pageIndex < document.pageCount, let page = document.page(at: pageIndex) else { return nil }
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let pageText = page.string, !pageText.isEmpty else { return nil }
        let range = (pageText as NSString).range(of: trimmed, options: [.caseInsensitive])
        guard range.location != NSNotFound, range.length > 0 else { return nil }
        return page.selection(for: range)
    }

    public static func buildIndex(pageTexts: [String]) -> ResearchDocumentIndex {
        let t0 = CFAbsoluteTimeGetCurrent()
        let pageCount = pageTexts.count
        guard pageCount > 0 else { return .empty }

        var refSectionStartPage = pageCount
        for pageIdx in max(0, pageCount / 3)..<pageCount {
            if pageTexts[pageIdx].split(omittingEmptySubsequences: true, whereSeparator: \.isNewline).contains(where: { line in
                let t = line.trimmingCharacters(in: .whitespaces)
                return !t.isEmpty && t.count <= 40 && AcademicLayoutGrammar.matches(AcademicLayoutGrammar.referencesHeadingRegex, in: t)
            }) {
                refSectionStartPage = pageIdx
                break
            }
        }

        var assets: [AcademicAssetEntry] = []
        var seenAssetKeys = Set<String>()
        var formalEquationKeys = Set<String>()
        var provisionalEquationIndex: [String: Int] = [:]
        var acronyms: [AcronymEntry] = []
        var seenAcronyms = Set<String>()
        var numericBuckets: [Int: [CitationOccurrence]] = [:]
        var authorYearBuckets: [String: [CitationOccurrence]] = [:]
        var rawReferences: [(num: Int?, label: String, text: String, pageIdx: Int, authorYearKey: String?)] = []
        var seenRefNumbers = Set<Int>()

        for pageIdx in 0..<pageCount {
            let rawText = pageTexts[pageIdx]
            if rawText.isEmpty { continue }
            if pageIdx < refSectionStartPage {
                scanBodyPageUTF16(
                    rawText: rawText,
                    pageIdx: pageIdx,
                    assets: &assets,
                    seenAssetKeys: &seenAssetKeys,
                    formalEquationKeys: &formalEquationKeys,
                    provisionalEquationIndex: &provisionalEquationIndex,
                    acronyms: &acronyms,
                    seenAcronyms: &seenAcronyms,
                    numericBuckets: &numericBuckets,
                    authorYearBuckets: &authorYearBuckets
                )
            } else {
                scanReferencePage(rawText: rawText, pageIdx: pageIdx, seenRefNumbers: &seenRefNumbers, rawReferences: &rawReferences)
            }
        }

        var references: [ReferenceBacklinkEntry] = rawReferences.enumerated().map { idx, ref in
            let numHits = ref.num.flatMap { numericBuckets[$0] } ?? []
            let ayHits = ref.authorYearKey.flatMap { authorYearBuckets[$0] } ?? []
            return ReferenceBacklinkEntry(
                id: "ref-\(idx)-\(ref.label)",
                refNumber: ref.num,
                label: ref.label,
                referenceText: ref.text,
                referencePageIndex: ref.pageIdx,
                citations: numHits + ayHits
            )
        }
        if references.isEmpty && !numericBuckets.isEmpty {
            references = numericBuckets.keys.sorted().prefix(100).map { n in
                let hits = numericBuckets[n] ?? []
                return ReferenceBacklinkEntry(
                    id: "cited-num-\(n)",
                    refNumber: n,
                    label: "[\(n)]",
                    referenceText: "Cited \(hits.count) time(s) in manuscript",
                    referencePageIndex: hits.first?.pageIndex ?? 0,
                    citations: hits
                )
            }
        }
        acronyms.sort { $0.acronym.localizedCaseInsensitiveCompare($1.acronym) == .orderedAscending }
        return ResearchDocumentIndex(
            assets: assets,
            acronyms: acronyms,
            references: references,
            scannedPageCount: pageCount,
            elapsedMs: (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        )
    }

    public static func expandCitationNumbers(_ raw: String) -> [Int] {
        var result: [Int] = []
        for part in raw.replacingOccurrences(of: "–", with: "-").replacingOccurrences(of: ";", with: ",").split(separator: ",") {
            let t = part.trimmingCharacters(in: .whitespaces)
            if let dash = t.firstIndex(of: "-"), dash != t.startIndex {
                if let a = Int(t[..<dash].trimmingCharacters(in: .whitespaces)),
                   let b = Int(t[t.index(after: dash)...].trimmingCharacters(in: .whitespaces)),
                   a >= 1, b >= a, (b - a) <= 25 {
                    result.append(contentsOf: a...b)
                }
            } else if let single = Int(t), (1...999).contains(single) {
                result.append(single)
            }
        }
        return result
    }

    // MARK: - Unified Single-Pass UTF-16 Body & Reference Scanners

    @inline(__always) private static func lowerASCII(_ u: UInt16) -> UInt16 { (u >= 65 && u <= 90) ? (u + 32) : u }
    @inline(__always) private static func isUpperASCII(_ u: UInt16) -> Bool { u >= 65 && u <= 90 }
    @inline(__always) private static func isDigitASCII(_ u: UInt16) -> Bool { u >= 48 && u <= 57 }
    @inline(__always) private static func isAcroUnit(_ u: UInt16) -> Bool { isUpperASCII(u) || isDigitASCII(u) || u == 45 }

    private static func hasFloatPrefix(_ u: [UInt16], _ s: Int, _ e: Int) -> Bool {
        var p = s
        while p < e && (u[p] == 32 || u[p] == 9 || u[p] == 0x2022 || u[p] == 0x25AA || u[p] == 45 || u[p] == 42) { p += 1 }
        guard p < e else { return false }
        let c0 = u[p]
        if c0 == 0x56FE || c0 == 0x8868 || c0 == 0x9644 { return true } // 图 / 表 / 附
        guard p + 2 < e else { return false }
        let a = lowerASCII(c0), b = lowerASCII(u[p + 1]), c = lowerASCII(u[p + 2])
        return (a == 102 && b == 105 && c == 103) // fig
            || (a == 116 && b == 97 && c == 98)   // tab
            || (a == 115 && b == 99 && c == 104)  // sch
            || (a == 115 && b == 117 && c == 112) // sup
            || (a == 101 && b == 120 && c == 116) // ext
    }

    private static func extractFastRightEquationTag(_ u: [UInt16], _ s: Int, _ e: Int) -> String? {
        guard e - s >= 5, (u[e - 1] == 0x29 || u[e - 1] == 0x00DE) else { return nil }
        var openPos = e - 2
        let minOpen = max(s + 2, e - 12)
        while openPos >= minOpen && u[openPos] != 0x28 && u[openPos] != 0x00F0 { openPos -= 1 }
        guard openPos >= minOpen, (u[openPos] == 0x28 || u[openPos] == 0x00F0) else { return nil }

        var t0 = openPos + 1, t1 = e - 1
        while t0 < t1 && u[t0] == 32 { t0 += 1 }
        while t1 > t0 && u[t1 - 1] == 32 { t1 -= 1 }
        let len = t1 - t0
        guard (1...8).contains(len) else { return nil }
        var k = t0
        if (u[k] >= 65 && u[k] <= 90) || (u[k] >= 97 && u[k] <= 122) { k += 1 }
        var digits = 0
        while k < t1 && isDigitASCII(u[k]) { k += 1; digits += 1 }
        guard digits >= 1 else { return nil }
        if k < t1 && u[k] == 46 {
            k += 1
            var subDigits = 0
            while k < t1 && isDigitASCII(u[k]) { k += 1; subDigits += 1 }
            guard subDigits >= 1 else { return nil }
        }
        if k < t1 && u[k] >= 97 && u[k] <= 122 { k += 1 }
        guard k == t1 else { return nil }
        if (len == 4 || len == 5), digits == 4, (u[t0] == 49 && u[t0 + 1] == 57) || (u[t0] == 50 && u[t0 + 1] == 48) {
            return nil // 19xx / 20xx year
        }

        let hasTwoSpaceGap = openPos >= s + 2 && ((u[openPos - 1] == 32 && u[openPos - 2] == 32) || u[openPos - 1] == 9)
        let hasMath = hasTwoSpaceGap || u[s..<openPos].contains(where: { mathHintUnits.contains($0) })
        guard hasMath else { return nil }
        return String(decoding: u[t0..<t1], as: UTF16.self)
    }

    private static func scanBodyPageUTF16(
        rawText: String,
        pageIdx: Int,
        assets: inout [AcademicAssetEntry],
        seenAssetKeys: inout Set<String>,
        formalEquationKeys: inout Set<String>,
        provisionalEquationIndex: inout [String: Int],
        acronyms: inout [AcronymEntry],
        seenAcronyms: inout Set<String>,
        numericBuckets: inout [Int: [CitationOccurrence]],
        authorYearBuckets: inout [String: [CitationOccurrence]]
    ) {
        let nsText = rawText as NSString
        let u = Array(rawText.utf16)
        let n = u.count
        var eqFoundOnPage = 0

        // Pass A: Zero-allocation line-boundary inspection
        var lineStart = 0
        while lineStart < n {
            var lineEnd = lineStart
            var hasEqKeywordHint = false
            while lineEnd < n && u[lineEnd] != 10 && u[lineEnd] != 13 {
                let c = u[lineEnd]
                if c == 0x5F0F || ((c == 69 || c == 101) && lineEnd + 1 < n && (u[lineEnd + 1] == 81 || u[lineEnd + 1] == 113)) {
                    hasEqKeywordHint = true
                }
                lineEnd += 1
            }
            var s = lineStart, e = lineEnd
            while s < e && (u[s] == 32 || u[s] == 9) { s += 1 }
            while e > s && (u[e - 1] == 32 || u[e - 1] == 9) { e -= 1 }

            if e > s {
                if hasFloatPrefix(u, s, e) {
                    let trimmed = nsText.substring(with: NSRange(location: s, length: e - s))
                    for targetKind in [HoverPeekTargetKind.figure, .table] {
                        guard let numRaw = AcademicLayoutGrammar.formalCaptionHeader(trimmed, kind: targetKind) else { continue }
                        let kind: AcademicAssetKind = (targetKind == .table) ? .table : .figure
                        let normKey = "\(kind.rawValue):\(numRaw.uppercased())"
                        guard seenAssetKeys.insert(normKey).inserted else { break }
                        let displayLabel = trimmed.hasPrefix("附图") ? "附图 \(numRaw)"
                            : (trimmed.hasPrefix("附表") ? "附表 \(numRaw)"
                            : (trimmed.hasPrefix("图") ? "图 \(numRaw)"
                            : (trimmed.hasPrefix("表") ? "表 \(numRaw)"
                            : (kind == .table ? "Table \(numRaw)" : "Figure \(numRaw)"))))
                        let nsLine = trimmed as NSString
                        let hEnd = captionPrefixStripRegex.firstMatch(in: trimmed, range: NSRange(location: 0, length: nsLine.length)).map(\.range.length) ?? 0
                        let caption = nsLine.substring(from: min(nsLine.length, hEnd)).trimmingCharacters(in: .whitespaces)
                        let token = hEnd > 0 ? nsLine.substring(to: hEnd).trimmingCharacters(in: CharacterSet(charactersIn: " \t|:.-—–：")) : displayLabel
                        assets.append(AcademicAssetEntry(
                            id: "\(normKey)@\(pageIdx)", kind: kind, label: displayLabel,
                            caption: String(caption.prefix(120)), pageIndex: pageIdx,
                            searchToken: token.isEmpty ? displayLabel : token
                        ))
                        break
                    }
                }

                if eqFoundOnPage < 15, let eqNum = extractFastRightEquationTag(u, s, e) {
                    let normKey = "equation:\(eqNum.uppercased())"
                    if formalEquationKeys.insert(normKey).inserted {
                        eqFoundOnPage += 1
                        let lineStr = nsText.substring(with: NSRange(location: s, length: min(110, e - s)))
                        let entry = AcademicAssetEntry(id: "\(normKey)@\(pageIdx)", kind: .equation, label: "Eq. (\(eqNum))", caption: lineStr, pageIndex: pageIdx, searchToken: "(\(eqNum))")
                        if let oldIdx = provisionalEquationIndex.removeValue(forKey: normKey) {
                            assets[oldIdx] = entry
                        } else {
                            seenAssetKeys.insert(normKey)
                            assets.append(entry)
                        }
                    }
                } else if eqFoundOnPage < 15 && hasEqKeywordHint {
                    let trimmed = nsText.substring(with: NSRange(location: s, length: e - s))
                    let nsLine = trimmed as NSString
                    for m in inlineEquationRegex.matches(in: trimmed, range: NSRange(location: 0, length: nsLine.length)) where m.range(at: 1).location != NSNotFound {
                        guard eqFoundOnPage < 15 else { break }
                        let eqNum = nsLine.substring(with: m.range(at: 1))
                        guard !AcademicLayoutGrammar.isFourDigitYear(eqNum) else { continue }
                        let normKey = "equation:\(eqNum.uppercased())"
                        guard !formalEquationKeys.contains(normKey), seenAssetKeys.insert(normKey).inserted else { continue }
                        eqFoundOnPage += 1
                        provisionalEquationIndex[normKey] = assets.count
                        assets.append(AcademicAssetEntry(
                            id: "\(normKey)@\(pageIdx)", kind: .equation, label: "Eq. (\(eqNum))",
                            caption: String(trimmed.prefix(110)), pageIndex: pageIdx, searchToken: "(\(eqNum))"
                        ))
                    }
                }
            }
            lineStart = lineEnd + 1
        }

        // Pass B: Anchor-triggered `[` & `(` scan for Citations and Acronyms
        var i = 0
        while i < n {
            let ch = u[i]
            if ch == 0x5B {
                var j = i + 1
                let lim = min(n, i + 40)
                while j < lim && u[j] != 0x5D && (isDigitASCII(u[j]) || u[j] == 32 || u[j] == 9 || u[j] == 44 || u[j] == 59 || u[j] == 45 || u[j] == 0x2013) { j += 1 }
                if j > i + 1 && j < lim && u[j] == 0x5D {
                    let nums = expandCitationNumbers(nsText.substring(with: NSRange(location: i + 1, length: j - i - 1)))
                    if !nums.isEmpty {
                        let span = NSRange(location: i, length: j - i + 1)
                        let tok = nsText.substring(with: span)
                        let snip = extractSnippet(nsText: nsText, range: span, maxRadius: 56)
                        for num in nums where (numericBuckets[num]?.count ?? 0) < 24 {
                            numericBuckets[num, default: []].append(CitationOccurrence(id: "num-\(num)-\(pageIdx)-\(i)", pageIndex: pageIdx, snippet: snip, matchedToken: tok))
                        }
                    }
                    i = j + 1
                    continue
                }
            } else if ch == 0x28 {
                var j = i + 1, hasComma = false
                let lim = min(n, i + 92)
                while j < lim && u[j] != 0x29 && u[j] != 0x28 && u[j] != 10 && u[j] != 13 {
                    if u[j] == 0x2C { hasComma = true }
                    j += 1
                }
                if j >= i + 3 && j < lim && u[j] == 0x29 {
                    let innerLen = j - i - 1
                    if (2...10).contains(innerLen) && isUpperASCII(u[i + 1]) && u[(i + 1)..<j].allSatisfy(isAcroUnit) {
                        let acro = nsText.substring(with: NSRange(location: i + 1, length: innerLen))
                        if !acronymStopWords.contains(acro) && !seenAcronyms.contains(acro) {
                            var p = i - 1
                            while p >= 0 && (u[p] == 32 || u[p] == 9) { p -= 1 }
                            let endExp = p + 1, minStart = max(0, endExp - 96)
                            while p >= minStart && ![10, 13, 44, 59, 58, 40, 41, 91, 93].contains(u[p]) { p -= 1 }
                            let startExp = p + 1
                            if endExp > startExp,
                               let exp = extractAlignedExpansion(from: nsText.substring(with: NSRange(location: startExp, length: endExp - startExp)), acronym: acro),
                               seenAcronyms.insert(acro).inserted {
                                let span = NSRange(location: startExp, length: j - startExp + 1)
                                acronyms.append(AcronymEntry(id: "\(acro)@\(pageIdx)", acronym: acro, expansion: exp, contextSentence: extractSnippet(nsText: nsText, range: span, maxRadius: 64), pageIndex: pageIdx))
                            }
                        }
                    } else {
                        var p = i - 1
                        while p >= 0 && (u[p] == 32 || u[p] == 9) { p -= 1 }
                        let endAcro = p + 1
                        while p >= 0 && isAcroUnit(u[p]) { p -= 1 }
                        let startAcro = p + 1, acroLen = endAcro - startAcro
                        if (2...10).contains(acroLen) && isUpperASCII(u[startAcro]) && (startAcro == 0 || !isASCIIWordUnit(u[startAcro - 1])) {
                            let acro = nsText.substring(with: NSRange(location: startAcro, length: acroLen))
                            let inner = nsText.substring(with: NSRange(location: i + 1, length: innerLen)).trimmingCharacters(in: .whitespaces)
                            if isValidAcronymDefinition(acronym: acro, expansion: inner), seenAcronyms.insert(acro).inserted {
                                let span = NSRange(location: startAcro, length: j - startAcro + 1)
                                acronyms.append(AcronymEntry(id: "\(acro)@\(pageIdx)", acronym: acro, expansion: inner, contextSentence: extractSnippet(nsText: nsText, range: span, maxRadius: 64), pageIndex: pageIdx))
                            }
                        } else if hasComma && (8...64).contains(innerLen) && isUpperASCII(u[i + 1]) {
                            let inner = nsText.substring(with: NSRange(location: i + 1, length: innerLen))
                            let nsInner = inner as NSString
                            if let m = authorYearInnerRegex.firstMatch(in: inner, range: NSRange(location: 0, length: nsInner.length)) {
                                let key = "\(nsInner.substring(with: m.range(at: 1)).lowercased()):\(nsInner.substring(with: m.range(at: 2)))"
                                if (authorYearBuckets[key]?.count ?? 0) < 24 {
                                    let span = NSRange(location: i, length: j - i + 1)
                                    authorYearBuckets[key, default: []].append(CitationOccurrence(id: "ay-\(key)-\(pageIdx)-\(i)", pageIndex: pageIdx, snippet: extractSnippet(nsText: nsText, range: span, maxRadius: 56), matchedToken: nsText.substring(with: span)))
                                }
                            }
                        }
                    }
                }
            }
            i += 1
        }
    }

    private static func scanReferencePage(
        rawText: String,
        pageIdx: Int,
        seenRefNumbers: inout Set<Int>,
        rawReferences: inout [(num: Int?, label: String, text: String, pageIdx: Int, authorYearKey: String?)]
    ) {
        var parsedNumbered = false
        for line in rawText.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
            let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard t.count >= 14 else { continue }
            var num: Int? = nil
            var bodySlice: Substring? = nil
            if t.first == "[", let close = t.firstIndex(of: "]") {
                num = Int(t[t.index(after: t.startIndex)..<close])
                bodySlice = t[t.index(after: close)...]
            } else if let dot = t.firstIndex(of: "."), dot != t.startIndex {
                num = Int(t[..<dot])
                bodySlice = t[t.index(after: dot)...]
            }
            if let n = num, (1...999).contains(n), let b = bodySlice?.trimmingCharacters(in: .whitespaces), b.count >= 12, seenRefNumbers.insert(n).inserted {
                rawReferences.append((n, "[\(n)]", String(b.prefix(240)), pageIdx, inferAuthorYearKey(from: b)))
                parsedNumbered = true
            }
        }
        guard !parsedNumbered else { return }
        for line in rawText.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
            let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard t.count >= 24, let ayKey = inferAuthorYearKey(from: t) else { continue }
            let parts = ayKey.split(separator: ":")
            let label = parts.count == 2 ? "\(parts[0].capitalized) (\(parts[1]))" : String(t.prefix(24))
            rawReferences.append((nil, label, String(t.prefix(200)), pageIdx, ayKey))
        }
    }

    private static func extractAlignedExpansion(from rawPreceding: String, acronym: String) -> String? {
        let words = Array(rawPreceding.split(whereSeparator: \.isWhitespace).suffix(8))
        guard words.count >= 2, let targetInit = acronym.first?.lowercased() else { return nil }
        let slice = words.firstIndex(where: { $0.first?.lowercased() == targetInit }).flatMap { (words.count - $0) >= 2 ? Array(words[$0...]) : nil } ?? words
        let candidate = slice.joined(separator: " ")
        return isValidAcronymDefinition(acronym: acronym, expansion: candidate) ? candidate : nil
    }

    private static func isValidAcronymDefinition(acronym: String, expansion: String) -> Bool {
        guard (2...10).contains(acronym.count), !acronymStopWords.contains(acronym),
              acronym.contains(where: \.isLetter), let firstChar = acronym.first?.lowercased() else { return false }
        let words = expansion.split(whereSeparator: \.isWhitespace)
        guard (2...9).contains(words.count),
              words.allSatisfy({ $0.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "/" || $0 == "." } }) else {
            return false
        }
        return words.contains { $0.first?.lowercased() == firstChar }
    }

    private static func inferAuthorYearKey(from text: String) -> String? {
        let words = text.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == "." })
        guard let first = words.first, first.count >= 3, first.first?.isUppercase == true else { return nil }
        let ns = text as NSString
        guard let m = yearRegex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return "\(first.lowercased()):\(ns.substring(with: m.range(at: 1)))"
    }

    private static func extractSnippet(nsText: NSString, range: NSRange, maxRadius: Int) -> String {
        let start = max(0, range.location - maxRadius)
        let end = min(nsText.length, range.location + range.length + maxRadius)
        let sub = nsText.substring(with: NSRange(location: start, length: max(0, end - start)))
            .replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (start > 0 ? "…" : "") + sub + (end < nsText.length ? "…" : "")
    }
}
