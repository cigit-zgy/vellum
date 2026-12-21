import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import VellumCore

// MARK: - Bounded Retina Thumbnail Cache (Zero Unbounded Metadata Leak)

@MainActor
final class ThumbnailImageCache {
    static let shared = ThumbnailImageCache()
    private static let bucketsDesc = [240, 200, 160, 120, 80]

    private let cache = NSCache<NSString, NSImage>()
    private let identities = NSMapTable<PDFDocument, NSString>(keyOptions: .weakMemory, valueOptions: .strongMemory)

    private init() {
        cache.countLimit = 500
    }

    static func docKey(_ doc: PDFDocument) -> String {
        if let existing = shared.identities.object(forKey: doc) { return existing as String }
        let fresh = UUID().uuidString as NSString
        shared.identities.setObject(fresh, forKey: doc)
        return fresh as String
    }

    private static func bucket(for pixelWidth: CGFloat) -> Int {
        min(240, max(80, Int((pixelWidth / 40.0).rounded()) * 40))
    }

    func cachedThumbnail(docID: String, mutationToken: Int, index: Int, rotation: Int, pixelWidth: CGFloat) -> NSImage? {
        let key = "\(docID)-\(mutationToken)-\(index)-\(rotation)-\(Self.bucket(for: pixelWidth))" as NSString
        return cache.object(forKey: key)
    }

    /// O(1) lookup across the 5 bounded resolution buckets (eliminates unbounded `bucketKeysByPage` retention leak).
    func anyCachedThumbnail(docID: String, mutationToken: Int, index: Int, rotation: Int) -> NSImage? {
        let prefix = "\(docID)-\(mutationToken)-\(index)-\(rotation)"
        for bucket in Self.bucketsDesc {
            if let hit = cache.object(forKey: "\(prefix)-\(bucket)" as NSString) { return hit }
        }
        return nil
    }

    func loadThumbnailCooperative(for page: PDFPage, docID: String, mutationToken: Int, index: Int, pixelWidth: CGFloat) async -> NSImage? {
        let b = Self.bucket(for: pixelWidth)
        let key = "\(docID)-\(mutationToken)-\(index)-\(page.rotation)-\(b)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        await Task.yield()
        guard !Task.isCancelled else { return nil }
        let rendered = page.thumbnail(of: CGSize(width: CGFloat(b) * 2.0, height: CGFloat(b) * 2.8), for: .cropBox)
        guard !Task.isCancelled else { return nil }
        cache.setObject(rendered, forKey: key)
        return rendered
    }
}

