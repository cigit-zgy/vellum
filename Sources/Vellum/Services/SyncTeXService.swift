import AppKit
import Foundation
import PDFKit

/// Inverse SyncTeX lookup (Cmd+Shift+Click on a PDF page -> open source file at exact line).
public enum SyncTeXService {
    public struct Location: Sendable {
        public let file: String
        public let line: Int
        public let column: Int
    }

    public static func inverseSearch(pdfURL: URL, pageIndex: Int, pagePoint: NSPoint, pageHeight: CGFloat) -> Location? {
        // Check whether a companion .synctex.gz or .synctex exists next to the PDF
        let base = pdfURL.deletingPathExtension()
        let gz = URL(fileURLWithPath: base.path + ".synctex.gz")
        let plain = URL(fileURLWithPath: base.path + ".synctex")
        guard FileManager.default.fileExists(atPath: gz.path) || FileManager.default.fileExists(atPath: plain.path) else {
            return nil
        }

        guard let synctexBin = findSyncTeXBinary() else {
            return nil
        }

        // SyncTeX coordinates: 1-based page, origin at TOP-LEFT of page (PDFKit is bottom-left)
        let pageNum = pageIndex + 1
        let x = pagePoint.x
        let y = max(0, pageHeight - pagePoint.y)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: synctexBin)
        proc.arguments = ["edit", "-o", "\(pageNum):\(Int(x.rounded())):\(Int(y.rounded())):\(pdfURL.path)"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()

        do {
            try proc.run()
            proc.waitUntilExit()
        } catch {
            return nil
        }

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        guard let output = String(data: data, encoding: .utf8) else { return nil }

        var inputFile: String?
        var lineNum: Int?
        var colNum = 1

        for rawLine in output.components(separatedBy: .newlines) {
            if rawLine.hasPrefix("Input:") {
                inputFile = String(rawLine.dropFirst("Input:".count)).trimmingCharacters(in: .whitespaces)
            } else if rawLine.hasPrefix("Line:") {
                lineNum = Int(rawLine.dropFirst("Line:".count).trimmingCharacters(in: .whitespaces))
            } else if rawLine.hasPrefix("Column:") {
                colNum = max(1, Int(rawLine.dropFirst("Column:".count).trimmingCharacters(in: .whitespaces)) ?? 1)
            }
        }

        guard let file = inputFile, let line = lineNum, line > 0 else { return nil }
        return Location(file: file, line: line, column: colNum)
    }

    @MainActor
    public static func openInEditor(_ loc: Location) -> String {
        let candidates: [(String, String, [String])] = [
            ("Cursor", "/usr/local/bin/cursor", ["-g", "\(loc.file):\(loc.line):\(loc.column)"]),
            ("Cursor", "/Applications/Cursor.app/Contents/Resources/app/bin/cursor", ["-g", "\(loc.file):\(loc.line):\(loc.column)"]),
            ("VS Code", "/usr/local/bin/code", ["-g", "\(loc.file):\(loc.line):\(loc.column)"]),
            ("VS Code", "/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code", ["-g", "\(loc.file):\(loc.line):\(loc.column)"]),
            ("Zed", "/usr/local/bin/zed", ["\(loc.file):\(loc.line):\(loc.column)"]),
        ]
        for (name, path, args) in candidates {
            if FileManager.default.isExecutableFile(atPath: path) {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: path)
                proc.arguments = args
                if (try? proc.run()) != nil {
                    let fname = URL(fileURLWithPath: loc.file).lastPathComponent
                    return "SyncTeX → \(name): \(fname):\(loc.line)"
                }
            }
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: loc.file))
        let fname = URL(fileURLWithPath: loc.file).lastPathComponent
        return "SyncTeX → \(fname):\(loc.line)"
    }

    private static func findSyncTeXBinary() -> String? {
        let paths = [
            "/Library/TeX/texbin/synctex",
            "/opt/homebrew/bin/synctex",
            "/usr/local/bin/synctex",
            "/usr/bin/synctex",
        ]
        return paths.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}
