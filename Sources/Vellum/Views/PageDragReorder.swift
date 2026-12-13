import AppKit
import PDFKit
import SwiftUI
import VellumCore

// MARK: - Smooth Edge Auto-Scroller & ScrollView Probe

/// Zero-width, non-drawing overlay scroller so `NSScrollView` keeps native mouse-wheel and
/// trackpad scrolling while never showing a legacy scrollbar pillar even with an external mouse.
private final class InvisibleOverlayScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { true }
    override class func scrollerWidth(for controlSize: NSControl.ControlSize, scrollerStyle: NSScroller.Style) -> CGFloat { 0 }
    override func draw(_ dirtyRect: NSRect) {}
    override func drawKnob() {}
    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Captures the enclosing `NSScrollView` of a SwiftUI `ScrollView` so active page drags can smoothly auto-scroll
/// near viewport edges and optionally suppresses the AppKit scroller track.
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
                forName: NSScroller.preferredScrollerStyleDidChangeNotification,
                object: nil,
                queue: .main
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
            for scroller in [scrollView.verticalScroller, scrollView.horizontalScroller] {
                scroller?.isHidden = true
                scroller?.alphaValue = 0
            }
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
        guard viewportHeight > edgeZone * 2 else { stop(); return }

        let speed: CGFloat
        if pointerY < edgeZone {
            let intensity = min(1, max(0, (edgeZone - pointerY) / edgeZone))
            speed = -(3.5 + 15.0 * intensity * intensity)
        } else if pointerY > viewportHeight - edgeZone {
            let intensity = min(1, max(0, (pointerY - (viewportHeight - edgeZone)) / edgeZone))
            speed = 3.5 + 15.0 * intensity * intensity
        } else {
            speed = 0
        }

        deltaPerTick = speed
        if abs(speed) > 0.1 { startIfNeeded() } else { stop() }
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

// MARK: - Shared Drag Preview, Landing Outline & Page Context Menu

/// Lifted floating drag preview matching PDF Expert (single card or stacked multi-page deck with count badge).
struct FloatingPageDragDeck: View {
    let image: NSImage?
    let pageCount: Int
    let cardSize: CGSize
    let location: CGPoint

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if pageCount > 2 {
                cardBackdrop.rotationEffect(.degrees(5.5)).offset(x: 6, y: 5).opacity(0.72)
            }
            if pageCount > 1 {
                cardBackdrop.rotationEffect(.degrees(-4.0)).offset(x: -5, y: 4).opacity(0.86)
            }

            ZStack {
                Color.white
                if let image {
                    Image(nsImage: image).resizable().scaledToFit()
                }
            }
            .frame(width: cardSize.width, height: cardSize.height)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(VellumPalette.accentColor, lineWidth: 2)
            )
            .shadow(color: .black.opacity(0.32), radius: 14, y: 8)

            if pageCount > 1 {
                Text("\(pageCount)")
                    .font(.system(size: 11.5, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(VellumPalette.onAccentColor)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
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
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.8)
            )
            .shadow(color: .black.opacity(0.16), radius: 6, y: 3)
    }
}

/// Dashed landing-gap outline shown in Sidebar thumbnails and Contact Sheet during Preview-style live reflow.
struct PageDragLandingOutline: View {
    let cornerRadius: CGFloat
    let lineWidth: CGFloat
    let width: CGFloat
    let height: CGFloat
    let center: CGPoint
    let slot: Int

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(VellumPalette.accentColor.opacity(0.08))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(VellumPalette.accentColor.opacity(0.45), style: StrokeStyle(lineWidth: lineWidth, dash: [5, 4]))
            )
            .frame(width: width, height: height)
            .position(center)
            .animation(.spring(response: 0.25, dampingFraction: 0.85), value: slot)
            .allowsHitTesting(false)
    }
}

/// Unified page context menu shared by both Sidebar Thumbnails and Contact Sheet cards.
struct PageContextMenuContent: View {
    enum Mode {
        case sidebar
        case contactSheet
    }

    @ObservedObject var state: ReaderState
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var clipboard = PDFPageClipboard.shared
    let pageIndex: Int
    let mode: Mode

    private func resolvedTargets() -> [Int]? {
        switch mode {
        case .sidebar:
            return state.sidebarTargets(for: pageIndex)
        case .contactSheet:
            if !state.selectedPageIndices.contains(pageIndex) {
                state.selectThumbnail(index: pageIndex, commandPressed: false, shiftPressed: false)
            }
            return nil
        }
    }

    var body: some View {
        let sidebarTargets = mode == .sidebar ? state.sidebarTargets(for: pageIndex) : nil
        let targetCount = sidebarTargets?.count ?? max(1, state.selectedPageIndices.count)

        if mode == .sidebar && targetCount > 1 {
            Text(settings.t("已选 \(targetCount) 页", "\(targetCount) pages selected"))
            Divider()
        }

        if mode == .contactSheet {
            Button { state.insertBlankPage(at: pageIndex) } label: {
                Label(settings.t("在之前插入空白页", "Insert Blank Page Before"), systemImage: "doc.badge.plus")
            }
            Button { state.insertBlankPage(at: pageIndex + 1) } label: {
                Label(settings.t("在之后插入空白页", "Insert Blank Page After"), systemImage: "doc.badge.plus")
            }
            Button { state.promptAppendPDFFile(at: pageIndex + 1) } label: {
                Label(settings.t("在之后插入文档…", "Append File After…"), systemImage: "folder.badge.plus")
            }
            Divider()
        }

        Button {
            state.rotateSelectedPages(by: 90, explicitIndices: resolvedTargets())
        } label: {
            Label(settings.t("顺时针旋转 90°", "Rotate Clockwise 90°"), systemImage: "rotate.right")
        }

        Button {
            state.rotateSelectedPages(by: -90, explicitIndices: resolvedTargets())
        } label: {
            Label(settings.t("逆时针旋转 90°", "Rotate Counterclockwise 90°"), systemImage: "rotate.left")
        }

        Divider()

        if mode == .sidebar {
            Button { state.insertBlankPage(at: pageIndex + 1) } label: {
                Label(settings.t("插入空白页", "Insert Blank Page"), systemImage: "doc.badge.plus")
            }
        }

        Button {
            state.copySelectedPages(explicitIndices: resolvedTargets())
        } label: {
            Label(settings.t("复制页面", "Copy Pages"), systemImage: "doc.on.doc")
        }

        if mode == .contactSheet {
            Button { state.pasteCopiedPages(at: pageIndex + 1) } label: {
                Label(settings.t("粘贴页面到此之后", "Paste Pages After"), systemImage: "doc.on.clipboard")
            }
            .disabled(!clipboard.hasPages)
        }

        Button {
            state.extractSelectedPages(explicitIndices: resolvedTargets())
        } label: {
            Label(
                mode == .contactSheet ? settings.t("提取为新文档…", "Extract as New PDF…") : settings.t("提取页面…", "Extract Pages…"),
                systemImage: "arrow.up.doc"
            )
        }

        Divider()

        Button(role: .destructive) {
            state.deleteSelectedPages(explicitIndices: resolvedTargets())
        } label: {
            Label(
                (mode == .sidebar && targetCount > 1)
                    ? settings.t("删除 \(targetCount) 页", "Delete \(targetCount) Pages")
                    : settings.t("删除页面", "Delete Page"),
                systemImage: "trash"
            )
        }
        .disabled(state.pageCount <= 1 || (mode == .sidebar && targetCount >= state.pageCount))
    }
}