/// Ordered multi-file URL loader accepting any Vellum-supported document or scientific graphic asset.
@MainActor
func loadOrderedSupportedURLs(from providers: [NSItemProvider]) async -> [URL] {
    let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
    var results: [URL] = []
    for provider in fileProviders {
        let url: URL? = await withCheckedContinuation { cont in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let parsed: URL? = if let url = item as? URL {
                    url
                } else if let data = item as? Data {
                    URL(dataRepresentation: data, relativeTo: nil)
                        ?? String(data: data, encoding: .utf8).flatMap { URL(string: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
                } else if let str = item as? String {
                    URL(string: str.trimmingCharacters(in: .whitespacesAndNewlines))
                        ?? URL(fileURLWithPath: str)
                } else {
                    nil
                }
                if let parsed, VellumDocumentKind.from(url: parsed) != nil {
                    cont.resume(returning: parsed)
                } else {
                    cont.resume(returning: nil)
                }
            }
        }
        if let url { results.append(url) }
    }
    return results
}

/// Ordered multi-file URL loader ensuring dropped Finder PDFs insert in exact drag order in one undo step.
@MainActor
func loadOrderedPDFURLs(from providers: [NSItemProvider]) async -> [URL] {
    (await loadOrderedSupportedURLs(from: providers)).filter { VellumDocumentKind.from(url: $0) == .pdf }
}

@MainActor
func acceptExternalPDFDrop(_ providers: [NSItemProvider], into state: ReaderState, at index: Int?) -> Bool {
    guard providers.contains(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
        return false
    }
    Task { @MainActor in
        let urls = await loadOrderedPDFURLs(from: providers)
        if !urls.isEmpty { state.appendPDFFiles(urls, at: index) }
    }
    return true
}

// MARK: - Unified 1D Sidebar & 2D Contact Sheet Live-Reflow Drag Session SSOT

@MainActor
final class PageDragSessionController: ObservableObject {
    let isGrid: Bool
    let autoScroller = DragEdgeAutoScroller()
    var viewportSize: CGSize = .zero

    private var restingFrames: [Int: CGRect] = [:]
    private var layoutIndex: PageDragLayoutIndex?
    private var dragBaseScrollY: CGFloat = 0

    @Published private(set) var dragScrollDeltaY: CGFloat = 0
    @Published private(set) var draggedIndices: [Int] = []
    @Published private(set) var dragLocation: CGPoint = .zero
    @Published private(set) var dragPreviewImage: NSImage?
    @Published private(set) var dragPreviewSize: CGSize = CGSize(width: 96, height: 132)
    @Published private(set) var activeDropSlot: Int?

    init(isGrid: Bool) {
        self.isGrid = isGrid
    }

    var isDragging: Bool { !draggedIndices.isEmpty }

    func recordFrame(index: Int, frame: CGRect, liveOffset: CGSize) {
        if !isDragging {
            restingFrames[index] = frame
        } else {
            let unshifted = frame.offsetBy(dx: -liveOffset.width, dy: -liveOffset.height + dragScrollDeltaY)
            layoutIndex?.recordFrameIfMissing(index: index, unshiftedRect: unshifted, isGrid: isGrid)
        }
    }

    func removeRestingFrame(index: Int) {
        if !isDragging { restingFrames.removeValue(forKey: index) }
    }

    func liveOffsets(pageCount: Int) -> [Int: CGSize] {
        guard isDragging, let slot = activeDropSlot, let idx = layoutIndex else { return [:] }
        return PageDragReflow.liveOffsets(
            pageCount: pageCount,
            moving: draggedIndices,
            to: slot,
            baseFrames: idx.baseFrames,
            averageHeight: idx.averageHeight,
            isGrid: isGrid
        )
    }

    func landingGapRect(pageCount: Int) -> CGRect? {
        guard isDragging, let slot = activeDropSlot, let idx = layoutIndex else { return nil }
        return PageDragReflow.landingGapRect(
            pageCount: pageCount,
            moving: draggedIndices,
            to: slot,
            baseFrames: idx.baseFrames,
            scrollDeltaY: dragScrollDeltaY
        )
    }

    func handleChanged(
        value: DragGesture.Value,
        doc: PDFDocument,
        page: PDFPage,
        index: Int,
        state: ReaderState,
        multiSelectRequiresPlural: Bool,
        maxPreviewWidth: CGFloat,
        cachePixelWidth: CGFloat
    ) {
        if draggedIndices.isEmpty {
            guard hypot(value.translation.width, value.translation.height) >= 6 else { return }
            let useExistingSelection = state.selectedPageIndices.contains(index)
                && (!multiSelectRequiresPlural || state.selectedPageIndices.count > 1)
            let moving: [Int]
            if useExistingSelection {
                moving = state.selectedPageIndices.filter { $0 >= 0 && $0 < doc.pageCount }.sorted()
            } else {
                state.selectThumbnail(index: index, commandPressed: false, shiftPressed: false)
                moving = [index]
            }
            let bounds = page.bounds(for: .cropBox)
            let ratio = bounds.height > 0 ? (bounds.width / bounds.height) : 0.72
            let maxH = maxPreviewWidth * 1.40
            let previewW = min(maxPreviewWidth, maxH * ratio)
            let previewH = ratio > 0 ? (previewW / ratio) : maxH

            dragPreviewSize = CGSize(width: previewW, height: previewH)
            dragPreviewImage = ThumbnailImageCache.shared.cachedThumbnail(
                docID: ThumbnailImageCache.docKey(doc),
                mutationToken: state.pageMutationToken,
                index: index,
                rotation: page.rotation,
                pixelWidth: cachePixelWidth
            ) ?? page.thumbnail(of: CGSize(width: previewW * 2, height: previewH * 2), for: .cropBox)

            layoutIndex = PageDragLayoutIndex(pageCount: doc.pageCount, frames: restingFrames, isGrid: isGrid)
            dragBaseScrollY = autoScroller.scrollView?.contentView.bounds.origin.y ?? 0
            dragScrollDeltaY = 0
            draggedIndices = moving
            activeDropSlot = index
        }

        dragLocation = value.location
        updateDropSlot(at: value.location)
        autoScroller.update(pointerY: value.location.y, viewportHeight: viewportSize.height) { [weak self] in
            guard let self else { return }
            let curY = self.autoScroller.scrollView?.contentView.bounds.origin.y ?? self.dragBaseScrollY
            self.dragScrollDeltaY = curY - self.dragBaseScrollY
            self.updateDropSlot(at: self.dragLocation)
        }
    }

    /// Commits any active page drag and returns `true`; returns `false` if movement stayed below the 6pt click dead-zone.
    func finishOrDelegateClick(at location: CGPoint, pageCount: Int, state: ReaderState) -> Bool {
        autoScroller.stop()
        guard !draggedIndices.isEmpty else { return false }
        let moving = draggedIndices
        let slot = resolveSlot(at: location) ?? activeDropSlot
        var noAnim = Transaction()
        noAnim.disablesAnimations = true
        withTransaction(noAnim) {
            cancel(clearRestingFrames: false)
            if let slot, PageStructuralOps.moveChangesOrder(pageCount: pageCount, selectedIndices: moving, to: slot) {
                state.movePages(indices: moving, to: slot)
            }
        }
        return true
    }

    func cancel(clearRestingFrames: Bool = false) {
        autoScroller.stop()
        draggedIndices = []
        layoutIndex = nil
        dragScrollDeltaY = 0
        activeDropSlot = nil
        dragPreviewImage = nil
        if clearRestingFrames { restingFrames.removeAll() }
    }

    private func resolveSlot(at point: CGPoint) -> Int? {
        guard let idx = layoutIndex else { return nil }
        return isGrid
            ? idx.gridSlot(at: point, scrollDeltaY: dragScrollDeltaY)?.slot
            : idx.verticalSlot(at: point, scrollDeltaY: dragScrollDeltaY)?.slot
    }

    private func updateDropSlot(at point: CGPoint) {
        if let slot = resolveSlot(at: point), activeDropSlot != slot {
            activeDropSlot = slot
        }
    }
}

// MARK: - Enclosing NSScrollView Probe & Smooth Edge Auto-Scroller

private final class InvisibleOverlayScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { true }
    override class func scrollerWidth(for controlSize: NSControl.ControlSize, scrollerStyle: NSScroller.Style) -> CGFloat { 0 }
    override func draw(_ dirtyRect: NSRect) {}
    override func drawKnob() {}
    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct EnclosingScrollViewFinder: NSViewRepresentable {
    var hideScrollers: Bool = false
    let onResolve: (NSScrollView?) -> Void

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.hideScrollers = hideScrollers
        view.onResolve = onResolve
        return view
    }

    func updateNSView(_ nsView: ProbeView, context: Context) {
        nsView.hideScrollers = hideScrollers
        nsView.onResolve = onResolve
        nsView.resolveIfNeeded()
    }

    final class ProbeView: NSView {
        var hideScrollers: Bool = false
        var onResolve: ((NSScrollView?) -> Void)?
        private weak var lastResolved: NSScrollView?
        nonisolated(unsafe) private var styleObserver: NSObjectProtocol?
        nonisolated(unsafe) private var kvoScrollerStyle: NSKeyValueObservation?

        deinit {
            if let styleObserver { NotificationCenter.default.removeObserver(styleObserver) }
            kvoScrollerStyle?.invalidate()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            resolveIfNeeded()
        }
        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            resolveIfNeeded()
        }

        func resolveIfNeeded() {
            let found = enclosingScrollView
            if found !== lastResolved {
                lastResolved = found
                installScrollerSuppression(on: found)
                DispatchQueue.main.async { [weak self, weak found] in
                    self?.applyScrollerSuppression(on: found)
                    self?.onResolve?(found)
                }
            } else {
                applyScrollerSuppression(on: found)
            }
        }

        private func installScrollerSuppression(on scrollView: NSScrollView?) {
            kvoScrollerStyle?.invalidate()
            kvoScrollerStyle = nil
            if let styleObserver {
                NotificationCenter.default.removeObserver(styleObserver)
                self.styleObserver = nil
            }
            guard hideScrollers, let scrollView else { return }
            applyScrollerSuppression(on: scrollView)
            kvoScrollerStyle = scrollView.observe(\.scrollerStyle, options: [.new]) { [weak self, weak scrollView] _, _ in
                Task { @MainActor in self?.applyScrollerSuppression(on: scrollView) }
            }
            styleObserver = NotificationCenter.default.addObserver(
                forName: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil, queue: .main
            ) { [weak self, weak scrollView] _ in
                MainActor.assumeIsolated { self?.applyScrollerSuppression(on: scrollView) }
            }
        }

        private func applyScrollerSuppression(on scrollView: NSScrollView?) {
            guard hideScrollers, let scrollView else { return }
            if scrollView.scrollerStyle != .overlay { scrollView.scrollerStyle = .overlay }
            scrollView.autohidesScrollers = true
            if !(scrollView.verticalScroller is InvisibleOverlayScroller) {
                scrollView.verticalScroller = InvisibleOverlayScroller()
            }
            if !(scrollView.horizontalScroller is InvisibleOverlayScroller) {
                scrollView.horizontalScroller = InvisibleOverlayScroller()
            }
            scrollView.verticalScroller?.isHidden = true
            scrollView.verticalScroller?.alphaValue = 0
            scrollView.horizontalScroller?.isHidden = true
            scrollView.horizontalScroller?.alphaValue = 0
            scrollView.tile()
        }
    }
}

