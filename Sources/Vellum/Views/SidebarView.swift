import AppKit
import PDFKit
import SwiftUI

struct NativeThumbnailView: NSViewRepresentable {
    weak var pdfView: PDFView?
    let reloadToken: Int
    let attachToken: Int

    func makeNSView(context: Context) -> PDFThumbnailView {
        let tv = PDFThumbnailView()
        tv.thumbnailSize = NSSize(width: 128, height: 168)
        tv.backgroundColor = .clear
        tv.pdfView = pdfView
        return tv
    }

    func updateNSView(_ tv: PDFThumbnailView, context: Context) {
        if tv.pdfView !== pdfView {
            tv.pdfView = pdfView
        }
        _ = reloadToken
        _ = attachToken
    }
}

struct SidebarView: View {
    @ObservedObject var state: ReaderState
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            // Minimal 3-icon switcher (Pages / Outline / Notes) — T3 Code Claude chrome
            HStack(spacing: 4) {
                ForEach(SidebarTab.allCases) { tab in
                    Button {
                        state.sidebarTab = tab
                    } label: {
                        Image(systemName: iconName(for: tab))
                            .font(.system(size: 13.5, weight: state.sidebarTab == tab ? .semibold : .regular))
                            .frame(maxWidth: .infinity, minHeight: 28)
                            .background(
                                state.sidebarTab == tab ? VellumPalette.controlSurface(colorScheme) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                            )
                            .foregroundStyle(state.sidebarTab == tab ? VellumPalette.accent(colorScheme) : .secondary)
                    }
                    .buttonStyle(.plain)
                    .help(tab.label(english: settings.isEnglish))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)

            Rectangle()
                .fill(VellumPalette.hairlineBorder(colorScheme))
                .frame(height: 0.5)

            switch state.sidebarTab {
            case .thumbnails:
                if state.document != nil {
                    NativeThumbnailView(
                        pdfView: state.pdfView,
                        reloadToken: state.reloadTriggerCount,
                        attachToken: state.pdfViewAttachToken
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    emptyHint(settings.t("打开文档后显示页面缩略图", "Open a PDF to browse thumbnails"))
                }

            case .outline:
                if state.outlineNodes.isEmpty {
                    emptyHint(settings.t("该文档没有内置目录", "No table of contents"))
                } else {
                    List(state.outlineNodes, children: \.children) { node in
                        Button {
                            if let dest = node.destination {
                                state.pdfView?.go(to: dest)
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Text(node.label)
                                    .lineLimit(2)
                                    .font(.system(size: 12.5))
                                Spacer(minLength: 4)
                                if !node.pageLabel.isEmpty {
                                    Text(node.pageLabel)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .listStyle(.sidebar)
                }

            case .annotations:
                annotationsTab
            }
        }
        .frame(minWidth: 200, idealWidth: 230, maxWidth: 320)
    }

    private func iconName(for tab: SidebarTab) -> String {
        switch tab {
        case .thumbnails: return "square.grid.2x2"
        case .outline: return "list.bullet.indent"
        case .annotations: return "highlighter"
        }
    }

    private var annotationsTab: some View {
        VStack(spacing: 0) {
            // Minimal color filter strip only (no Copy Notes / Export buttons)
            if !state.annotations.isEmpty {
                HStack(spacing: 7) {
                    ForEach(AnnotationColor.allCases) { swatch in
                        Button {
                            state.annotationColorFilter = (state.annotationColorFilter == swatch) ? nil : swatch
                        } label: {
                            Circle()
                                .fill(swatch.swiftUIColor)
                                .frame(width: 14, height: 14)
                                .overlay(
                                    Circle().strokeBorder(
                                        state.annotationColorFilter == swatch ? Color.primary : Color.black.opacity(0.24),
                                        lineWidth: state.annotationColorFilter == swatch ? 1.8 : 0.7
                                    )
                                )
                        }
                        .buttonStyle(.plain)
                        .help(swatch.label(english: settings.isEnglish))
                    }
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                Divider()
            }

            if state.filteredAnnotations.isEmpty {
                emptyHint(settings.t(
                    "划词选中文字即可添加标注",
                    "Select text to annotate"
                ))
            } else {
                List(state.filteredAnnotations) { item in
                    Button {
                        state.jumpToAnnotation(item)
                    } label: {
                        HStack(alignment: .top, spacing: 8) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(item.color.swiftUIColor)
                                .frame(width: 3.5)
                                .padding(.vertical, 2)

                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 5) {
                                    Image(systemName: item.kind.iconName)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text(settings.t("第 \(item.pageLabel) 页", "Page \(item.pageLabel)"))
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }

                                if !item.quotedText.isEmpty {
                                    Text(item.quotedText)
                                        .font(.system(size: 12))
                                        .lineLimit(3)
                                        .foregroundStyle(.primary)
                                }

                                if !item.noteText.isEmpty {
                                    HStack(alignment: .top, spacing: 4) {
                                        Image(systemName: "note.text")
                                            .font(.system(size: 10))
                                            .foregroundStyle(Color.accentColor)
                                            .padding(.top, 2)
                                        Text(item.noteText)
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(3)
                                    }
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 4)
                                    .background(.quaternary.opacity(0.65), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                }
                            }
                        }
                        .padding(.vertical, 3)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(role: .destructive) {
                            state.deleteAnnotation(item.annotation, on: item.page)
                        } label: {
                            Label(settings.t("删除标注", "Delete Annotation"), systemImage: "trash")
                        }
                    }
                }
                .listStyle(.sidebar)
            }
        }
    }

    @ViewBuilder
    private func emptyHint(_ text: String) -> some View {
        VStack {
            Spacer()
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(4)
                .padding()
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
