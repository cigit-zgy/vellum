import AppKit
import SwiftUI
import VellumCore
import WebKit

/// Strictly offline, JS-disabled WKWebView wrapper for crisp vector SVG inspection.
private struct OfflineSVGWebView: NSViewRepresentable {
    let html: String
    let zoom: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground")
        webView.allowsMagnification = true
        webView.magnification = zoom
        webView.loadHTMLString(html, baseURL: nil)
        context.coordinator.lastHTML = html
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        if context.coordinator.lastHTML != html {
            context.coordinator.lastHTML = html
            webView.loadHTMLString(html, baseURL: nil)
        }
        if abs(webView.magnification - zoom) > 0.01 { webView.magnification = zoom }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var lastHTML: String = ""

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            if navigationAction.navigationType == .other,
               let url = navigationAction.request.url,
               url.scheme == "about" || url.absoluteString == "about:blank" {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
            }
        }
    }
}

private enum AssetCanvasBackdrop: String, CaseIterable {
    case checkerboard, white, dark

    var iconName: String {
        switch self {
        case .checkerboard: return "checkerboard.rectangle"
        case .white: return "square.fill"
        case .dark: return "moon.fill"
        }
    }

    func next() -> AssetCanvasBackdrop {
        switch self {
        case .checkerboard: return .white
        case .white: return .dark
        case .dark: return .checkerboard
        }
    }
}

private struct TransparencyCheckerboard: View {
    let cellSize: CGFloat = 12

    var body: some View {
        Canvas { ctx, size in
            let light = Color(white: 0.96)
            let mid = Color(white: 0.85)
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(light))
            let cols = Int(ceil(size.width / cellSize))
            let rows = Int(ceil(size.height / cellSize))
            var darkSquares = Path()
            for r in 0..<rows {
                for c in 0..<cols where (r + c) % 2 == 1 {
                    darkSquares.addRect(CGRect(x: CGFloat(c) * cellSize, y: CGFloat(r) * cellSize, width: cellSize, height: cellSize))
                }
            }
            ctx.fill(darkSquares, with: .color(mid))
        }
    }
}

/// Multi-format Scientific Asset Viewer for PSD, SVG, TIFF, PNG, JPEG, and WebP.
/// Supports Fit-to-Window auto-scaling, centered scroll canvas, pinch-to-zoom, double-click Fit/100%,
/// keyboard zoom (`⌘+`/`⌘-`/`⌘0`/`⌘9`), and transparency checkerboard backdrop.
public struct ScientificAssetView: View {
    @ObservedObject var state: ReaderState
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var showPreflightDetails: Bool = false
    @State private var cachedSVGHTML: String = ""
    @State private var viewportSize: CGSize = .zero
    @State private var pinchBaseZoom: CGFloat? = nil
    @State private var backdrop: AssetCanvasBackdrop = .checkerboard

    public init(state: ReaderState) {
        self.state = state
    }

    private func effectiveScale(for imageSize: CGSize) -> CGFloat {
        if state.assetAutoFit, viewportSize.width > 32, viewportSize.height > 32 {
            return ScientificAssetViewportGeometry.fitScale(imageSize: imageSize, viewportSize: viewportSize, padding: 48)
        }
        return ScientificAssetViewportGeometry.clampedZoom(state.assetZoomScale)
    }

    public var body: some View {
        ZStack(alignment: .bottomTrailing) {
            GeometryReader { geo in
                canvasContent(viewport: geo.size)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(colorScheme == .dark ? Color(white: 0.11) : Color(white: 0.94))
                    .onAppear {
                        viewportSize = geo.size
                        syncInitialBackdrop()
                    }
                    .onChange(of: geo.size) { _, newSize in
                        viewportSize = newSize
                        syncAutoFitZoomIfNeeded()
                    }
            }

            if let meta = state.assetMetadata {
                preflightPill(meta: meta)
                    .padding(.trailing, 18)
                    .padding(.bottom, 18)
            }
        }
        .onAppear {
            refreshSanitizedSVG()
            syncInitialBackdrop()
            syncAutoFitZoomIfNeeded()
        }
        .onChange(of: state.svgSourceText) { _, _ in refreshSanitizedSVG() }
        .onChange(of: state.fileURL) { _, _ in
            syncInitialBackdrop()
            syncAutoFitZoomIfNeeded()
        }
        .onChange(of: state.assetAutoFit) { _, _ in syncAutoFitZoomIfNeeded() }
        .onChange(of: colorScheme) { _, _ in refreshSanitizedSVG() }
    }

    private func syncInitialBackdrop() {
        let hasAlpha = state.assetMetadata?.hasAlpha ?? (state.documentKind == .psd)
        backdrop = hasAlpha ? .checkerboard : .white
    }

