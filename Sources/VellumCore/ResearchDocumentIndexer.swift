import Foundation
import PDFKit

public enum AcademicAssetKind: String, Sendable, CaseIterable, Identifiable {
    case figure
    case table
    case equation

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

    public init(
        id: String,
        refNumber: Int?,
        label: String,
        referenceText: String,
        referencePageIndex: Int,
        citations: [CitationOccurrence]
    ) {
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

    public static let empty = ResearchDocumentIndex(
        assets: [],
        acronyms: [],
        references: [],
        scannedPageCount: 0,
        elapsedMs: 0
    )

    public init(
        assets: [AcademicAssetEntry],
        acronyms: [AcronymEntry],
        references: [ReferenceBacklinkEntry],
        scannedPageCount: Int,
        elapsedMs: Double
    ) {
        self.assets = assets
        self.acronyms = acronyms
        self.references = references
        self.scannedPageCount = scannedPageCount
        self.elapsedMs = elapsedMs
    }
}

/// High-performance, single-pass academic PDF indexer:
/// - Pre-compiled static regular expressions (zero per-call compilation)
/// - Single linear pass over page texts for Figures/Tables/Equations, Acronyms, and Reference Backlinks
/// - O(1) hash-bucket citation grouping (eliminates O(R * P) nested scanning)
public enum ResearchDocumentIndexer {
    private static let refHeadingRegex = try! NSRegularExpression(
        pattern: #"(?im)^[ \t]*(?:\d+\.?\s*)?(?:references|bibliography|works\s+cited|参考文献)[ \t]*$"#
    )

    // Matches captions like "Figure 1:", "Fig. S2.", "Table 3 —", "图 1", "表 2："
    private static let figureTableCaptionRegex = try! NSRegularExpression(
        pattern: #"(?m)^[ \t]*(?:(Figure|Fig\.?|Table|Tab\.?|图|表)[ \t]*([A-Z]?\d+(?:\.\d+)?[a-z]?)[ \t]*([:.\-—–：]|(?=\s+\S)))([^\n]{0,160})"#
    )

    // Matches displayed equation numbers like "(1)", "(2.3)", "Eq. (4)", "式 (2)"
    private static let equationRegex = try! NSRegularExpression(
        pattern: #"(?m)(?:(?:Equation|Eq\.?|式)[ \t]*\(?([A-Z]?\d+(?:\.\d+)?)\)?|^[ \t]*[^\n]{4,120}?[ \t]{2,}\(([A-Z]?\d+(?:\.\d+)?)\)[ \t]*$)"#
    )

    // Matches "Full Expansion Name (ACRONYM)" where ACRONYM is 2..10 uppercase/digit/hyphen tokens
    private static let acronymDefRegex = try! NSRegularExpression(
        pattern: #"([A-Za-z][A-Za-z0-9\-/.]*(?:[ \t]+[A-Za-z0-9\-/.]+){1,7})[ \t]*\(([A-Z][A-Z0-9\-]{1,9})\)"#
    )

    // Matches reverse definition "ACRONYM (full expansion name)"
    private static let acronymRevRegex = try! NSRegularExpression(
        pattern: #"\b([A-Z][A-Z0-9\-]{1,9})[ \t]*\(([A-Za-z][A-Za-z0-9\-/.]*(?:[ \t]+[A-Za-z0-9\-/.]+){1,7})\)"#
    )

    // Matches numeric citation groups like [1], [1, 3], [2-5], [1, 4–6]
    private static let numericCitationRegex = try! NSRegularExpression(
        pattern: #"\[(\d{1,3}(?:[ \t]*[,;–\-][ \t]*\d{1,3})*)\]"#
    )

    // Matches numbered reference entries at start of line: "[1] Author..." or "1. Author..."
    private static let numberedRefEntryRegex = try! NSRegularExpression(
        pattern: #"(?m)^[ \t]*(?:\[(\d{1,3})\]|(\d{1,3})\.)[ \t]+([^\n]{12,240})"#
    )

    // Matches author-year citations like (Smith et al., 2023) or (Zhang & Li, 2022)
    private static let authorYearCitationRegex = try! NSRegularExpression(
        pattern: #"\(([A-Z][A-Za-z\-]{2,24})(?:[ \t]+(?:et[ \t]+al\.|&[ \t]+[A-Z][A-Za-z\-]{2,20}|and[ \t]+[A-Z][A-Za-z\-]{2,20}))?,[ \t]*((?:19|20)\d{2}[a-z]?)\)"#
    )

    private static let yearRegex = try! NSRegularExpression(
        pattern: #"\b((?:19|20)\d{2}[a-z]?)\b"#
    )

