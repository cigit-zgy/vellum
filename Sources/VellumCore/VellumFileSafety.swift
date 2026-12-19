import Foundation
import PDFKit

/// Supported scientific document and graphic asset formats in Vellum.
public enum VellumDocumentKind: String, Sendable, Equatable, CaseIterable {
    case pdf, psd, svg, rasterImage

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

/// Typed fail-closed errors for Vellum path validation and atomic persistence.
public enum VellumFileError: Error, Equatable, LocalizedError {
    case emptyPath
    case pathTraversalDetected(String)
    case symlinkEscapeDetected(String)
    case unsupportedExtension(String)
    case invalidPDFData
    case atomicReplaceFailed(String)

    public var errorDescription: String? {
        switch self {
        case .emptyPath: return "File path is empty."
        case let .pathTraversalDetected(path): return "Blocked path traversal attempt: \(path)"
        case let .symlinkEscapeDetected(path): return "Blocked symlink escape outside allowed root: \(path)"
        case let .unsupportedExtension(ext): return "Unsupported file extension: .\(ext)"
        case .invalidPDFData: return "Refused to write invalid or empty PDF data."
        case let .atomicReplaceFailed(reason): return "Atomic file replacement failed: \(reason)"
        }
    }
}

/// Unified fail-closed path sandbox validator, CLI executable resolver, and atomic disk writer (SSOT).
public enum VellumFileSafety {
    private static let pdfMagicHeader = Data([0x25, 0x50, 0x44, 0x46, 0x2D]) // "%PDF-"
    public static let allowedSyncTeXSourceExtensions: Set<String> = [
        "tex", "sty", "cls", "bib", "bst", "ltx", "dtx", "ins", "typ", "md", "qmd", "rmd", "rnw", "txt"
    ]

    public static func validateTargetURL(
        _ url: URL,
        allowedExtensions: Set<String>,
        allowedRoot: URL? = nil
    ) throws -> (url: URL, ext: String) {
        guard url.isFileURL else { throw VellumFileError.emptyPath }
        let rawPath = url.path
        guard !rawPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw VellumFileError.emptyPath
        }
        if rawPath.split(separator: "/").contains("..") {
            throw VellumFileError.pathTraversalDetected(rawPath)
        }
        let ext = url.pathExtension.lowercased()
        guard allowedExtensions.contains(ext) else {
            throw VellumFileError.unsupportedExtension(ext)
        }

        let parentDir = url.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
        let parentResolved = parentDir.appendingPathComponent(url.lastPathComponent)
        var resolved = parentResolved.resolvingSymlinksInPath()
        if let symDest = try? FileManager.default.destinationOfSymbolicLink(atPath: parentResolved.path) {
            let symTarget = symDest.hasPrefix("/") ? URL(fileURLWithPath: symDest) : parentDir.appendingPathComponent(symDest)
            resolved = symTarget.standardizedFileURL.resolvingSymlinksInPath()
        }

        if let root = allowedRoot {
            let resolvedRoot = root.standardizedFileURL.resolvingSymlinksInPath()
            let prefix = resolvedRoot.path.hasSuffix("/") ? resolvedRoot.path : resolvedRoot.path + "/"
            guard resolved.path == resolvedRoot.path || resolved.path.hasPrefix(prefix) else {
                throw VellumFileError.symlinkEscapeDetected(url.lastPathComponent)
            }
        }
        return (resolved, ext)
    }

    public static func validateDocumentURL(_ url: URL, allowedRoot: URL? = nil) throws -> (url: URL, kind: VellumDocumentKind) {
        let (resolved, ext) = try validateTargetURL(url, allowedExtensions: VellumDocumentKind.supportedExtensions, allowedRoot: allowedRoot)
        guard let kind = VellumDocumentKind.from(extension: ext) else { throw VellumFileError.unsupportedExtension(ext) }
        return (resolved, kind)
    }

    public static func validatePDFURL(_ url: URL, allowedRoot: URL? = nil) throws -> URL {
        try validateTargetURL(url, allowedExtensions: ["pdf"], allowedRoot: allowedRoot).url
    }

