import AppKit
import SwiftUI
import UniformTypeIdentifiers
import VellumCore

public struct ContentView: View {
    @ObservedObject public var workspace: WorkspaceController
    public var isActiveTab: Bool = true
    @Environment(\.colorScheme) private var colorScheme

    public init(workspace: WorkspaceController, isActiveTab: Bool = true) {
        self.workspace = workspace
        self.isActiveTab = isActiveTab
    }

    private var focusedState: ReaderState { workspace.focusedState }

    static let previewContactSheetCurve = Animation.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.34)
    static let topChromeSlideCurve = Animation.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.28)

    public var body: some View {
        GeometryReader { geometry in
            let readerMinimum: CGFloat = workspace.isSplitViewActive ? 560 : 480
            let availableWidth = geometry.size.width - readerMinimum
            let chromeHeight = workspace.isPureFullScreen ? 0 : ReaderTopBar.height
            HStack(spacing: 0) {
                if workspace.showSidebar && !workspace.isPureFullScreen {
                    SidebarView(state: focusedState, topContentInset: chromeHeight, isActiveTab: isActiveTab)
                        .id(focusedState.windowID)
                        .frame(width: ReaderSidebarMetrics.width(for: workspace.sidebarWidth, availableWidth: availableWidth))
                }

                readerBody(chromeHeight: chromeHeight)
                    .background(VellumPalette.canvasBackground(colorScheme))
            }
        }
    }

    private func readerBody(chromeHeight: CGFloat) -> some View {
        let chromeVisible = !workspace.isPureFullScreen && !workspace.isTopChromeHidden
        return ZStack(alignment: .top) {
            VStack(spacing: 0) {
                if let rightState = workspace.splitState {
                    HSplitView {
                        makePane(
                            state: workspace.primaryState,
                            pane: .left,
                            chromeHeight: chromeHeight,
                            chromeVisible: chromeVisible,
                            isFocused: workspace.activePane == .left,
                            openFilePanel: { WindowRouter.shared.promptOpenFiles() },
                            closePane: { workspace.closePane(.left) }
                        )
                        .frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity)

                        makePane(
                            state: rightState,
                            pane: .right,
                            chromeHeight: chromeHeight,
                            chromeVisible: chromeVisible,
                            isFocused: workspace.activePane == .right,
                            openFilePanel: { workspace.promptOpenFileInSplitView() },
                            closePane: { workspace.closePane(.right) }
                        )
                        .frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    makePane(
                        state: workspace.primaryState,
                        pane: .left,
                        chromeHeight: chromeHeight,
                        chromeVisible: chromeVisible,
                        isFocused: true,
                        openFilePanel: { WindowRouter.shared.promptOpenFiles() },
                        closePane: nil
                    )
                }
            }

            if workspace.isPureFullScreen && workspace.showFullScreenHoverBar && focusedState.document != nil {
                PureFullScreenTopBar(state: focusedState, onExitFullScreen: { workspace.togglePureFullScreen() })
                    .padding(.top, 14)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(50)
            }
        }
        .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
    }

    private func makePane(
        state: ReaderState,
        pane: WorkspacePane,
        chromeHeight: CGFloat,
        chromeVisible: Bool,
        isFocused: Bool,
        openFilePanel: @escaping () -> Void,
        closePane: (() -> Void)?
    ) -> some View {
        ReaderPaneView(
            state: state,
            isPureFullScreen: workspace.isPureFullScreen,
            topChromeHeight: chromeHeight,
            isTopChromeVisible: chromeVisible,
            isActiveTab: isActiveTab,
            isFocusedPane: isFocused,
            onActivatePane: { workspace.activePane = pane },
            onOpenFilePanel: openFilePanel,
            onCloseContactSheet: {
                if closePane == nil {
                    withAnimation(Self.previewContactSheetCurve) {
                        workspace.setContactSheetVisible(false, for: state)
                    }
                } else {
                    workspace.setContactSheetVisible(false, for: state)
                }
            },
            onClosePane: closePane,
            onScrollChromeHiddenChanged: { workspace.setTopChromeHidden($0) }
        )
        .id(state.windowID)
    }
}

