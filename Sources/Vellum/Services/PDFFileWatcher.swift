import Foundation
import PDFKit

/// Watches a PDF file AND its parent directory so both in-place overwrites (pdflatex/xelatex)
/// and atomic temporary-file renames (typst/pandoc/quarto) reliably trigger a debounced reload
/// once the new PDF is completely written on disk, while ignoring ONLY Vellum's own exact self-written signature.
public final class PDFFileWatcher: @unchecked Sendable {
    public struct FileSignature: Equatable, Sendable {
        public let modTime: TimeInterval
        public let size: UInt64
        public let inode: UInt64
    }

    private let fileURL: URL
    private let generation: Int
    private let onReload: @Sendable (URL, Int) -> Void
    private let debounceProvider: @Sendable () -> TimeInterval
    private let enabledProvider: @Sendable () -> Bool
    private let queue: DispatchQueue
    private let queueKey = DispatchSpecificKey<UInt8>()

    private var dirSource: DispatchSourceFileSystemObject?
    private var fileSource: DispatchSourceFileSystemObject?
    private var debounceWork: DispatchWorkItem?
    private var lastSignature: FileSignature?
    private var selfWriteInProgress: Bool = false
    private var expectedSelfWrittenSignature: FileSignature?
    private var isStopped: Bool = false

    public init(
        url: URL,
        generation: Int = 0,
        debounceProvider: @escaping @Sendable () -> TimeInterval = { 0.25 },
        enabledProvider: @escaping @Sendable () -> Bool = { true },
        onReload: @escaping @Sendable (URL, Int) -> Void
    ) {
        self.fileURL = url.standardizedFileURL
        self.generation = generation
        self.debounceProvider = debounceProvider
        self.enabledProvider = enabledProvider
        self.onReload = onReload
        let q = DispatchQueue(label: "local.vellum.filewatcher.\(generation)", qos: .utility)
        q.setSpecific(key: queueKey, value: 1)
        self.queue = q
    }

    deinit {
        stop()
    }

    public func start() {
        queue.async { [weak self] in
            guard let self, !self.isStopped else { return }
            self.lastSignature = Self.readSignature(for: self.fileURL)
            self.attachDirectoryWatcher()
            self.attachFileWatcher()
        }
    }

    /// Reentrant, idempotent stop safe to invoke from any queue (including deinit on watcher's own queue).
    public func stop() {
        let cleanup = {
            guard !self.isStopped else { return }
            self.isStopped = true
            self.debounceWork?.cancel()
            self.debounceWork = nil
            self.fileSource?.cancel()
            self.fileSource = nil
            self.dirSource?.cancel()
            self.dirSource = nil
        }
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            cleanup()
        } else {
            queue.sync(execute: cleanup)
        }
    }

    /// Marks the start of a Vellum self-write so interim FS events during atomic replace are paused.
    public func beginSelfWrite() {
        let work = {
            self.selfWriteInProgress = true
            self.debounceWork?.cancel()
            self.debounceWork = nil
        }
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            work()
        } else {
            queue.sync(execute: work)
        }
    }

    /// Records the exact FileSignature produced by Vellum's self-write so ONLY that exact version
    /// is skipped, while any subsequent external compiler edit still triggers hot reload.
    public func endSelfWrite(writtenSignature: FileSignature?) {
        let work = {
            self.selfWriteInProgress = false
            if let sig = writtenSignature {
                let inodeChanged = self.lastSignature?.inode != sig.inode
                self.expectedSelfWrittenSignature = sig
                self.lastSignature = sig
                if inodeChanged && !self.isStopped {
                    self.attachFileWatcher()
                }
            }
        }
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            work()
        } else {
            queue.sync(execute: work)
        }
    }

    /// Synchronizes watcher baseline to a known signature (e.g., when a sibling Split View pane saved the same file).
    public func syncKnownSignature(_ sig: FileSignature) {
        queue.async { [weak self] in
            guard let self, !self.isStopped else { return }
            let inodeChanged = self.lastSignature?.inode != sig.inode
            self.lastSignature = sig
            self.expectedSelfWrittenSignature = sig
            if inodeChanged {
                self.attachFileWatcher()
            }
        }
    }

    public static func readSignature(for url: URL) -> FileSignature? {
        var st = stat()
        guard stat(url.path, &st) == 0 else { return nil }
        let mtime = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1_000_000_000.0
        return FileSignature(modTime: mtime, size: UInt64(st.st_size), inode: st.st_ino)
    }

    private func attachDirectoryWatcher() {
        let dirURL = fileURL.deletingLastPathComponent()
        let fd = open(dirURL.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .extend, .attrib],
            queue: queue
        )
        src.setEventHandler { [weak self] in
            guard let self, !self.isStopped else { return }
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
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .rename, .delete, .attrib],
            queue: queue
        )
        src.setEventHandler { [weak self] in
            guard let self, !self.isStopped else { return }
            self.scheduleCheck(delay: max(0.15, self.debounceProvider()), retriesRemaining: 6)
        }
        src.setCancelHandler {
            close(fd)
        }
        fileSource = src
        src.resume()
    }

    private func scheduleCheck(delay: TimeInterval, retriesRemaining: Int) {
        guard !isStopped else { return }
        debounceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.checkAndTrigger(retriesRemaining: retriesRemaining)
        }
        debounceWork = work
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func checkAndTrigger(retriesRemaining: Int) {
        guard !isStopped, enabledProvider(), !selfWriteInProgress else { return }
        guard let sig = Self.readSignature(for: fileURL) else {
            if retriesRemaining > 0 {
                scheduleCheck(delay: 0.25, retriesRemaining: retriesRemaining - 1)
            }
            return
        }

        if sig == expectedSelfWrittenSignature {
            expectedSelfWrittenSignature = nil
            lastSignature = sig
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
        expectedSelfWrittenSignature = nil
        if inodeChanged {
            attachFileWatcher()
        }
        onReload(fileURL, generation)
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
