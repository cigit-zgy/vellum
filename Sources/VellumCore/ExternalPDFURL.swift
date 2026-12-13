import Foundation

// MARK: - Fail-Closed External PDF URL Normalization & Pure Window Routing Decision

public enum ExternalPDFURL {
    /// Resolves file-reference URLs (`file:///.file/id=...` from macOS Dock / LSSharedFileList)
    /// into concrete standardized file-path URLs and rejects any non-PDF or non-file URL.
    public static func normalize(_ url: URL) -> URL? {
        guard url.isFileURL else { return nil }
        let nsURL = url as NSURL
        let resolved: URL = nsURL.isFileReferenceURL() ? (nsURL.filePathURL ?? url) : url
        let pathURL = resolved.standardizedFileURL
        guard pathURL.pathExtension.lowercased() == "pdf" else { return nil }
        return pathURL
    }

    public static func canonicalPath(of url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }
}

/// Pure, deterministic routing decision for opening an external PDF URL (Dock, Finder, Open Panel).
public enum ExternalOpenDecision: Equatable, Sendable {
    case missingFile
    case focusExisting
    case openInCurrentWindow
    case openNewWindow
    case deferUntilReady
}

public enum WindowRoutePlanner {
    /// Single source of truth for external PDF open routing:
    /// 1. Missing file -> fail-closed `.missingFile`
    /// 2. Already open in any window/tab -> `.focusExisting`
    /// 3. Active reader window exists -> `.openInCurrentWindow` (as new tab or filling blank tab)
    /// 4. No reader window open & scene opener bound -> `.openNewWindow`
    /// 5. Otherwise -> `.deferUntilReady`
    public static func decideOpen(
        fileExists: Bool,
        alreadyOpen: Bool,
        hasActiveWindow: Bool,
        canSpawnWindow: Bool
    ) -> ExternalOpenDecision {
        guard fileExists else { return .missingFile }
        if alreadyOpen { return .focusExisting }
        if hasActiveWindow { return .openInCurrentWindow }
        if canSpawnWindow { return .openNewWindow }
        return .deferUntilReady
    }

    /// True iff a newly registered window is a redundant macOS state-restored blank window spawned
    /// alongside a cold-launch document window (`requestID == nil`, empty, no pending URLs).
    public static func shouldDismissStrayRestoredWindow(
        hasRequestID: Bool,
        hasDocument: Bool,
        hasPendingURLs: Bool,
        hasOtherWindowOrPendingDocumentRequest: Bool
    ) -> Bool {
        !hasRequestID && !hasDocument && !hasPendingURLs && hasOtherWindowOrPendingDocumentRequest
    }
}