// MARK: - Reusable Single Reader Pane

private struct ReaderPaneView: View {
    @ObservedObject var state: ReaderState
    let isPureFullScreen: Bool
    let topChromeHeight: CGFloat
    let isTopChromeVisible: Bool
    let isActiveTab: Bool
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.openSettings) private var openSettings
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var searchFieldFocused: Bool

    let isFocusedPane: Bool
    let onActivatePane: () -> Void
    let onOpenFilePanel: () -> Void
    let onCloseContactSheet: () -> Void
    var onClosePane: (() -> Void)? = nil
    var onScrollChromeHiddenChanged: ((Bool) -> Void)? = nil
    @State private var isHovering = false

    @State private var paneSize: CGSize = .zero
    @State private var contactSheetCardFrames: [Int: CGRect] = [:]
    @State private var contactSheetMounted: Bool = false
    @State private var gridProgress: CGFloat = 0
    @State private var heroAnchor: UnitPoint = .center
    @State private var heroPageIndex: Int? = nil
    @State private var heroImage: NSImage? = nil
    @State private var heroRect: CGRect = .zero
    @State private var heroCornerRadius: CGFloat = 0
    @State private var heroShadowOpacity: Double = 0.12
    @State private var pendingCloseTargetIndex: Int? = nil
    @State private var transitionGeneration: Int = 0
    @State private var isTransitioningContactSheet: Bool = false

    private let paneCoordSpace = "vellumReaderPaneSpace"
    private var topOverlayOffset: CGFloat { (isTopChromeVisible ? topChromeHeight : 0) + 12 }
    private var previewOpenAnimation: Animation { .timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.34) }
    private var previewCloseAnimation: Animation { .timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.30) }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                if state.document != nil {
                    let readerHidden = contactSheetMounted && (gridProgress > 0.02 || heroPageIndex != nil)
                    VellumPDFView(
                        state: state,
                        isPureFullScreen: isPureFullScreen,
                        topContentInset: topChromeHeight,
                        isActiveTab: isActiveTab,
                        onActivate: isFocusedPane ? nil : onActivatePane,
                        onScrollChromeHiddenChanged: onScrollChromeHiddenChanged
                    )
                    .ignoresSafeArea(isPureFullScreen ? .all : .container, edges: isPureFullScreen ? .all : .bottom)
                    .opacity(readerHidden ? Double(max(0, 1 - gridProgress * 2.4)) : 1)
                    .allowsHitTesting(!state.showPageThumbnails && !contactSheetMounted)

                    if contactSheetMounted {
                        PageThumbnailsView(
                            state: state,
                            onCloseContactSheet: { targetIdx in
                                pendingCloseTargetIndex = targetIdx
                                onCloseContactSheet()
                            },
                            paneCoordSpaceName: paneCoordSpace,
                            onCardFrameChanged: { contactSheetCardFrames[$0] = $1 },
                            hiddenHeroIndex: heroPageIndex,
                            deferThumbnailRendering: isTransitioningContactSheet
                        )
                        .padding(.top, topChromeHeight)
                        .compositingGroup()
                        .scaleEffect(1.0 + (1.0 - gridProgress) * 0.24, anchor: heroAnchor)
                        .opacity(Double(gridProgress))
                        .allowsHitTesting(state.showPageThumbnails)
                        .zIndex(18)
                    }

                    if let heroImage, heroPageIndex != nil, heroRect.width > 1, heroRect.height > 1 {
                        Image(nsImage: heroImage)
                            .resizable()
                            .scaledToFill()
                            .frame(width: heroRect.width, height: heroRect.height)
                            .background(Color.white)
                            .clipShape(RoundedRectangle(cornerRadius: heroCornerRadius, style: .continuous))
                            .shadow(color: .black.opacity(heroShadowOpacity), radius: 14, y: 4)
                            .position(x: heroRect.midX, y: heroRect.midY)
                            .allowsHitTesting(false)
                            .zIndex(19)
                    }
                } else {
                    welcomeDropZone
                }

                if let selCtx = state.selectionPopover, state.document != nil, !state.showPageThumbnails {
                    SelectionAnnotationBubble(state: state, context: selCtx, containerSize: geo.size)
                        .transition(.scale(scale: 0.94).combined(with: .opacity))
                        .zIndex(30)
                }

                if let editCtx = state.editingAnnotation, state.document != nil, !state.showPageThumbnails {
                    EditAnnotationBubble(state: state, context: editCtx, containerSize: geo.size)
                        .transition(.scale(scale: 0.94).combined(with: .opacity))
                        .zIndex(31)
                }

                if state.continuousMarkupKind != nil && !state.isAreaSelectionMode && !state.showSearchBar && !isPureFullScreen {
                    ContinuousAnnotateBar(state: state)
                        .padding(.top, topOverlayOffset)
                        .animation(ContentView.topChromeSlideCurve, value: isTopChromeVisible)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .zIndex(25)
                }

                if state.isAreaSelectionMode && !state.showSearchBar && !isPureFullScreen {
                    HStack(spacing: 8) {
                        Image(systemName: "rectangle.dashed").foregroundStyle(settings.defaultAnnotationColor.swiftUIColor)
                        Text(settings.t("拖动框选公式或图表区域 · 按 Esc 退出", "Drag to box an equation or figure · Press Esc to exit"))
                            .font(.system(size: 12, weight: .medium))
                        Button { state.isAreaSelectionMode = false } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .vellumGlassRounded(VellumPalette.Radius.medium, interactive: true)
                    .padding(.top, topOverlayOffset)
                    .animation(ContentView.topChromeSlideCurve, value: isTopChromeVisible)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(25)
                }

                if state.showSearchBar && state.document != nil {
                    findBar
                        .padding(.top, topOverlayOffset)
                        .animation(ContentView.topChromeSlideCurve, value: isTopChromeVisible)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .zIndex(35)
                }

                if let msg = state.statusMessage {
                    VStack {
                        Spacer()
                        HStack(spacing: 6) {
                            Image(systemName: state.statusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                .foregroundStyle(state.statusIsError ? Color.orange : VellumPalette.accentColor)
                            Text(msg).font(.system(size: 12, weight: .medium))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .vellumGlassRounded(VellumPalette.Radius.medium)
                        .padding(.bottom, 18)
                    }
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                    .zIndex(20)
                }
            }
            .coordinateSpace(name: paneCoordSpace)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { paneSize = $0 }
            .onChange(of: state.showPageThumbnails) { _, shown in
                if shown { beginPreviewOpenAnimation(paneSize: geo.size) }
                else { beginPreviewCloseAnimation(paneSize: geo.size) }
            }
            .onAppear {
                paneSize = geo.size
                if state.showPageThumbnails {
                    contactSheetMounted = true
                    gridProgress = 1
                }
            }
            .overlay(alignment: .topTrailing) {
                if let onClosePane, !isPureFullScreen {
                    Button(action: onClosePane) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .frame(width: 24, height: 24)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .vellumGlassCapsule(interactive: true)
                    .padding(.top, topOverlayOffset - 2)
                    .padding(.trailing, 22)
                    .animation(ContentView.topChromeSlideCurve, value: isTopChromeVisible)
                    .opacity(isHovering || isFocusedPane ? 1 : 0)
                    .help(settings.t("关闭此侧分屏", "Close This Side"))
                    .accessibilityLabel(settings.t("关闭此侧分屏", "Close This Side"))
                    .zIndex(40)
                }
            }
        }
        .onHover { isHovering = $0 }
        .simultaneousGesture(TapGesture().onEnded { if !isFocusedPane { onActivatePane() } })
        .onChange(of: state.showSearchBar) { _, shown in
            if shown {
                onScrollChromeHiddenChanged?(false)
                searchFieldFocused = true
            }
        }
        .onChange(of: state.searchFocusToken) { _, _ in searchFieldFocused = true }
        .onDrop(of: [.fileURL], isTargeted: nil) { handleDrop($0) }
    }

    private var findBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(settings.t("搜索文档…", "Find in document…"), text: $state.searchQuery)
                .textFieldStyle(.plain)
                .frame(width: 200)
                .focused($searchFieldFocused)
                .onSubmit { state.submitSearch() }

            Button { state.toggleSearchExactMatch() } label: {
                Text(settings.t("精确匹配", "Exact Match"))
                    .font(.system(size: 11, weight: state.searchExactMatch ? .semibold : .regular))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .foregroundStyle(state.searchExactMatch ? VellumPalette.onAccentColor : Color.secondary)
                    .background(
                        state.searchExactMatch ? VellumPalette.accentColor : Color.primary.opacity(0.07),
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
            .help(settings.t("精确匹配（区分大小写且全词匹配）", "Exact Match (case-sensitive, whole word)"))

            if !state.searchHits.isEmpty {
                Text("\(state.activeSearchIndex + 1) / \(state.searchHits.count)")
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Button { state.previousSearchHit() } label: { Image(systemName: "chevron.up") }.buttonStyle(.plain)
                Button { state.nextSearchHit() } label: { Image(systemName: "chevron.down") }.buttonStyle(.plain)
            } else if state.hasSearchedCurrentQuery && !state.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("0 / 0")
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { state.showSearchBar = false }
                state.pdfView?.highlightedSelections = nil
            } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .vellumGlassRounded(VellumPalette.Radius.medium, interactive: true)
    }

    // MARK: - Apple Preview Contact Sheet Hero Zoom Transition

    private func pageAspectRatio(at pageIndex: Int) -> CGFloat {
        if let page = state.document?.page(at: pageIndex) {
            let b = page.bounds(for: .cropBox)
            if b.height > 0 { return b.width / b.height }
        }
        return 0.72
    }

    private func readerPageRect(for pageIndex: Int, paneSize: CGSize) -> CGRect {
        let fallbackRatio = pageAspectRatio(at: pageIndex)
        if let pdfView = state.pdfView, let doc = pdfView.document,
           pageIndex >= 0, pageIndex < doc.pageCount, let page = doc.page(at: pageIndex) {
            let appKitRect = pdfView.convert(page.bounds(for: pdfView.displayBox), from: page)
            let swiftRect = CGRect(
                x: appKitRect.minX,
                y: pdfView.bounds.height - appKitRect.maxY,
                width: appKitRect.width,
                height: appKitRect.height
            )
            if swiftRect.width > 40, swiftRect.height > 40,
               swiftRect.intersects(CGRect(origin: .zero, size: paneSize).insetBy(dx: -120, dy: -120)) {
                return swiftRect
            }
        }
        let maxH = max(120, paneSize.height - 40)
        let maxW = max(120, paneSize.width - 40)
        let w = min(maxW, maxH * fallbackRatio)
        let h = w / max(0.2, fallbackRatio)
        return CGRect(x: (paneSize.width - w) * 0.5, y: (paneSize.height - h) * 0.5, width: w, height: h)
    }

    private func fallbackCardRect(for pageIndex: Int, paneSize: CGSize) -> CGRect {
        let w: CGFloat = 164
        let h = min(w * 1.42, w / max(0.2, pageAspectRatio(at: pageIndex)))
        return CGRect(x: (paneSize.width - w) * 0.5, y: (paneSize.height - h) * 0.5, width: w, height: h)
    }

    private func unitAnchor(for rect: CGRect, in size: CGSize) -> UnitPoint {
        guard size.width > 1, size.height > 1 else { return .center }
        return UnitPoint(
            x: max(0.05, min(0.95, rect.midX / size.width)),
            y: max(0.05, min(0.95, rect.midY / size.height))
        )
    }

    private func renderHeroSnapshot(for pageIndex: Int) -> NSImage? {
        guard let doc = state.document, pageIndex >= 0, pageIndex < doc.pageCount,
              let page = doc.page(at: pageIndex) else { return nil }
        if let cached = ThumbnailImageCache.shared.anyCachedThumbnail(
            docID: ThumbnailImageCache.docKey(doc),
            mutationToken: state.pageMutationToken,
            index: pageIndex,
            rotation: page.rotation
        ) {
            return cached
        }
        return page.thumbnail(of: CGSize(width: 280, height: 392), for: .cropBox)
    }

    private func beginPreviewOpenAnimation(paneSize size: CGSize) {
        transitionGeneration += 1
        let gen = transitionGeneration
        let idx = max(0, min(max(0, state.pageCount - 1), state.currentPageIndex))

        isTransitioningContactSheet = true
        heroPageIndex = idx
        heroImage = renderHeroSnapshot(for: idx)
        heroRect = readerPageRect(for: idx, paneSize: size)
        heroCornerRadius = 0
        heroShadowOpacity = 0.14
        gridProgress = 0
        contactSheetMounted = true

        DispatchQueue.main.async {
            guard transitionGeneration == gen, state.showPageThumbnails else { return }
            let liveSize = paneSize.width > 1 ? paneSize : size
            let dstRect = contactSheetCardFrames[idx] ?? fallbackCardRect(for: idx, paneSize: liveSize)
            heroAnchor = unitAnchor(for: dstRect, in: liveSize)
            withAnimation(previewOpenAnimation) {
                heroRect = dstRect
                heroCornerRadius = VellumPalette.Radius.small
                heroShadowOpacity = 0.24
                gridProgress = 1
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.36) {
                guard transitionGeneration == gen else { return }
                heroPageIndex = nil
                heroImage = nil
                isTransitioningContactSheet = false
            }
        }
    }

    private func beginPreviewCloseAnimation(paneSize size: CGSize) {
        transitionGeneration += 1
        let gen = transitionGeneration
        let idx = max(0, min(max(0, state.pageCount - 1), pendingCloseTargetIndex ?? state.currentPageIndex))
        pendingCloseTargetIndex = nil

        isTransitioningContactSheet = true
        let cardRect = contactSheetCardFrames[idx] ?? fallbackCardRect(for: idx, paneSize: size)
        let dstRect = readerPageRect(for: idx, paneSize: size)
        heroAnchor = unitAnchor(for: cardRect, in: size)
        heroPageIndex = idx
        heroImage = renderHeroSnapshot(for: idx)
        heroRect = cardRect
        heroCornerRadius = VellumPalette.Radius.small
        heroShadowOpacity = 0.24
        contactSheetMounted = true

        withAnimation(previewCloseAnimation) {
            heroRect = dstRect
            heroCornerRadius = 0
            heroShadowOpacity = 0.08
            gridProgress = 0
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) {
            guard transitionGeneration == gen, !state.showPageThumbnails else { return }
            contactSheetMounted = false
            heroPageIndex = nil
            heroImage = nil
            isTransitioningContactSheet = false
        }
    }

    private var welcomeDropZone: some View {
        VStack(spacing: 18) {
            Image(systemName: "text.book.closed")
                .font(.system(size: 44, weight: .ultraLight))
                .foregroundStyle(VellumPalette.accentColor)
            Text("Vellum")
                .font(.system(size: 34, weight: .regular, design: .serif))
            Text(settings.t(
                "拖入任意文档，或按 ⌘O 打开\n划词即弹彩色标注 · 右键标签可左右分屏对比 · ⌃⌘F 纯净全屏",
                "Drop any PDF here or press ⌘O to open\nSelect text to annotate · Right-click a tab for Split View · ⌃⌘F Pure Full Screen"
            ))
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .lineSpacing(6)
            HStack(spacing: 12) {
                Button(settings.t("打开文件…", "Open File…"), action: onOpenFilePanel)
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)

                Button(settings.t("偏好设置", "Preferences")) { openSettings() }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
            }
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
        .background(VellumPalette.canvasBackground(colorScheme))
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard providers.contains(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        Task { @MainActor in
            let urls = await loadOrderedPDFURLs(from: providers)
            if let first = urls.first {
                onActivatePane()
                state.openFile(first)
            }
            for extra in urls.dropFirst() {
                WindowRouter.shared.routeExternalURL(extra)
            }
        }
        return true
    }
}
