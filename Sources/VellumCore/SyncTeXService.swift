import AppKit
import Foundation

public struct SyncTeXLocation: Equatable, Sendable {
    public let file: String
    public let line: Int
    public let column: Int

    public init(file: String, line: Int, column: Int) {
        self.file = file
        self.line = line
        self.column = column
    }
}

/// Non-blocking async Inverse SyncTeX lookup with table-driven editor dispatch and PATH discovery.
public enum SyncTeXService {
    private struct EditorSpec: Sendable {
        let choice: SyncTeXEditorChoice
        let displayName: String
        let cliName: String
        let extraCandidates: [String]
        let args: @Sendable (String) -> [String]
    }

    private static let editorTable: [EditorSpec] = [
        EditorSpec(
            choice: .cursor,
            displayName: "Cursor",
            cliName: "cursor",
            extraCandidates: ["/Applications/Cursor.app/Contents/Resources/app/bin/cursor"],
            args: { ["-g", $0] }
        ),
        EditorSpec(
            choice: .vscode,
            displayName: "VS Code",
            cliName: "code",
            extraCandidates: ["/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code"],
            args: { ["-g", $0] }
        ),
        EditorSpec(
            choice: .zed,
            displayName: "Zed",
            cliName: "zed",
            extraCandidates: ["/Applications/Zed.app/Contents/MacOS/cli"],
            args: { [$0] }
        )
    ]

    private static let standardBinDirs = ["/Library/TeX/texbin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]

    public static func resolveExecutable(named name: String, extraCandidates: [String] = []) -> String? {
        let envDirs = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":")
            .map(String.init)
        var candidates: [String] = []
        for dir in envDirs + standardBinDirs where !dir.isEmpty {
            candidates.append((dir as NSString).appendingPathComponent(name))
        }
        candidates.append(contentsOf: extraCandidates)
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Pure parser for `synctex edit -o` output, resolving relative paths against `baseDir`.
    public static func parseOutput(_ output: String, relativeTo baseDir: URL) -> SyncTeXLocation? {
        var inputFile: String?
        var lineNum: Int?
        var colNum = 1
        for raw in output.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Input:") {
                inputFile = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("Line:") {
                lineNum = Int(line.dropFirst(5).trimmingCharacters(in: .whitespaces))
            } else if line.hasPrefix("Column:"),
                      let c = Int(line.dropFirst(7).trimmingCharacters(in: .whitespaces)), c > 0 {
                colNum = c
            }
        }
        guard let file = inputFile, !file.isEmpty, let lineNumber = lineNum, lineNumber > 0 else { return nil }
        let dirBase = URL(fileURLWithPath: baseDir.path, isDirectory: true)
        let resolved = file.hasPrefix("/")
            ? file
            : URL(fileURLWithPath: file, relativeTo: dirBase).standardizedFileURL.path
        return SyncTeXLocation(file: resolved, line: lineNumber, column: colNum)
    }

    public static func inverseSearchAsync(
        pdfURL: URL,
        pageIndex: Int,
        pagePoint: NSPoint,
        pageHeight: CGFloat,
        timeoutSeconds: TimeInterval = 4.0
    ) async -> SyncTeXLocation? {
        guard let synctexBin = resolveExecutable(named: "synctex") else { return nil }
        let spec = "\(pageIndex + 1):\(Int(pagePoint.x.rounded())):\(Int(max(0, pageHeight - pagePoint.y).rounded())):\(pdfURL.path)"
        let baseDir = pdfURL.deletingLastPathComponent()
        return await Task.detached(priority: .userInitiated) {
            runSyncTeXBlocking(synctexBin: synctexBin, spec: spec, baseDir: baseDir, timeoutSeconds: timeoutSeconds)
        }.value
    }

    private static func runSyncTeXBlocking(
        synctexBin: String,
        spec: String,
        baseDir: URL,
        timeoutSeconds: TimeInterval
    ) -> SyncTeXLocation? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: synctexBin)
        proc.arguments = ["edit", "-o", spec]
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        guard (try? proc.run()) != nil else { return nil }

        let group = DispatchGroup()
        let lock = NSLock()
        nonisolated(unsafe) var outData = Data()
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let d = outPipe.fileHandleForReading.readDataToEndOfFile()
            lock.withLock { outData = d }
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            _ = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        let timer = DispatchWorkItem { if proc.isRunning { proc.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeoutSeconds, execute: timer)
        proc.waitUntilExit()
        timer.cancel()
        _ = group.wait(timeout: .now() + 1.0)

        guard let out = String(data: lock.withLock { outData }, encoding: .utf8) else { return nil }
        return parseOutput(out, relativeTo: baseDir)
    }

    @MainActor
    public static func openInEditor(
        _ loc: SyncTeXLocation,
        preferred: SyncTeXEditorChoice = HotReloadPolicy.editor,
        english: Bool = false
    ) -> String {
        let target = "\(loc.file):\(loc.line):\(loc.column)"
        let name = URL(fileURLWithPath: loc.file).lastPathComponent
        let candidates: [EditorSpec] = {
            switch preferred {
            case .auto: return editorTable
            case .system: return []
            default: return editorTable.filter { $0.choice == preferred }
            }
        }()
        for spec in candidates {
            if let bin = resolveExecutable(named: spec.cliName, extraCandidates: spec.extraCandidates) {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: bin)
                proc.arguments = spec.args(target)
                if (try? proc.run()) != nil {
                    return english
                        ? "Jumped to \(name):\(loc.line) (\(spec.displayName))"
                        : "已跳转 \(name):\(loc.line)（\(spec.displayName)）"
                }
            }
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: loc.file))
        return english ? "Opened \(name) (line \(loc.line))" : "已打开 \(name)（第 \(loc.line) 行）"
    }
}