@MainActor
final class DragEdgeAutoScroller {
    weak var scrollView: NSScrollView?
    private var timer: Timer?
    private var deltaPerTick: CGFloat = 0
    private var onScrolled: (() -> Void)?

    func update(pointerY: CGFloat, viewportHeight: CGFloat, onScrolled: @escaping () -> Void) {
        self.onScrolled = onScrolled
        let edgeZone: CGFloat = 52
        guard viewportHeight > edgeZone * 2 else {
            stop()
            return
        }

        let speed: CGFloat
        if pointerY < edgeZone {
            let t = min(1, max(0, (edgeZone - pointerY) / edgeZone))
            speed = -(3.5 + 15.0 * t * t)
        } else if pointerY > viewportHeight - edgeZone {
            let t = min(1, max(0, (pointerY - (viewportHeight - edgeZone)) / edgeZone))
            speed = 3.5 + 15.0 * t * t
        } else {
            speed = 0
        }
        deltaPerTick = speed
        abs(speed) > 0.1 ? startIfNeeded() : stop()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        deltaPerTick = 0
        onScrolled = nil
    }

    private func startIfNeeded() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.step() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func step() {
        guard let sv = scrollView, let docView = sv.documentView else { return }
        let clip = sv.contentView
        let visible = clip.bounds
        let maxY = max(0, docView.bounds.height - visible.height)
        guard maxY > 0.5 else { return }
        let nextY = max(0, min(maxY, visible.origin.y + deltaPerTick))
        guard abs(nextY - visible.origin.y) > 0.1 else { return }
        clip.scroll(to: NSPoint(x: visible.origin.x, y: nextY))
        sv.reflectScrolledClipView(clip)
        onScrolled?()
    }
}

