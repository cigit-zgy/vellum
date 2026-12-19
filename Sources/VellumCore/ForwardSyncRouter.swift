import Foundation

/// Parsed and security-validated `vellum://` deep link for LaTeX forward sync and file opening.
public enum VellumDeepLink: Equatable, Sendable {
    /// `vellum://sync?file=/abs/paper.pdf&page=5&line=120&column=1`
    case sync(fileURL: URL, page: Int, line: Int?, column: Int?)
    /// `vellum://open?file=/abs/figure.psd&page=1`
    case open(fileURL: URL, kind: VellumDocumentKind, page: Int?)
}

public enum ForwardSyncError: Error, Equatable, LocalizedError {
    case invalidScheme(String)
    case unsupportedHost(String)
    case missingFileParameter
    case invalidPageNumber(String)
    case invalidLineNumber(String)
    case unsafeFileURL(VellumFileError)

    public var errorDescription: String? {
        switch self {
        case let .invalidScheme(scheme):
            return "Unsupported URL scheme: \(scheme)"
        case let .unsupportedHost(host):
            return "Unsupported vellum:// action: \(host)"
        case .missingFileParameter:
            return "Missing required 'file' query parameter."
        case let .invalidPageNumber(raw):
            return "Invalid 1-based page number: \(raw)"
        case let .invalidLineNumber(raw):
            return "Invalid 1-based line/column number: \(raw)"
        case let .unsafeFileURL(err):
            return err.localizedDescription
        }
    }
}

/// Fail-closed parser for `vellum://sync` and `vellum://open` deep links.
///
/// Formal Invariants:
/// - Only `vellum` scheme and hosts `sync` / `open` are accepted.
/// - Every `file` path passes through `VellumFileSafety` (blocking `..`, unsupported extensions, and symlink escapes).
/// - All page/line/column numbers are strictly positive 1-based integers (`>= 1`).
public enum ForwardSyncRouter {
    public static func parse(url: URL, allowedRoot: URL? = nil) throws -> VellumDeepLink {
        let scheme = (url.scheme ?? "").lowercased()
        guard scheme == "vellum" else {
            throw ForwardSyncError.invalidScheme(scheme)
        }
        let host = (url.host ?? "").lowercased()
        guard host == "sync" || host == "open" else {
            throw ForwardSyncError.unsupportedHost(host)
        }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw ForwardSyncError.missingFileParameter
        }
        let queryItems = components.queryItems ?? []
        func value(for name: String) -> String? {
            queryItems.first(where: { $0.name.lowercased() == name })?.value
        }

        guard let rawFile = value(for: "file")?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawFile.isEmpty else {
            throw ForwardSyncError.missingFileParameter
        }
        let candidateURL = URL(fileURLWithPath: rawFile)

        let parsedPage: Int?
        if let rawPage = value(for: "page") {
            guard let p = Int(rawPage), p >= 1 else {
                throw ForwardSyncError.invalidPageNumber(rawPage)
            }
            parsedPage = p
        } else {
            parsedPage = nil
        }

        let parsedLine: Int?
        if let rawLine = value(for: "line") {
            guard let l = Int(rawLine), l >= 1 else {
                throw ForwardSyncError.invalidLineNumber(rawLine)
            }
            parsedLine = l
        } else {
            parsedLine = nil
        }

        let parsedColumn: Int?
        if let rawCol = value(for: "column") {
            guard let c = Int(rawCol), c >= 1 else {
                throw ForwardSyncError.invalidLineNumber(rawCol)
            }
            parsedColumn = c
        } else {
            parsedColumn = nil
        }

        if host == "sync" {
            let safePDF: URL
            do {
                safePDF = try VellumFileSafety.validatePDFURL(candidateURL, allowedRoot: allowedRoot)
            } catch let err as VellumFileError {
                throw ForwardSyncError.unsafeFileURL(err)
            }
            return .sync(
                fileURL: safePDF,
                page: parsedPage ?? 1,
                line: parsedLine,
                column: parsedColumn
            )
        } else {
            let validated: (url: URL, kind: VellumDocumentKind)
            do {
                validated = try VellumFileSafety.validateDocumentURL(candidateURL, allowedRoot: allowedRoot)
            } catch let err as VellumFileError {
                throw ForwardSyncError.unsafeFileURL(err)
            }
            return .open(fileURL: validated.url, kind: validated.kind, page: parsedPage)
        }
    }
}
