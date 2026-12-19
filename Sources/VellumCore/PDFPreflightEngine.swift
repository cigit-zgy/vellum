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
        var count = 0
        if hasMixedPageSizes { count += 1 }
        if annotationCount > 0 { count += 1 }
        if formFieldCount > 0 { count += 1 }
        if metadata.hasIdentifyingMetadata { count += 1 }
        return count
    }
}

/// Pre-submission PDF Preflight & Double-Blind Anonymize/Flatten exporter.
///
/// Formal Invariants:
/// - `inspect(document:)` is pure and never mutates the input `PDFDocument`.
/// - `buildAnonymizedFlattenedPDFData(from:)` preserves `pageCount` exactly, strips all interactive
///   `PDFAnnotation` objects (`annotationCount == 0`, `formFieldCount == 0`), and clears Author/Creator/Title/Subject/Keywords metadata.
/// - `exportAnonymizedFlattenedPDF(from:to:)` writes exclusively via `VellumFileSafety.atomicWriteValidatedPDF`.
public enum PDFPreflightEngine {
    public static func classifyPaperSize(widthPt: CGFloat, heightPt: CGFloat) -> String {
        let shortSide = min(widthPt, heightPt)
        let longSide = max(widthPt, heightPt)
        let orientation = widthPt > heightPt ? "Landscape" : "Portrait"

        func matches(_ s: CGFloat, _ l: CGFloat, tol: CGFloat = 5.0) -> Bool {
            abs(shortSide - s) <= tol && abs(longSide - l) <= tol
        }

        if matches(595.28, 841.89) { return "A4 (\(orientation))" }
        if matches(612.0, 792.0) { return "US Letter (\(orientation))" }
        if matches(612.0, 1008.0) { return "US Legal (\(orientation))" }
        if matches(841.89, 1190.55) { return "A3 (\(orientation))" }
        if matches(498.9, 708.66) { return "B5 (\(orientation))" }
        return "\(Int(widthPt.rounded()))×\(Int(heightPt.rounded())) pt"
    }

    public static func inspect(document: PDFDocument, fileSizeBytes: Int64 = 0) -> PDFPreflightReport {
        var groupsByKey: [String: (w: Int, h: Int, label: String, indices: [Int])] = [:]
        var orderedKeys: [String] = []
        var annotationCount = 0
        var formFieldCount = 0

        for idx in 0..<document.pageCount {
            guard let page = document.page(at: idx) else { continue }
            let box = page.bounds(for: .cropBox)
            let w = Int(box.width.rounded())
            let h = Int(box.height.rounded())
            let key = "\(w)x\(h)"
            if groupsByKey[key] == nil {
                orderedKeys.append(key)
                groupsByKey[key] = (w, h, classifyPaperSize(widthPt: box.width, heightPt: box.height), [idx])
            } else {
                groupsByKey[key]?.indices.append(idx)
            }

            for annot in page.annotations {
                let t = (annot.type ?? "").lowercased()
                if t == "widget" {
                    formFieldCount += 1
                } else if t != "link" {
                    annotationCount += 1
                }
            }
        }

        let groups = orderedKeys.compactMap { key -> PDFPageSizeGroup? in
            guard let entry = groupsByKey[key] else { return nil }
            return PDFPageSizeGroup(
                widthPoints: entry.w,
                heightPoints: entry.h,
                paperLabel: entry.label,
                pageIndices: entry.indices
            )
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

    /// Flattens every page into static PDF drawing commands and strips identifying metadata
    /// (Author, Creator, Title, Subject, Keywords) plus all interactive annotation/form objects.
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
            kCGPDFContextKeywords: ""
        ]
        guard let ctx = CGContext(consumer: consumer, mediaBox: nil, emptyMeta as CFDictionary) else {
            return nil
        }

        for idx in 0..<document.pageCount {
            guard let page = document.page(at: idx) else { continue }
            var box = page.bounds(for: .cropBox)
            let pageInfo: [CFString: Any] = [
                kCGPDFContextMediaBox: Data(bytes: &box, count: MemoryLayout<CGRect>.size)
            ]
            ctx.beginPDFPage(pageInfo as CFDictionary)
            let prevDisplays = page.displaysAnnotations
            page.displaysAnnotations = includeAnnotationAppearance
            page.draw(with: .cropBox, to: ctx)
            page.displaysAnnotations = prevDisplays
            ctx.endPDFPage()
        }
        ctx.closePDF()

        let data = mutableData as Data
        return VellumFileSafety.isValidPDFData(data) ? data : nil
    }

    /// Exports a flattened, anonymized PDF atomically using `VellumFileSafety`.
    public static func exportAnonymizedFlattenedPDF(
        from document: PDFDocument,
        to destinationURL: URL,
        includeAnnotationAppearance: Bool = true,
        allowedRoot: URL? = nil
    ) throws {
        guard let data = buildAnonymizedFlattenedPDFData(
            from: document,
            includeAnnotationAppearance: includeAnnotationAppearance
        ) else {
            throw VellumFileError.invalidPDFData
        }
        try VellumFileSafety.atomicWriteValidatedPDF(data: data, to: destinationURL, allowedRoot: allowedRoot)
    }
}