// MARK: - Lifted Stacked-Card Floating Drag Preview

struct FloatingPageDragDeck: View {
    let image: NSImage?
    let pageCount: Int
    let cardSize: CGSize
    let location: CGPoint

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if pageCount > 2 { cardBackdrop.rotationEffect(.degrees(5.5)).offset(x: 6, y: 5).opacity(0.72) }
            if pageCount > 1 { cardBackdrop.rotationEffect(.degrees(-4.0)).offset(x: -5, y: 4).opacity(0.86) }

            ZStack {
                Color.white
                if let image { Image(nsImage: image).resizable().scaledToFit() }
            }
            .frame(width: cardSize.width, height: cardSize.height)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(VellumPalette.accentColor, lineWidth: 2))
            .shadow(color: .black.opacity(0.32), radius: 14, y: 8)

            if pageCount > 1 {
                Text("\(pageCount)")
                    .font(.system(size: 11.5, weight: .bold)).monospacedDigit()
                    .foregroundStyle(VellumPalette.onAccentColor)
                    .padding(.horizontal, 7).padding(.vertical, 2.5)
                    .background(VellumPalette.accentColor, in: Capsule())
                    .shadow(color: .black.opacity(0.28), radius: 4, y: 2)
                    .offset(x: 8, y: -8)
            }
        }
        .scaleEffect(1.04)
        .position(location)
        .allowsHitTesting(false)
    }

    private var cardBackdrop: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Color.white)
            .frame(width: cardSize.width, height: cardSize.height)
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.8))
            .shadow(color: .black.opacity(0.16), radius: 6, y: 3)
    }
}
