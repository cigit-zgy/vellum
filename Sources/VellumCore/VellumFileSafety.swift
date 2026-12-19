import Foundation
import PDFKit

/// Supported scientific document and asset formats in Vellum.
public enum VellumDocumentKind: String, Sendable, Equatable, CaseIterable {
    case pdf
    case psd
    case svg
    case rasterImage

    public static let supportedExtensions: Set<String> = [
        "pdf", "psd", "svg", "tif", "tiff", "png", "jpg", "jpeg", "webp"
    ]

    public static func from(extension ext: String) -> VellumDocumentKind? {
        switch ext.lowercased() {
        case "pdf": return .pdf
        case "psd": return .psd
        case "svg": return .svg
        case "tif", "tiff", "png", "jpg", "jpeg", "webp": return .rasterImage
        default: return nil
        }
    }

    public static func from(url: URL) -> VellumDocumentKind? {
        from(extension: url.pathExtension)
    }
}

/// Typed fail-closed errors for Vellum file validation and atomic persistence.
public enum VellumFileError: Error, Equatable, LocalizedError {
    case emptyPath
    case pathTraversalDetected(String)
    case symlinkEscapeDetected(String)
    case unsupportedExtension(String)
    case invalidPDFData
    case atomicReplaceFailed(String)

    public var errorDescription: String? {
        switch self {
        case .emptyPath:
            return "File path is empty."
        case let .pathTraversalDetected(path):
            return "Blocked path traversal attempt: \(path)"
        case let .symlinkEscapeDetected(path):
            return "Blocked symlink escape outside allowed root: \(path)"
        case let .unsupportedExtension(ext):
            return "Unsupported file extension: .\(ext)"
        case .invalidPDFData:
            return "Refused to write invalid or empty PDF data."
        case let .atomicReplaceFailed(reason):
            return "Atomic file replacement failed: \(reason)"
        }
    }
}

/// Fail-closed path validation and atomic PDF persistence.
/// Guarantees:
/// 1. Rejects path traversal (`..`), unsupported extensions, and symlink escapes outside `allowedRoot`.
/// 2. Validates PDF payload (`%PDF-` header + parseable `PDFDocument` with `pageCount > 0`) BEFORE touching disk.
/// 3. Stages to a sibling temp file and atomically swaps via `replaceItemAt`; on any error, cleans staging and leaves original untouched.
public enum VellumFileSafety {
    private static let pdfMagicHeader = Data([0x25, 0x50, 0x44, 0x46, 0x2D]) // "%PDF-"

    /// Validates any supported Vellum document/asset URL fail-closed.
    /// Returns the resolved canonical file URL and its `VellumDocumentKind`.
    public static func validateDocumentURL(
        _ url: URL,
        allowedRoot: URL? = nil
    ) throws -> (url: URL, kind: VellumDocumentKind) {
        guard url.isFileURL else {
            throw VellumFileError.emptyPath
        }
        let rawPath = url.path
        guard !rawPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw VellumFileError.emptyPath
        }
        // Inspect raw path components before standardization so `..` cannot sneak through.
        let rawComponents = rawPath.split(separator: "/").map(String.init)
        if rawComponents.contains("..") {
            throw VellumFileError.pathTraversalDetected(rawPath)
        }
        let ext = url.pathExtension.lowercased()
        guard let kind = VellumDocumentKind.from(extension: ext) else {
            throw VellumFileError.unsupportedExtension(ext)
        }

        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        if let root = allowedRoot {
            let resolvedRoot = root.standardizedFileURL.resolvingSymlinksInPath()
            let rootPrefix = resolvedRoot.path.hasSuffix("/") ? resolvedRoot.path : resolvedRoot.path + "/"
            guard resolved.path == resolvedRoot.path || resolved.path.hasPrefix(rootPrefix) else {
                throw VellumFileError.symlinkEscapeDetected(url.lastPathComponent)
            }
        }
        return (resolved, kind)
    }

    /// Validates an external or target PDF URL fail-closed.
    /// Returns the resolved canonical file URL on success.
    public static func validatePDFURL(_ url: URL, allowedRoot: URL? = nil) throws -> URL {
        let (resolved, kind) = try validateDocumentURL(url, allowedRoot: allowedRoot)
        guard kind == .pdf else {
            throw VellumFileError.unsupportedExtension(url.pathExtension.lowercased())
        }
        return resolved
    }

    /// Validates raw PDF bytes without side effects.
    public static func isValidPDFData(_ data: Data) -> Bool {
        guard data.count >= pdfMagicHeader.count,
              data.prefix(pdfMagicHeader.count) == pdfMagicHeader else {
            return false
        }
        guard let parsed = PDFDocument(data: data), parsed.pageCount > 0 else {
            return false
        }
        return true
    }

    /// Fail-closed atomic PDF write: validate URL -> validate PDF bytes -> stage sibling file -> verify staged -> atomic swap.
    public static func atomicWriteValidatedPDF(
        data: Data,
        to destinationURL: URL,
        allowedRoot: URL? = nil
    ) throws {
        let validatedTarget = try validatePDFURL(destinationURL, allowedRoot: allowedRoot)
        guard isValidPDFData(data) else {
            throw VellumFileError.invalidPDFData
        }

        let fm = FileManager.default
        let parentDir = validatedTarget.deletingLastPathComponent()
        let stagingURL = parentDir.appendingPathComponent(".vellum-stage-\(UUID().uuidString).pdf")

        defer {
            if fm.fileExists(atPath: stagingURL.path) {
                try? fm.removeItem(at: stagingURL)
            }
        }

        do {
            try data.write(to: stagingURL, options: .withoutOverwriting)
            let attrs = try fm.attributesOfItem(atPath: stagingURL.path)
            let writtenSize = (attrs[.size] as? NSNumber)?.intValue ?? -1
            guard writtenSize == data.count else {
                throw VellumFileError.atomicReplaceFailed("Staged file size mismatch (\(writtenSize) != \(data.count))")
            }

            if fm.fileExists(atPath: validatedTarget.path) {
                _ = try fm.replaceItemAt(validatedTarget, withItemAt: stagingURL)
            } else {
                try fm.moveItem(at: stagingURL, to: validatedTarget)
            }
        } catch let err as VellumFileError {
            throw err
        } catch {
            throw VellumFileError.atomicReplaceFailed(error.localizedDescription)
        }
    }
}