    private static let acronymStopWords: Set<String> = [
        "PDF", "URL", "HTTP", "HTTPS", "USA", "UK", "EU", "DOI", "ISSN", "ISBN",
        "FIG", "TAB", "EQ", "NO", "VS", "IE", "EG", "ET", "AL", "INC", "LTD",
        "CO", "VOL", "PP", "ED", "EDS", "MAX", "MIN", "AVG", "SD", "SE", "CI",
        "JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"
    ]

    /// Extracts plain text strings from a `PDFDocument` (designed to be called on a background queue).
    public static func extractPageTexts(from document: PDFDocument) -> [String] {
        let count = document.pageCount
        var texts: [String] = []
        texts.reserveCapacity(count)
        for i in 0..<count {
            texts.append(document.page(at: i)?.string ?? "")
        }
        return texts
    }

    /// Single-pass academic indexer over pre-extracted page texts.
    public static func buildIndex(pageTexts: [String]) -> ResearchDocumentIndex {
        let t0 = CFAbsoluteTimeGetCurrent()
        let pageCount = pageTexts.count
        guard pageCount > 0 else { return .empty }

        // Step 1: Detect the first page where the References / Bibliography section starts
        let refStartSearchFrom = max(0, pageCount / 3)
        var refSectionStartPage = pageCount
        for pageIdx in refStartSearchFrom..<pageCount {
            let text = pageTexts[pageIdx]
            let nsRange = NSRange(location: 0, length: (text as NSString).length)
            if refHeadingRegex.firstMatch(in: text, options: [], range: nsRange) != nil {
                refSectionStartPage = pageIdx
                break
            }
        }

        var assets: [AcademicAssetEntry] = []
        var seenAssetKeys: Set<String> = []

        var acronyms: [AcronymEntry] = []
        var seenAcronyms: Set<String> = []

        var numericCitationBuckets: [Int: [CitationOccurrence]] = [:]
        var authorYearCitationBuckets: [String: [CitationOccurrence]] = [:]
        var rawReferences: [(num: Int?, label: String, text: String, pageIdx: Int, authorYearKey: String?)] = []
        var seenRefNumbers: Set<Int> = []

        for pageIdx in 0..<pageCount {
            let rawText = pageTexts[pageIdx]
            if rawText.isEmpty { continue }
            let nsText = rawText as NSString
            let fullRange = NSRange(location: 0, length: nsText.length)
            let isReferencePage = pageIdx >= refSectionStartPage

            // A) Figures & Tables (skip reference section)
            if !isReferencePage {
                for m in figureTableCaptionRegex.matches(in: rawText, options: [], range: fullRange) {
                    guard m.numberOfRanges >= 5 else { continue }
                    let prefixRaw = nsText.substring(with: m.range(at: 1))
                    let numRaw = nsText.substring(with: m.range(at: 2))
                    let captionRaw = nsText.substring(with: m.range(at: 4))
                        .replacingOccurrences(of: "\r", with: " ")
                        .replacingOccurrences(of: "\n", with: " ")
                        .trimmingCharacters(in: .whitespacesAndNewlines)

                    let lowerPrefix = prefixRaw.lowercased()
                    let kind: AcademicAssetKind = (lowerPrefix.hasPrefix("tab") || prefixRaw == "表") ? .table : .figure
                    let normKey = "\(kind.rawValue):\(numRaw.uppercased())"
                    if seenAssetKeys.contains(normKey) { continue }
                    seenAssetKeys.insert(normKey)

                    let displayLabel: String
                    if prefixRaw == "图" || prefixRaw == "表" {
                        displayLabel = "\(prefixRaw) \(numRaw)"
                    } else {
                        displayLabel = kind == .table ? "Table \(numRaw)" : "Figure \(numRaw)"
                    }
                    let token = "\(prefixRaw) \(numRaw)"
                    assets.append(AcademicAssetEntry(
                        id: "\(normKey)@\(pageIdx)",
                        kind: kind,
                        label: displayLabel,
                        caption: String(captionRaw.prefix(120)),
                        pageIndex: pageIdx,
                        searchToken: token
                    ))
                }

                // B) Equations (bounded per page to avoid noisy parenthetical numbers)
                var eqFoundOnPage = 0
                for m in equationRegex.matches(in: rawText, options: [], range: fullRange) {
                    if eqFoundOnPage >= 15 { break }
                    let r1 = m.range(at: 1)
                    let r2 = m.range(at: 2)
                    let numRange = r1.location != NSNotFound ? r1 : r2
                    guard numRange.location != NSNotFound else { continue }
                    let eqNum = nsText.substring(with: numRange)
                    let normKey = "equation:\(eqNum.uppercased())"
                    if seenAssetKeys.contains(normKey) { continue }
                    seenAssetKeys.insert(normKey)
                    eqFoundOnPage += 1

                    let snippet = extractSnippet(nsText: nsText, range: m.range, maxRadius: 48)
                    assets.append(AcademicAssetEntry(
                        id: "\(normKey)@\(pageIdx)",
                        kind: .equation,
                        label: "Eq. (\(eqNum))",
                        caption: snippet,
                        pageIndex: pageIdx,
                        searchToken: "(\(eqNum))"
                    ))
                }

                // C) Acronyms (first definition wins)
                for m in acronymDefRegex.matches(in: rawText, options: [], range: fullRange) {
                    guard m.numberOfRanges >= 3 else { continue }
                    let expansion = nsText.substring(with: m.range(at: 1))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let acronym = nsText.substring(with: m.range(at: 2))
                    if isValidAcronymDefinition(acronym: acronym, expansion: expansion),
                       seenAcronyms.insert(acronym).inserted {
                        let ctx = extractSnippet(nsText: nsText, range: m.range, maxRadius: 64)
                        acronyms.append(AcronymEntry(
                            id: "\(acronym)@\(pageIdx)",
                            acronym: acronym,
                            expansion: expansion,
                            contextSentence: ctx,
                            pageIndex: pageIdx
                        ))
                    }
                }
                for m in acronymRevRegex.matches(in: rawText, options: [], range: fullRange) {
                    guard m.numberOfRanges >= 3 else { continue }
                    let acronym = nsText.substring(with: m.range(at: 1))
                    let expansion = nsText.substring(with: m.range(at: 2))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if isValidAcronymDefinition(acronym: acronym, expansion: expansion),
                       seenAcronyms.insert(acronym).inserted {
                        let ctx = extractSnippet(nsText: nsText, range: m.range, maxRadius: 64)
                        acronyms.append(AcronymEntry(
                            id: "\(acronym)@\(pageIdx)",
                            acronym: acronym,
                            expansion: expansion,
                            contextSentence: ctx,
                            pageIndex: pageIdx
                        ))
                    }
                }

                // D) Body-text citations -> O(1) hash buckets
                for m in numericCitationRegex.matches(in: rawText, options: [], range: fullRange) {
                    guard m.numberOfRanges >= 2 else { continue }
                    let inner = nsText.substring(with: m.range(at: 1))
                    let nums = expandCitationNumbers(inner)
                    if nums.isEmpty { continue }
                    let token = nsText.substring(with: m.range)
                    let snippet = extractSnippet(nsText: nsText, range: m.range, maxRadius: 56)
                    for n in nums {
                        var list = numericCitationBuckets[n] ?? []
                        if list.count < 24 {
                            list.append(CitationOccurrence(
                                id: "num-\(n)-\(pageIdx)-\(m.range.location)",
                                pageIndex: pageIdx,
                                snippet: snippet,
                                matchedToken: token
                            ))
                            numericCitationBuckets[n] = list
                        }
                    }
                }

                for m in authorYearCitationRegex.matches(in: rawText, options: [], range: fullRange) {
                    guard m.numberOfRanges >= 3 else { continue }
                    let surname = nsText.substring(with: m.range(at: 1)).lowercased()
                    let year = nsText.substring(with: m.range(at: 2))
                    let key = "\(surname):\(year)"
                    var list = authorYearCitationBuckets[key] ?? []
                    if list.count < 24 {
                        let token = nsText.substring(with: m.range)
                        let snippet = extractSnippet(nsText: nsText, range: m.range, maxRadius: 56)
                        list.append(CitationOccurrence(
                            id: "ay-\(key)-\(pageIdx)-\(m.range.location)",
                            pageIndex: pageIdx,
                            snippet: snippet,
                            matchedToken: token
                        ))
                        authorYearCitationBuckets[key] = list
                    }
                }
            } else {
                // E) Reference section parsing
                let matches = numberedRefEntryRegex.matches(in: rawText, options: [], range: fullRange)
                if !matches.isEmpty {
                    for m in matches {
                        let rBracket = m.range(at: 1)
                        let rDot = m.range(at: 2)
                        let numRange = rBracket.location != NSNotFound ? rBracket : rDot
                        guard numRange.location != NSNotFound,
                              let num = Int(nsText.substring(with: numRange)),
                              num >= 1, num <= 999,
                              seenRefNumbers.insert(num).inserted else { continue }
                        let body = nsText.substring(with: m.range(at: 3))
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        let ayKey = inferAuthorYearKey(from: body)
                        rawReferences.append((num: num, label: "[\(num)]", text: body, pageIdx: pageIdx, authorYearKey: ayKey))
                    }
                } else {
                    // Fallback for unnumbered Author (Year) reference lists
                    for line in rawText.split(separator: "\n") {
                        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                        if trimmed.count < 24 { continue }
                        if let ayKey = inferAuthorYearKey(from: trimmed) {
                            let parts = ayKey.split(separator: ":")
                            let display = parts.count == 2 ? "\(parts[0].capitalized) (\(parts[1]))" : String(trimmed.prefix(24))
                            rawReferences.append((num: nil, label: display, text: String(trimmed.prefix(200)), pageIdx: pageIdx, authorYearKey: ayKey))
                        }
                    }
                }
            }
        }

        // Step 2: Join references with O(1) hash lookup of body citations
        var references: [ReferenceBacklinkEntry] = []
        references.reserveCapacity(rawReferences.count)
        for (idx, ref) in rawReferences.enumerated() {
            var hits: [CitationOccurrence] = []
            if let n = ref.num, let numHits = numericCitationBuckets[n] {
                hits.append(contentsOf: numHits)
            }
            if let ayKey = ref.authorYearKey, let ayHits = authorYearCitationBuckets[ayKey] {
                hits.append(contentsOf: ayHits)
            }
            references.append(ReferenceBacklinkEntry(
                id: "ref-\(idx)-\(ref.label)",
                refNumber: ref.num,
                label: ref.label,
                referenceText: ref.text,
                referencePageIndex: ref.pageIdx,
                citations: hits
            ))
        }

        // If no formal References heading was detected, still surface cited numeric/author-year buckets
        if references.isEmpty && (!numericCitationBuckets.isEmpty || !authorYearCitationBuckets.isEmpty) {
            for n in numericCitationBuckets.keys.sorted().prefix(100) {
                let hits = numericCitationBuckets[n] ?? []
                references.append(ReferenceBacklinkEntry(
                    id: "cited-num-\(n)",
                    refNumber: n,
                    label: "[\(n)]",
                    referenceText: "Cited \(hits.count) time(s) in manuscript",
                    referencePageIndex: hits.first?.pageIndex ?? 0,
                    citations: hits
                ))
            }
        }

        acronyms.sort { $0.acronym.localizedCaseInsensitiveCompare($1.acronym) == .orderedAscending }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        return ResearchDocumentIndex(
            assets: assets,
            acronyms: acronyms,
            references: references,
            scannedPageCount: pageCount,
            elapsedMs: elapsedMs
        )
    }

