import Foundation
import PDFKit

/// Watches a PDF file AND its parent directory so both in-place overwrites (pdflatex/xelatex)
/// and atomic temporary-file renames (typst/pandoc/quarto) reliably trigger a debounced reload
/// once the new PDF is completely written on disk, while ignoring Vellum's own annotation saves.
public final class PDFFileWatcher: @unchecked Sendable {
    private let fileURL: URL
    private let onReload: @Sendable () -> Void
    private let debounceProvider: @Sendable () -> TimeInterval
    private let enabledProvider: @Sendable () -> Bool
    private let queue = DispatchQueue(label: "local.vellum.filewatcher", qos: .utility)

    private var dirSource: DispatchSourceFileSystemObject?
    private var fileSource: DispatchSourceFileSystemObject?
    private var dirFD: Int32 = -1
    private var fileFD: Int32 = -1
    private var debounceWork: DispatchWorkItem?
    private var lastSignature: FileSignature?
    private var suppressedUntil: Date = .distantPast

    private struct FileSignature: Equatable {
        let modTime: TimeInterval
        let size: UInt64
        let inode: UInt64
    }

    public init(
        url: URL,
        debounceProvider: @escaping @Sendable () -> TimeInterval = { 0.25 },
        enabledProvider: @escaping @Sendable () -> Bool = { true },
        onReload: @escaping @Sendable () -> Void
    ) {
        self.fileURL = url.standardizedFileURL
        self.debounceProvider = debounceProvider
        self.enabledProvider = enabledProvider
        self.onReload = onReload
    }

    deinit {
        stop()
    }

    public func start() {
        queue.async { [weak self] in
            guard let self else { return }
            self.lastSignature = self.readSignature()
            self.attachDirectoryWatcher()
            self.attachFileWatcher()
        }
    }

    public func stop() {
        queue.sync {
            debounceWork?.cancel()
            debounceWork = nil
            fileSource?.cancel()
            fileSource = nil
            dirSource?.cancel()
            dirSource = nil
        }
    }

    /// Suppresses hot-reload callbacks briefly while Vellum writes annotations back to disk,
    /// then refreshes the recorded file signature so self-writes never trigger a reload.
    public func suppressSelfWrite(duration: TimeInterval = 1.4) {
        queue.sync {
            suppressedUntil = Date().addingTimeInterval(duration)
            debounceWork?.cancel()
            debounceWork = nil
        }
    }

    public func syncSignatureAfterSelfWrite() {
        queue.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self else { return }
            if let sig = self.readSignature() {
                let inodeChanged = self.lastSignature?.inode != sig.inode
                self.lastSignature = sig
                if inodeChanged {
                    self.attachFileWatcher()
                }
            }
        }
    }

    private func attachDirectoryWatcher() {
        let dirURL = fileURL.deletingLastPathComponent()
        let fd = open(dirURL.path, O_EVTONLY)
        guard fd >= 0 else { return }
        dirFD = fd
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .extend, .attrib],
            queue: queue
        )
        src.setEventHandler { [weak self] in
            guard let self else { return }
            self.scheduleCheck(delay: max(0.15, self.debounceProvider()), retriesRemaining: 6)
        }
        src.setCancelHandler {
            close(fd)
        }
        dirSource = src
        src.resume()
    }

    private func attachFileWatcher() {
        fileSource?.cancel()
        fileSource = nil
        let fd = open(fileURL.path, O_EVTONLY)
        guard fd >= 0 else { return }
        fileFD = fd
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .rename, .delete, .attrib],
            queue: queue
        )
        src.setEventHandler { [weak self] in
            guard let self else { return }
            self.scheduleCheck(delay: max(0.15, self.debounceProvider()), retriesRemaining: 6)
        }
        src.setCancelHandler {
            close(fd)
        }
        fileSource = src
        src.resume()
    }

    private func scheduleCheck(delay: TimeInterval, retriesRemaining: Int) {
        debounceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.checkAndTrigger(retriesRemaining: retriesRemaining)
        }
        debounceWork = work
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func checkAndTrigger(retriesRemaining: Int) {
        guard enabledProvider() else { return }
        if Date() < suppressedUntil {
            if let sig = readSignature() {
                lastSignature = sig
            }
            return
        }
        guard let sig = readSignature() else {
            if retriesRemaining > 0 {
                scheduleCheck(delay: 0.25, retriesRemaining: retriesRemaining - 1)
            }
            return
        }
        guard sig != lastSignature else { return }

        guard isCompletePDF(at: fileURL) else {
            if retriesRemaining > 0 {
                scheduleCheck(delay: 0.30, retriesRemaining: retriesRemaining - 1)
            }
            return
        }

        let inodeChanged = lastSignature?.inode != sig.inode
        lastSignature = sig
        if inodeChanged {
            attachFileWatcher()
        }
        onReload()
    }

    private func readSignature() -> FileSignature? {
        var st = stat()
        guard stat(fileURL.path, &st) == 0 else { return nil }
        let mtime = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1_000_000_000.0
        return FileSignature(modTime: mtime, size: UInt64(st.st_size), inode: st.st_ino)
    }

    private func isCompletePDF(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 8),
              String(data: header, encoding: .ascii)?.hasPrefix("%PDF-") == true else {
            return false
        }
        let size = (try? handle.seekToEnd()) ?? 0
        guard size > 64 else { return false }
        let tailLen: UInt64 = min(size, 1024)
        try? handle.seek(toOffset: size - tailLen)
        guard let tail = try? handle.readToEnd(),
              let tailStr = String(data: tail, encoding: .isoLatin1),
              tailStr.contains("%%EOF") else {
            return false
        }
        return true
    }
}