    private func syncAutoFitZoomIfNeeded() {
        guard state.assetAutoFit, let img = state.assetImage, viewportSize.width > 32, viewportSize.height > 32 else { return }
        let fit = ScientificAssetViewportGeometry.fitScale(imageSize: img.size, viewportSize: viewportSize, padding: 48)
        if abs(state.assetZoomScale - fit) > 0.005 {
            state.assetZoomScale = fit
        }
    }

    private func refreshSanitizedSVG() {
        guard state.documentKind == .svg, let rawSVG = state.svgSourceText else {
            cachedSVGHTML = ""
            return
        }
        cachedSVGHTML = ScientificAssetInspector.sanitizeSVGForOfflinePreview(rawSVG, isDarkBackground: colorScheme == .dark).html
    }

    @ViewBuilder
    private func canvasContent(viewport: CGSize) -> some View {
        if state.documentKind == .svg, state.svgSourceText != nil {
            OfflineSVGWebView(html: cachedSVGHTML, zoom: ScientificAssetViewportGeometry.clampedZoom(state.assetZoomScale))
        } else if let nsImage = state.assetImage {
            let scale = effectiveScale(for: nsImage.size)
            let display = ScientificAssetViewportGeometry.displaySize(imageSize: nsImage.size, scale: scale)
            let pinch = MagnifyGesture()
                .onChanged { value in
                    if pinchBaseZoom == nil { pinchBaseZoom = scale }
                    state.assetAutoFit = false
                    state.assetZoomScale = ScientificAssetViewportGeometry.clampedZoom((pinchBaseZoom ?? scale) * value.magnification)
                }
                .onEnded { _ in
                    pinchBaseZoom = nil
                }

            ScrollView([.horizontal, .vertical]) {
                ZStack {
                    Color.clear
                        .frame(
                            minWidth: max(viewport.width, display.width + 96),
                            minHeight: max(viewport.height, display.height + 96)
                        )
                    ZStack {
                        imageBackdrop
                        Image(nsImage: nsImage)
                            .resizable()
                            .interpolation(.high)
                            .antialiased(true)
                            .aspectRatio(contentMode: .fit)
                    }
                    .frame(width: display.width, height: display.height)
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .shadow(color: .black.opacity(0.22), radius: 14, y: 6)
                    .onTapGesture(count: 2) {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            if state.assetAutoFit {
                                state.assetAutoFit = false
                                state.assetZoomScale = 1.0
                            } else {
                                state.assetAutoFit = true
                                syncAutoFitZoomIfNeeded()
                            }
                        }
                    }
                }
            }
            .gesture(pinch)
        } else {
            VStack(spacing: 12) {
                Image(systemName: "photo.badge.exclamationmark")
                    .font(.system(size: 36))
                    .foregroundStyle(.secondary)
                Text(state.assetLoadError ?? settings.t("无法解析该科研素材文件", "Unable to render scientific asset"))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
                Button(settings.t("重新加载", "Reload")) {
                    state.reloadCurrentDocumentPreservingPosition(fromExternalWatcher: false)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(32)
        }
    }

    @ViewBuilder
    private var imageBackdrop: some View {
        switch backdrop {
        case .checkerboard:
            TransparencyCheckerboard()
        case .white:
            Color.white
        case .dark:
            Color(white: 0.14)
        }
    }

    private func preflightRows(meta: ScientificAssetMetadata) -> [(String, String)] {
        var rows: [(String, String)] = []
        if let w = meta.pixelWidth, let h = meta.pixelHeight {
            rows.append((settings.t("尺寸", "Dimensions"), "\(w) × \(h) px"))
        }
        if let dx = meta.dpiX, let dy = meta.dpiY {
            rows.append(("DPI", String(format: "%.0f × %.0f", dx, dy)))
        } else if meta.kind == .svg {
            rows.append((settings.t("分辨率", "Resolution"), settings.t("无限矢量", "Infinite Vector")))
        }
        if let model = meta.colorModel { rows.append((settings.t("色彩空间", "Color Space"), model)) }
        if let depth = meta.bitDepth { rows.append((settings.t("位深", "Bit Depth"), "\(depth)-bit")) }
        if let alpha = meta.hasAlpha {
            rows.append((settings.t("透明通道", "Alpha"), alpha ? settings.t("包含", "Yes") : settings.t("无", "No")))
        }
        rows.append((settings.t("文件大小", "File Size"), ByteCountFormatter.string(fromByteCount: meta.fileSizeBytes, countStyle: .file)))
        return rows
    }

    private func preflightPill(meta: ScientificAssetMetadata) -> some View {
        let ready = meta.isJournalPrintReady
        let displayedZoom: CGFloat = {
            if let img = state.assetImage { return effectiveScale(for: img.size) }
            return ScientificAssetViewportGeometry.clampedZoom(state.assetZoomScale)
        }()
        return VStack(alignment: .trailing, spacing: 8) {
            if showPreflightDetails {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(settings.t("期刊素材预检", "Journal Asset Preflight")).font(.system(size: 12, weight: .semibold))
                        Spacer()
                        Text(ready ? settings.t("满足印刷", "Print Ready") : settings.t("低于 300 DPI", "< 300 DPI"))
                            .font(.system(size: 10.5, weight: .semibold))
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background((ready ? Color.green : Color.orange).opacity(0.18), in: Capsule())
                            .foregroundStyle(ready ? .green : .orange)
                    }
                    Divider()
                    ForEach(preflightRows(meta: meta), id: \.0) { label, val in
                        HStack {
                            Text(label).font(.system(size: 11.5)).foregroundStyle(.secondary)
                            Spacer()
                            Text(val).font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        }
                    }
                    if meta.svgStrippedScriptCount > 0 {
                        Text(settings.t("离线沙盒已拦截 \(meta.svgStrippedScriptCount) 处脚本/事件", "Offline sandbox stripped \(meta.svgStrippedScriptCount) script/event(s)"))
                            .font(.system(size: 10.5)).foregroundStyle(.orange)
                    }
                }
                .padding(12)
                .frame(width: 260)
                .vellumGlassRounded(VellumPalette.Radius.medium, interactive: true)
            }

            HStack(spacing: 8) {
                Button { state.zoomOut() } label: { Image(systemName: "minus.magnifyingglass") }.buttonStyle(.plain)
                Button { state.zoomActualSize() } label: {
                    Text("\(Int((displayedZoom * 100).rounded()))%").font(.system(size: 11.5, design: .monospaced)).frame(minWidth: 42)
                }
                .buttonStyle(.plain)
                .help(settings.t("100% 实际像素大小 (⌘0)", "Actual Size 100% (⌘0)"))
                Button { state.zoomIn() } label: { Image(systemName: "plus.magnifyingglass") }.buttonStyle(.plain)
                Button {
                    state.zoomToFit()
                    syncAutoFitZoomIfNeeded()
                } label: {
                    Image(systemName: state.assetAutoFit ? "arrow.down.right.and.arrow.up.left.circle.fill" : "arrow.down.right.and.arrow.up.left")
                        .foregroundStyle(state.assetAutoFit ? VellumPalette.accentColor : .primary)
                }
                .buttonStyle(.plain)
                .help(settings.t("适应窗口 (⌘9)", "Fit to Window (⌘9)"))

                if state.assetImage != nil {
                    Divider().frame(height: 14)
                    Button { backdrop = backdrop.next() } label: { Image(systemName: backdrop.iconName) }
                        .buttonStyle(.plain)
                        .help(settings.t("切换画布底纹（棋盘格 / 白色 / 深色）", "Cycle canvas backdrop (Checkerboard / White / Dark)"))
                    Button { state.copyScientificAssetToPasteboard() } label: { Image(systemName: "doc.on.doc") }
                        .buttonStyle(.plain)
                        .help(settings.t("复制图像到剪贴板", "Copy image to clipboard"))
                }

                Button { WindowRouter.shared.lastActiveWorkspace?.showCompressionSheet = true } label: {
                    Image(systemName: "archivebox")
                }
                .buttonStyle(.plain)
                .help(settings.t("压缩素材或打包归档 (⌥⌘C)", "Compress asset or package archive (⌥⌘C)"))

                Divider().frame(height: 14)
                Button { withAnimation(.easeInOut(duration: 0.16)) { showPreflightDetails.toggle() } } label: {
                    HStack(spacing: 5) {
                        Circle().fill(ready ? Color.green : Color.orange).frame(width: 7, height: 7)
                        Text(compactSummary(meta: meta)).font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        Image(systemName: showPreflightDetails ? "chevron.down" : "chevron.up")
                            .font(.system(size: 9.5, weight: .semibold)).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .vellumGlassRounded(VellumPalette.Radius.medium, interactive: true)
        }
    }

    private func compactSummary(meta: ScientificAssetMetadata) -> String {
        var parts = [meta.kind.rawValue.uppercased()]
        if let w = meta.pixelWidth, let h = meta.pixelHeight { parts.append("\(w)×\(h)") }
        if let dx = meta.dpiX { parts.append("\(Int(dx.rounded())) DPI") }
        else if meta.kind == .svg { parts.append("Vector") }
        if let model = meta.colorModel, meta.kind != .svg { parts.append(model) }
        return parts.joined(separator: " · ")
    }
}
