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
        if abs(webView.magnification - zoom) > 0.01 {
            webView.magnification = zoom
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var lastHTML: String = ""

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            // Fail-closed offline sandbox: allow only initial loadHTMLString (`about:blank`), block all external URLs.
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

/// Multi-format Scientific Asset Viewer for PSD, SVG, TIFF, PNG, JPEG, and WebP
/// with a collapsible Journal-Submission Preflight Pill (dimensions, DPI, color model, alpha, size).
public struct ScientificAssetView: View {
    @ObservedObject var state: ReaderState
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.colorScheme) private var colorScheme

    @State private var zoom: CGFloat = 1.0
    @State private var showPreflightDetails: Bool = false
    @State private var cachedSVGHTML: String = ""

    public init(state: ReaderState) {
        self.state = state
    }

    public var body: some View {
        ZStack(alignment: .bottomTrailing) {
            canvasContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(colorScheme == .dark ? Color(white: 0.11) : Color(white: 0.94))

            if let meta = state.assetMetadata {
                preflightPill(meta: meta)
                    .padding(.trailing, 18)
                    .padding(.bottom, 18)
            }
        }
        .onAppear {
            refreshSanitizedSVG()
        }
        .onChange(of: state.svgSourceText) { _, _ in
            refreshSanitizedSVG()
        }
        .onChange(of: colorScheme) { _, _ in
            refreshSanitizedSVG()
        }
    }

    private func refreshSanitizedSVG() {
        guard state.documentKind == .svg, let rawSVG = state.svgSourceText else {
            cachedSVGHTML = ""
            return
        }
        cachedSVGHTML = ScientificAssetInspector.sanitizeSVGForOfflinePreview(
            rawSVG,
            isDarkBackground: colorScheme == .dark
        ).html
    }

    @ViewBuilder
    private var canvasContent: some View {
        if state.documentKind == .svg, state.svgSourceText != nil {
            OfflineSVGWebView(html: cachedSVGHTML, zoom: zoom)
        } else if let nsImage = state.assetImage {
            ScrollView([.horizontal, .vertical]) {
                Image(nsImage: nsImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(
                        width: max(64, nsImage.size.width * zoom),
                        height: max(64, nsImage.size.height * zoom)
                    )
                    .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
                    .padding(48)
            }
        } else {
            VStack(spacing: 10) {
                Image(systemName: "photo.badge.exclamationmark")
                    .font(.system(size: 32))
                    .foregroundStyle(.secondary)
                Text(settings.t("无法解析该科研素材文件", "Unable to render scientific asset"))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func preflightPill(meta: ScientificAssetMetadata) -> some View {
        VStack(alignment: .trailing, spacing: 8) {
            if showPreflightDetails {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(settings.t("期刊素材预检", "Journal Asset Preflight"))
                            .font(.system(size: 12, weight: .semibold))
                        Spacer()
                        statusBadge(meta: meta)
                    }
                    Divider()
                    if let w = meta.pixelWidth, let h = meta.pixelHeight {
                        metaRow(settings.t("尺寸", "Dimensions"), "\(w) × \(h) px")
                    }
                    if let dx = meta.dpiX, let dy = meta.dpiY {
                        metaRow("DPI", String(format: "%.0f × %.0f", dx, dy))
                    } else if meta.kind == .svg {
                        metaRow(settings.t("分辨率", "Resolution"), settings.t("无限矢量", "Infinite Vector"))
                    }
                    if let model = meta.colorModel {
                        metaRow(settings.t("色彩空间", "Color Space"), model)
                    }
                    if let depth = meta.bitDepth {
                        metaRow(settings.t("位深", "Bit Depth"), "\(depth)-bit")
                    }
                    if let alpha = meta.hasAlpha {
                        metaRow(settings.t("透明通道", "Alpha"), alpha ? settings.t("包含", "Yes") : settings.t("无", "No"))
                    }
                    metaRow(settings.t("文件大小", "File Size"), ByteCountFormatter.string(fromByteCount: meta.fileSizeBytes, countStyle: .file))
                    if meta.svgStrippedScriptCount > 0 {
                        Text(settings.t(
                            "离线沙盒已拦截 \(meta.svgStrippedScriptCount) 处脚本/事件",
                            "Offline sandbox stripped \(meta.svgStrippedScriptCount) script/event(s)"
                        ))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                    }
                }
                .padding(12)
                .frame(width: 260)
                .vellumGlassRounded(VellumPalette.Radius.medium, interactive: true)
            }

            HStack(spacing: 8) {
                Button {
                    zoom = max(0.25, zoom / 1.2)
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                }
                .buttonStyle(.plain)

                Button {
                    zoom = 1.0
                } label: {
                    Text("\(Int((zoom * 100).rounded()))%")
                        .font(.system(size: 11.5, design: .monospaced))
                        .frame(minWidth: 40)
                }
                .buttonStyle(.plain)

                Button {
                    zoom = min(8.0, zoom * 1.2)
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                }
                .buttonStyle(.plain)

                Divider().frame(height: 14)

                if state.assetImage != nil {
                    Button {
                        state.copyScientificAssetToPasteboard()
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .buttonStyle(.plain)
                    .help(settings.t("复制图像到剪贴板", "Copy image to clipboard"))
                }

                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        showPreflightDetails.toggle()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(meta.isJournalPrintReady ? Color.green : Color.orange)
                            .frame(width: 7, height: 7)
                        Text(compactSummary(meta: meta))
                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        Image(systemName: showPreflightDetails ? "chevron.down" : "chevron.up")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.secondary)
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
        var parts: [String] = []
        parts.append(meta.kind.rawValue.uppercased())
        if let w = meta.pixelWidth, let h = meta.pixelHeight {
            parts.append("\(w)×\(h)")
        }
        if let dx = meta.dpiX {
            parts.append("\(Int(dx.rounded())) DPI")
        } else if meta.kind == .svg {
            parts.append("Vector")
        }
        if let model = meta.colorModel, meta.kind != .svg {
            parts.append(model)
        }
        return parts.joined(separator: " · ")
    }

    private func statusBadge(meta: ScientificAssetMetadata) -> some View {
        Text(meta.isJournalPrintReady
             ? settings.t("满足印刷", "Print Ready")
             : settings.t("低于 300 DPI", "< 300 DPI"))
            .font(.system(size: 10.5, weight: .semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(
                (meta.isJournalPrintReady ? Color.green : Color.orange).opacity(0.18),
                in: Capsule()
            )
            .foregroundStyle(meta.isJournalPrintReady ? .green : .orange)
    }

    private func metaRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
        }
    }
}
