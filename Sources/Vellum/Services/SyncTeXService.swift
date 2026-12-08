import AppKit
import Foundation

public struct SyncTeXLocation: Sendable {
    public let file: String
    public let line: Int
    public let column: Int
}

/// Non-blocking async Inverse SyncTeX lookup with stdout/stderr draining and timeout protection.
public enum SyncTeXService {
    private static let synctexCandidates = [
        "/Library/TeX/texbin/synctex",
        "/opt/homebrew/bin/synctex",
        "/usr/local/bin/synctex",
        "/usr/bin/synctex"
    ]

    public static func inverseSearchAsync(
        pdfURL: URL,
        pageIndex: Int,
        pagePoint: NSPoint,
        pageHeight: CGFloat,
        timeoutSeconds: TimeInterval = 4.0
    ) async -> SyncTeXLocation? {
        guard let synctexBin = synctexCandidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            return nil
        }

        let page1 = pageIndex + 1
        let x = Int(pagePoint.x.rounded())
        let y = Int(max(0, pageHeight - pagePoint.y).rounded())
        let spec = "\(page1):\(x):\(y):\(pdfURL.path)"

        let baseDir = pdfURL.deletingLastPathComponent()
        let raw = await Task.detached(priority: .userInitiated) {
            runSyncTeXBlocking(synctexBin: synctexBin, spec: spec, timeoutSeconds: timeoutSeconds)
        }.value
        guard let raw else { return nil }
        // latexmk / -output-directory builds report paths like "./main.tex" relative to the PDF.
        guard !raw.file.hasPrefix("/") else { return raw }
        let resolved = URL(fileURLWithPath: raw.file, relativeTo: baseDir).standardizedFileURL.path
        return SyncTeXLocation(file: resolved, line: raw.line, column: raw.column)
    }

    private static func runSyncTeXBlocking(
        synctexBin: String,
        spec: String,
        timeoutSeconds: TimeInterval
    ) -> SyncTeXLocation? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: synctexBin)
        proc.arguments = ["edit", "-o", spec]

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        do {
            try proc.run()
        } catch {
            return nil
        }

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

        let timeoutTimer = DispatchWorkItem {
            if proc.isRunning {
                proc.terminate()
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeoutSeconds, execute: timeoutTimer)

        proc.waitUntilExit()
        timeoutTimer.cancel()
        _ = readGroup.wait(timeout: .now() + 1.0)

        let rawData = lock.withLock { outData }
        guard let out = String(data: rawData, encoding: .utf8) else { return nil }

        var inputFile: String?
        var lineNum: Int?
        var colNum = 1

        for raw in out.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Input:") {
                inputFile = String(line.dropFirst("Input:".count)).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("Line:") {
                lineNum = Int(line.dropFirst("Line:".count).trimmingCharacters(in: .whitespaces))
            } else if line.hasPrefix("Column:") {
                if let c = Int(line.dropFirst("Column:".count).trimmingCharacters(in: .whitespaces)), c > 0 {
                    colNum = c
                }
            }
        }

        guard let file = inputFile, let lineNumber = lineNum else { return nil }
        return SyncTeXLocation(file: file, line: lineNumber, column: colNum)
    }

    @MainActor
    public static func openInEditor(
        _ loc: SyncTeXLocation,
        preferred: SyncTeXEditorChoice = .auto,
        english: Bool = false
    ) -> String {
        let target = "\(loc.file):\(loc.line):\(loc.column)"
        let name = URL(fileURLWithPath: loc.file).lastPathComponent

        let cursorBins = ["/usr/local/bin/cursor", "/opt/homebrew/bin/cursor", "/Applications/Cursor.app/Contents/Resources/app/bin/cursor"]
        let codeBins = ["/usr/local/bin/code", "/opt/homebrew/bin/code", "/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code"]
        let zedBins = ["/usr/local/bin/zed", "/opt/homebrew/bin/zed", "/Applications/Zed.app/Contents/MacOS/cli"]

        func launchCLI(_ candidates: [String], args: [String], editorName: String) -> String? {
            guard let bin = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
                return nil
            }
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: bin)
            proc.arguments = args
            try? proc.run()
            return english
                ? "Jumped to \(name):\(loc.line) (\(editorName))"
                : "已跳转 \(name):\(loc.line)（\(editorName)）"
        }

        switch preferred {
        case .cursor:
            if let msg = launchCLI(cursorBins, args: ["-g", target], editorName: "Cursor") { return msg }
        case .vscode:
            if let msg = launchCLI(codeBins, args: ["-g", target], editorName: "VS Code") { return msg }
        case .zed:
            if let msg = launchCLI(zedBins, args: [target], editorName: "Zed") { return msg }
        case .system:
            break
        case .auto:
            if let msg = launchCLI(cursorBins, args: ["-g", target], editorName: "Cursor") { return msg }
            if let msg = launchCLI(codeBins, args: ["-g", target], editorName: "VS Code") { return msg }
            if let msg = launchCLI(zedBins, args: [target], editorName: "Zed") { return msg }
        }

        NSWorkspace.shared.open(URL(fileURLWithPath: loc.file))
        return english
            ? "Opened \(name) (line \(loc.line))"
            : "已打开 \(name)（第 \(loc.line) 行）"
    }
}
