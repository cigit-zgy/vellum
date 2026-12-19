import AppKit
import Foundation
import VellumCore

public struct SyncTeXLocation: Sendable {
    public let file: String
    public let line: Int
    public let column: Int
}

/// Fail-closed, environment-configurable Inverse SyncTeX lookup and editor launcher.
public enum SyncTeXService {
    private static let defaultSyncTeXFallbacks = [
        "/Library/TeX/texbin/synctex", "/opt/homebrew/bin/synctex", "/usr/local/bin/synctex", "/usr/bin/synctex"
    ]

    private struct EditorSpec: Sendable {
        let choice: SyncTeXEditorChoice
        let displayName: String
        let binaryName: String
        let fallbacks: [String]
        let usesGotoFlag: Bool
    }

    private static let editorSpecs: [EditorSpec] = [
        EditorSpec(choice: .cursor, displayName: "Cursor", binaryName: "cursor", fallbacks: [
            "/usr/local/bin/cursor", "/opt/homebrew/bin/cursor", "/Applications/Cursor.app/Contents/Resources/app/bin/cursor"
        ], usesGotoFlag: true),
        EditorSpec(choice: .vscode, displayName: "VS Code", binaryName: "code", fallbacks: [
            "/usr/local/bin/code", "/opt/homebrew/bin/code", "/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code"
        ], usesGotoFlag: true),
        EditorSpec(choice: .zed, displayName: "Zed", binaryName: "zed", fallbacks: [
            "/usr/local/bin/zed", "/opt/homebrew/bin/zed", "/Applications/Zed.app/Contents/MacOS/cli"
        ], usesGotoFlag: false),
    ]

    public static func inverseSearchAsync(
        pdfURL: URL,
        pageIndex: Int,
        pagePoint: NSPoint,
        pageHeight: CGFloat,
        timeoutSeconds: TimeInterval = 4.0
    ) async -> SyncTeXLocation? {
        guard let synctexBin = VellumFileSafety.resolveExecutable(
            named: "synctex",
            envOverrideKey: "VELLUM_SYNCTEX_BIN",
            fallbackPaths: defaultSyncTeXFallbacks
        ) else { return nil }

        let spec = "\(pageIndex + 1):\(Int(pagePoint.x.rounded())):\(Int(max(0, pageHeight - pagePoint.y).rounded())):\(pdfURL.path)"
        let baseDir = pdfURL.deletingLastPathComponent()
        guard let raw = await Task.detached(priority: .userInitiated, operation: {
            runSyncTeXBlocking(synctexBin: synctexBin, spec: spec, timeoutSeconds: timeoutSeconds)
        }).value,
        let safeURL = VellumFileSafety.validateSyncTeXSourcePath(raw.file, relativeTo: baseDir) else {
            return nil
        }
        return SyncTeXLocation(file: safeURL.path, line: raw.line, column: raw.column)
    }

    private static func runSyncTeXBlocking(synctexBin: String, spec: String, timeoutSeconds: TimeInterval) -> SyncTeXLocation? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: synctexBin)
        proc.arguments = ["edit", "-o", spec]
        let outPipe = Pipe(), errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        guard (try? proc.run()) != nil else { return nil }

        let readGroup = DispatchGroup()
        let lock = NSLock()
        nonisolated(unsafe) var outData = Data()

        readGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let d = outPipe.fileHandleForReading.readDataToEndOfFile()
            lock.withLock { outData = d }
            readGroup.leave()
        }
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            _ = errPipe.fileHandleForReading.readDataToEndOfFile()
            readGroup.leave()
        }

        let timeoutTimer = DispatchWorkItem { if proc.isRunning { proc.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeoutSeconds, execute: timeoutTimer)
        proc.waitUntilExit()
        timeoutTimer.cancel()
        _ = readGroup.wait(timeout: .now() + 1.0)

        guard let out = String(data: lock.withLock({ outData }), encoding: .utf8) else { return nil }
        var inputFile: String?, lineNum: Int?, colNum = 1
        for raw in out.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Input:") {
                inputFile = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("Line:") {
                lineNum = Int(line.dropFirst(5).trimmingCharacters(in: .whitespaces))
            } else if line.hasPrefix("Column:"), let c = Int(line.dropFirst(7).trimmingCharacters(in: .whitespaces)), c > 0 {
                colNum = c
            }
        }
        guard let file = inputFile, let line = lineNum else { return nil }
        return SyncTeXLocation(file: file, line: line, column: colNum)
    }

    @MainActor
    public static func openInEditor(_ loc: SyncTeXLocation, preferred: SyncTeXEditorChoice = .auto, english: Bool = false) -> String {
        let baseDir = URL(fileURLWithPath: loc.file).deletingLastPathComponent()
        guard let safeURL = VellumFileSafety.validateSyncTeXSourcePath(loc.file, relativeTo: baseDir) else {
            return english ? "Blocked unsafe SyncTeX source path" : "已拦截不安全的 SyncTeX 源码路径"
        }
        let target = "\(safeURL.path):\(loc.line):\(loc.column)"
        let name = safeURL.lastPathComponent

        if let customBin = VellumFileSafety.resolveExecutable(named: "", envOverrideKey: "VELLUM_EDITOR_BIN") {
            if launchProcess(executable: customBin, arguments: ["-g", target]) {
                return english ? "Jumped to \(name):\(loc.line)" : "已跳转 \(name):\(loc.line)"
            }
        }

        let candidates: [EditorSpec] = switch preferred {
        case .auto: editorSpecs
        case .system: []
        default: editorSpecs.filter { $0.choice == preferred }
        }

        for spec in candidates {
            if let bin = VellumFileSafety.resolveExecutable(named: spec.binaryName, fallbackPaths: spec.fallbacks),
               launchProcess(executable: bin, arguments: spec.usesGotoFlag ? ["-g", target] : [target]) {
                return english ? "Jumped to \(name):\(loc.line) (\(spec.displayName))" : "已跳转 \(name):\(loc.line)（\(spec.displayName)）"
            }
        }

        NSWorkspace.shared.open(safeURL)
        return english ? "Opened \(name) (line \(loc.line))" : "已打开 \(name)（第 \(loc.line) 行）"
    }

    private static func launchProcess(executable: String, arguments: [String]) -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        return (try? proc.run()) != nil
    }
}
