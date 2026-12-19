import Foundation
import PDFKit

/// Watches a PDF file and its parent directory so both in-place overwrites (`pdflatex`/`xelatex`)
/// and atomic renames (`typst`/`quarto`) trigger reload while suppressing only Vellum's own written signature.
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
    private var selfWriteInProgress = false
    private var expectedSelfWrittenSignature: FileSignature?
    private var isStopped = false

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

    deinit { stop() }

    private func runSync(_ block: () -> Void) {
        if DispatchQueue.getSpecific(key: queueKey) != nil { block() }
        else { queue.sync(execute: block) }
    }

    public func start() {
        queue.async { [weak self] in
            guard let self, !self.isStopped else { return }
            self.lastSignature = Self.readSignature(for: self.fileURL)
            self.dirSource = self.makeWatchSource(path: self.fileURL.deletingLastPathComponent().path, mask: [.write, .rename, .extend, .attrib])
            self.reattachFileWatcher()
        }
    }

    public func stop() {
        runSync {
            guard !isStopped else { return }
            isStopped = true
            debounceWork?.cancel(); debounceWork = nil
            fileSource?.cancel(); fileSource = nil
            dirSource?.cancel(); dirSource = nil
        }
    }

    public func beginSelfWrite() {
        runSync {
            selfWriteInProgress = true
            debounceWork?.cancel()
            debounceWork = nil
        }
    }

    public func endSelfWrite(writtenSignature: FileSignature?) {
        runSync {
            selfWriteInProgress = false
            guard let sig = writtenSignature else { return }
            let inodeChanged = lastSignature?.inode != sig.inode
            expectedSelfWrittenSignature = sig
            lastSignature = sig
            if inodeChanged && !isStopped { reattachFileWatcher() }
        }
    }

    public func syncKnownSignature(_ sig: FileSignature) {
        queue.async { [weak self] in
            guard let self, !self.isStopped else { return }
            let inodeChanged = self.lastSignature?.inode != sig.inode
            self.lastSignature = sig
            self.expectedSelfWrittenSignature = sig
            if inodeChanged { self.reattachFileWatcher() }
        }
    }

    public static func readSignature(for url: URL) -> FileSignature? {
        var st = stat()
        guard stat(url.path, &st) == 0 else { return nil }
        let mtime = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1_000_000_000.0
        return FileSignature(modTime: mtime, size: UInt64(st.st_size), inode: st.st_ino)
    }

    private func reattachFileWatcher() {
        fileSource?.cancel()
        fileSource = makeWatchSource(path: fileURL.path, mask: [.write, .extend, .rename, .delete, .attrib])
    }

    private func makeWatchSource(path: String, mask: DispatchSource.FileSystemEvent) -> DispatchSourceFileSystemObject? {
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: mask, queue: queue)
        src.setEventHandler { [weak self] in
            guard let self, !self.isStopped else { return }
            self.scheduleCheck(delay: max(0.15, self.debounceProvider()), retriesRemaining: 6)
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        return src
    }

    private func scheduleCheck(delay: TimeInterval, retriesRemaining: Int) {
        guard !isStopped else { return }
        debounceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.checkAndTrigger(retriesRemaining: retriesRemaining) }
        debounceWork = work
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func checkAndTrigger(retriesRemaining: Int) {
        guard !isStopped, enabledProvider(), !selfWriteInProgress else { return }
        guard let sig = Self.readSignature(for: fileURL) else {
            if retriesRemaining > 0 { scheduleCheck(delay: 0.25, retriesRemaining: retriesRemaining - 1) }
            return
        }
        if sig == expectedSelfWrittenSignature {
            expectedSelfWrittenSignature = nil
            lastSignature = sig
            return
        }
        guard sig != lastSignature else { return }
        guard isCompletePDF(at: fileURL) else {
            if retriesRemaining > 0 { scheduleCheck(delay: 0.30, retriesRemaining: retriesRemaining - 1) }
            return
        }
        let inodeChanged = lastSignature?.inode != sig.inode
        lastSignature = sig
        expectedSelfWrittenSignature = nil
        if inodeChanged { reattachFileWatcher() }
        onReload(fileURL, generation)
    }

    private func isCompletePDF(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 8),
              String(data: header, encoding: .ascii)?.hasPrefix("%PDF-") == true else { return false }
        let size = (try? handle.seekToEnd()) ?? 0
        guard size > 64 else { return false }
        try? handle.seek(toOffset: size - min(size, 1024))
        guard let tail = try? handle.readToEnd(),
              String(data: tail, encoding: .isoLatin1)?.contains("%%EOF") == true else { return false }
        return true
    }
}