    /// Expands citation lists like `"1, 3-5, 8"` into `[1, 3, 4, 5, 8]` with bounded span guard (`<= 25`).
    public static func expandCitationNumbers(_ raw: String) -> [Int] {
        var result: [Int] = []
        let normalized = raw.replacingOccurrences(of: "–", with: "-")
            .replacingOccurrences(of: ";", with: ",")
        for part in normalized.split(separator: ",") {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            if trimmed.contains("-") {
                let bounds = trimmed.split(separator: "-").map { $0.trimmingCharacters(in: .whitespaces) }
                if bounds.count == 2, let a = Int(bounds[0]), let b = Int(bounds[1]), a >= 1, b >= a, (b - a) <= 25 {
                    for n in a...b { result.append(n) }
                }
            } else if let single = Int(trimmed), single >= 1, single <= 999 {
                result.append(single)
            }
        }
        return result
    }

    private static func isValidAcronymDefinition(acronym: String, expansion: String) -> Bool {
        guard acronym.count >= 2, acronym.count <= 10 else { return false }
        guard !acronymStopWords.contains(acronym) else { return false }
        guard acronym.contains(where: { $0.isLetter }) else { return false }
        let words = expansion.split(whereSeparator: { $0.isWhitespace })
        guard words.count >= 2, words.count <= 9 else { return false }
        // Heuristic: first letter of acronym must appear as an initial of one of the expansion words
        guard let firstChar = acronym.first?.lowercased() else { return false }
        return words.contains { $0.first?.lowercased() == firstChar }
    }

    private static func inferAuthorYearKey(from referenceText: String) -> String? {
        let words = referenceText.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == "." })
        guard let firstWord = words.first, firstWord.count >= 3, firstWord.first?.isUppercase == true else {
            return nil
        }
        let surname = String(firstWord).lowercased()
        let ns = referenceText as NSString
        if let m = yearRegex.firstMatch(in: referenceText, range: NSRange(location: 0, length: ns.length)) {
            let year = ns.substring(with: m.range(at: 1))
            return "\(surname):\(year)"
        }
        return nil
    }

    private static func extractSnippet(nsText: NSString, range: NSRange, maxRadius: Int) -> String {
        let start = max(0, range.location - maxRadius)
        let end = min(nsText.length, range.location + range.length + maxRadius)
        let sub = nsText.substring(with: NSRange(location: start, length: max(0, end - start)))
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (start > 0 ? "…" : "") + sub + (end < nsText.length ? "…" : "")
    }
}