    /// Fail-closed validation for `.synctex.gz` inverse-search paths: blocks `..` traversal, directories,
    /// and non-manuscript extensions (e.g. `.app`, `.command`, `.sh`, `.pkg`) before opening in an editor.
    public static func validateSyncTeXSourcePath(_ rawPath: String, relativeTo baseDir: URL) -> URL? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.split(separator: "/").contains("..") else { return nil }
        let candidate = trimmed.hasPrefix("/")
            ? URL(fileURLWithPath: trimmed)
            : baseDir.appendingPathComponent(trimmed)
        guard let (resolved, _) = try? validateTargetURL(candidate.standardizedFileURL, allowedExtensions: allowedSyncTeXSourceExtensions) else {
            return nil
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDir), !isDir.boolValue else {
            return nil
        }
        return resolved
    }

    /// Resolves an external CLI binary via environment override -> `$PATH` -> standard fallback paths without hardcoding.
    public static func resolveExecutable(
        named binaryName: String,
        envOverrideKey: String? = nil,
        fallbackPaths: [String] = [],
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        let fm = FileManager.default
        if let key = envOverrideKey, let override = environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty, fm.isExecutableFile(atPath: override) {
            return override
        }
        if let pathEnv = environment["PATH"] {
            for dir in pathEnv.split(separator: ":") where !dir.isEmpty {
                let candidate = "\(dir)/\(binaryName)"
                if fm.isExecutableFile(atPath: candidate) { return candidate }
            }
        }
        return fallbackPaths.first(where: { fm.isExecutableFile(atPath: $0) })
    }

    public static func isValidPDFData(_ data: Data) -> Bool {
        guard data.count >= pdfMagicHeader.count,
              data.prefix(pdfMagicHeader.count) == pdfMagicHeader,
              let parsed = PDFDocument(data: data),
              parsed.pageCount > 0 else { return false }
        return true
    }

    public static func atomicWriteValidatedBytes(
        _ data: Data,
        allowedExtensions: Set<String>,
        to destinationURL: URL,
        allowedRoot: URL? = nil
    ) throws {
        let (validatedTarget, ext) = try validateTargetURL(destinationURL, allowedExtensions: allowedExtensions, allowedRoot: allowedRoot)
        let fm = FileManager.default
        let stagingURL = validatedTarget.deletingLastPathComponent()
            .appendingPathComponent(".vellum-stage-\(UUID().uuidString).\(ext)")
        defer {
            if fm.fileExists(atPath: stagingURL.path) { try? fm.removeItem(at: stagingURL) }
        }
        do {
            try data.write(to: stagingURL, options: .withoutOverwriting)
            let writtenSize = ((try fm.attributesOfItem(atPath: stagingURL.path))[.size] as? NSNumber)?.intValue ?? -1
            guard writtenSize == data.count else {
                throw VellumFileError.atomicReplaceFailed("Staged size mismatch (\(writtenSize) != \(data.count))")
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

    public static func atomicWriteValidatedPDF(data: Data, to destinationURL: URL, allowedRoot: URL? = nil) throws {
        _ = try validatePDFURL(destinationURL, allowedRoot: allowedRoot)
        guard isValidPDFData(data) else { throw VellumFileError.invalidPDFData }
        try atomicWriteValidatedBytes(data, allowedExtensions: ["pdf"], to: destinationURL, allowedRoot: allowedRoot)
    }

    public static func atomicWriteValidatedDocument(_ document: PDFDocument, to destinationURL: URL, allowedRoot: URL? = nil) throws {
        _ = try validatePDFURL(destinationURL, allowedRoot: allowedRoot)
        guard document.pageCount > 0, let data = document.dataRepresentation() else { throw VellumFileError.invalidPDFData }
        try atomicWriteValidatedPDF(data: data, to: destinationURL, allowedRoot: allowedRoot)
    }

    public static func atomicWriteUTF8Text(
        _ text: String,
        allowedExtensions: Set<String> = ["md", "markdown", "txt"],
        to destinationURL: URL,
        allowedRoot: URL? = nil
    ) throws {
        try atomicWriteValidatedBytes(Data(text.utf8), allowedExtensions: allowedExtensions, to: destinationURL, allowedRoot: allowedRoot)
    }
}
