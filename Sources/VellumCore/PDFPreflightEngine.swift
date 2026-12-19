import CoreGraphics
import Foundation
import PDFKit

/// Distinct page size group found during pre-submission PDF preflight.
public struct PDFPageSizeGroup: Equatable, Sendable, Identifiable {
    public var id: String { "\(widthPoints)x\(heightPoints)" }
    public let widthPoints: Int
    public let heightPoints: Int
    public let paperLabel: String
    public let pageIndices: [Int]

    public init(widthPoints: Int, heightPoints: Int, paperLabel: String, pageIndices: [Int]) {
        self.widthPoints = widthPoints
        self.heightPoints = heightPoints
        self.paperLabel = paperLabel
        self.pageIndices = pageIndices
    }
}

/// Identifying PDF metadata extracted for double-blind submission auditing.
public struct PDFMetadataAudit: Equatable, Sendable {
    public let author: String?
    public let creator: String?
    public let producer: String?
    public let title: String?
    public let subject: String?
    public let keywords: String?

    public init(
        author: String?,
        creator: String?,
        producer: String?,
        title: String?,
        subject: String?,
        keywords: String?
    ) {
        self.author = Self.clean(author)
        self.creator = Self.clean(creator)
        self.producer = Self.clean(producer)
        self.title = Self.clean(title)
        self.subject = Self.clean(subject)
        self.keywords = Self.clean(keywords)
    }

    public var hasIdentifyingMetadata: Bool {
        author != nil || creator != nil || producer != nil || title != nil || subject != nil || keywords != nil
    }

    private static func clean(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

/// Pre-submission journal preflight report for a PDF manuscript.
public struct PDFPreflightReport: Equatable, Sendable {
    public let pageCount: Int
    public let fileSizeBytes: Int64
    public let pageSizeGroups: [PDFPageSizeGroup]
    public let hasMixedPageSizes: Bool
    public let annotationCount: Int
    public let formFieldCount: Int
    public let metadata: PDFMetadataAudit

    public var warningCount: Int {
        (hasMixedPageSizes ? 1 : 0)
            + (annotationCount > 0 ? 1 : 0)
            + (formFieldCount > 0 ? 1 : 0)
            + (metadata.hasIdentifyingMetadata ? 1 : 0)
    }
}

/// Pre-submission PDF Preflight & Double-Blind Anonymize/Flatten exporter.
/// Uses `UprightPageSpace` so rotated `{90°, 180°, 270°}` and non-zero `cropBox.origin` pages flatten without clipping.
public enum PDFPreflightEngine {
    private static let standardPapers: [(shortPt: CGFloat, longPt: CGFloat, name: String)] = [
        (595.28, 841.89, "A4"),
        (612.00, 792.00, "US Letter"),
        (612.00, 1008.00, "US Legal"),
        (841.89, 1190.55, "A3"),
        (498.90, 708.66, "B5"),
    ]

    public static func classifyPaperSize(widthPt: CGFloat, heightPt: CGFloat) -> String {
        let shortSide = min(widthPt, heightPt)
        let longSide = max(widthPt, heightPt)
        let orientation = widthPt > heightPt ? "Landscape" : "Portrait"
        for spec in standardPapers where abs(shortSide - spec.shortPt) <= 5.0 && abs(longSide - spec.longPt) <= 5.0 {
            return "\(spec.name) (\(orientation))"
        }
        return "\(Int(widthPt.rounded()))×\(Int(heightPt.rounded())) pt"
    }

    public static func inspect(document: PDFDocument, fileSizeBytes: Int64 = 0) -> PDFPreflightReport {
        var groupsByKey: [String: (w: Int, h: Int, label: String, indices: [Int])] = [:]
        var orderedKeys: [String] = []
        var annotationCount = 0
        var formFieldCount = 0

        for idx in 0..<document.pageCount {
            guard let page = document.page(at: idx) else { continue }
            let upright = UprightPageSpace(page: page).uprightBounds
            let w = Int(upright.width.rounded())
            let h = Int(upright.height.rounded())
            let key = "\(w)x\(h)"
            if groupsByKey[key] == nil {
                orderedKeys.append(key)
                groupsByKey[key] = (w, h, classifyPaperSize(widthPt: upright.width, heightPt: upright.height), [idx])
            } else {
                groupsByKey[key]?.indices.append(idx)
            }

            for annot in page.annotations {
                let t = (annot.type ?? "").lowercased()
                if t == "widget" {
                    formFieldCount += 1
                } else if t != "link" && !t.hasSuffix("link") {
                    annotationCount += 1
                }
            }
        }

        let groups = orderedKeys.compactMap { key -> PDFPageSizeGroup? in
            guard let entry = groupsByKey[key] else { return nil }
            return PDFPageSizeGroup(widthPoints: entry.w, heightPoints: entry.h, paperLabel: entry.label, pageIndices: entry.indices)
        }

        let attrs = document.documentAttributes ?? [:]
        let metadata = PDFMetadataAudit(
            author: attrs[PDFDocumentAttribute.authorAttribute] as? String,
            creator: attrs[PDFDocumentAttribute.creatorAttribute] as? String,
            producer: attrs[PDFDocumentAttribute.producerAttribute] as? String,
            title: attrs[PDFDocumentAttribute.titleAttribute] as? String,
            subject: attrs[PDFDocumentAttribute.subjectAttribute] as? String,
            keywords: (attrs[PDFDocumentAttribute.keywordsAttribute] as? [String])?.joined(separator: ", ")
                ?? (attrs[PDFDocumentAttribute.keywordsAttribute] as? String)
        )

        return PDFPreflightReport(
            pageCount: document.pageCount,
            fileSizeBytes: max(0, fileSizeBytes),
            pageSizeGroups: groups,
            hasMixedPageSizes: groups.count > 1,
            annotationCount: annotationCount,
            formFieldCount: formFieldCount,
            metadata: metadata
        )
    }

    public static func buildAnonymizedFlattenedPDFData(
        from document: PDFDocument,
        includeAnnotationAppearance: Bool = true
    ) -> Data? {
        guard document.pageCount > 0 else { return nil }
        let mutableData = NSMutableData()
        guard let consumer = CGDataConsumer(data: mutableData as CFMutableData) else { return nil }

        let emptyMeta: [CFString: Any] = [
            kCGPDFContextAuthor: "",
            kCGPDFContextCreator: "",
            kCGPDFContextTitle: "",
            kCGPDFContextSubject: "",
            kCGPDFContextKeywords: "",
        ]
        guard let ctx = CGContext(consumer: consumer, mediaBox: nil, emptyMeta as CFDictionary) else {
            return nil
        }

        for idx in 0..<document.pageCount {
            guard let page = document.page(at: idx) else { continue }
            let upright = UprightPageSpace(page: page).uprightBounds
            var box = CGRect(origin: .zero, size: upright.size)
            let pageInfo: [CFString: Any] = [
                kCGPDFContextMediaBox: Data(bytes: &box, count: MemoryLayout<CGRect>.size)
            ]
            ctx.beginPDFPage(pageInfo as CFDictionary)
            let prevDisplays = page.displaysAnnotations
            if prevDisplays != includeAnnotationAppearance {
                page.displaysAnnotations = includeAnnotationAppearance
            }
            page.draw(with: .cropBox, to: ctx)
            if prevDisplays != includeAnnotationAppearance {
                page.displaysAnnotations = prevDisplays
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()

        var data = mutableData as Data
        scrubQuartzProducerInPlace(&data)
        return VellumFileSafety.isValidPDFData(data) ? data : nil
    }

    /// Replaces Quartz's auto-stamped `/Producer (...)` OS build fingerprint in-place with equal-length ASCII whitespace
    /// so `xref` byte offsets remain 100% intact while double-blind metadata audits pass with zero OS fingerprint leakage.
    private static func scrubQuartzProducerInPlace(_ data: inout Data) {
        let token = Array("/Producer".utf8)
        data.withUnsafeMutableBytes { rawBuf in
            guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return }
            let count = rawBuf.count
            guard count > token.count + 4 else { return }
            var i = 0
            while i <= count - token.count - 2 {
                if base[i] == token[0], memcmp(base + i, token, token.count) == 0 {
                    var cursor = i + token.count
                    while cursor < count && (base[cursor] == 0x20 || base[cursor] == 0x09) {
                        cursor += 1
                    }
                    if cursor < count, base[cursor] == 0x28 { // '(' literal string
                        let openIdx = cursor
                        cursor += 1
                        var depth = 1
                        while cursor < count && depth > 0 {
                            if base[cursor] == 0x5C { // '\\' escape
                                cursor += 2
                                continue
                            }
                            if base[cursor] == 0x28 { depth += 1 }
                            else if base[cursor] == 0x29 { depth -= 1 }
                            cursor += 1
                        }
                        if depth == 0 && cursor > openIdx + 2 {
                            base[openIdx] = 0x28     // '('
                            base[openIdx + 1] = 0x29 // ')'
                            for k in (openIdx + 2)..<cursor {
                                base[k] = 0x20       // ' ' preserves exact xref byte offsets
                            }
                        }
                        i = cursor
                        continue
                    } else if cursor < count, base[cursor] == 0x3C, (cursor + 1 >= count || base[cursor + 1] != 0x3C) { // '<hex>'
                        let openIdx = cursor
                        cursor += 1
                        while cursor < count && base[cursor] != 0x3E { cursor += 1 }
                        if cursor < count, base[cursor] == 0x3E, cursor > openIdx + 1 {
                            base[openIdx] = 0x28
                            base[openIdx + 1] = 0x29
                            for k in (openIdx + 2)...cursor {
                                base[k] = 0x20
                            }
                        }
                        i = cursor + 1
                        continue
                    }
                }
                i += 1
            }
        }
    }

    public static func exportAnonymizedFlattenedPDF(
        from document: PDFDocument,
        to destinationURL: URL,
        includeAnnotationAppearance: Bool = true,
        allowedRoot: URL? = nil
    ) throws {
        guard let data = buildAnonymizedFlattenedPDFData(from: document, includeAnnotationAppearance: includeAnnotationAppearance) else {
            throw VellumFileError.invalidPDFData
        }
        try VellumFileSafety.atomicWriteValidatedPDF(data: data, to: destinationURL, allowedRoot: allowedRoot)
    }
}
