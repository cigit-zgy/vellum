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

    var body: some View {
        VStack(spacing: 0) {
            // Pure icon-only tab selector (no text labels)
            HStack(spacing: 4) {
                ForEach(SidebarTab.allCases) { tab in
                    Button {
                        state.sidebarTab = tab
                    } label: {
                        Image(systemName: iconName(for: tab))
                            .font(.system(size: 13.5, weight: state.sidebarTab == tab ? .semibold : .regular))
                            .frame(maxWidth: .infinity, minHeight: 28)
                            .background(
                                state.sidebarTab == tab ? Color.accentColor.opacity(0.18) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                            )
                            .foregroundStyle(state.sidebarTab == tab ? Color.accentColor : .secondary)
                    }
                    .buttonStyle(.plain)
                    .help(tab.label(english: settings.isEnglish))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)

            Divider()

            switch state.sidebarTab {
            case .thumbnails:
                if state.document != nil {
                    VStack(spacing: 0) {
                        HStack {
                            Text(settings.t("共 \(state.pageCount) 页", "\(state.pageCount) pages"))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    state.togglePageThumbnails()
                                }
                            } label: {
                                Label(
                                    state.showPageThumbnails
                                        ? settings.t("返回阅读", "Reader")
                                        : settings.t("管理页面", "Manage"),
                                    systemImage: "square.grid.2x2"
                                )
                                .font(.system(size: 11, weight: .medium))
                            }
                            .buttonStyle(.borderless)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)

                        Divider()

                        NativeThumbnailView(
                            pdfView: state.pdfView,
                            reloadToken: state.reloadTriggerCount,
                            attachToken: state.pdfViewAttachToken
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    emptyHint(settings.t("打开 PDF 后显示页面缩略图", "Open a PDF to browse thumbnails"))
                }

            case .outline:
                if state.outlineNodes.isEmpty {
                    emptyHint(settings.t("该文档没有内置目录", "No table of contents in this document"))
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
        .frame(minWidth: 210, idealWidth: 240, maxWidth: 340)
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
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    Button {
                        state.annotationColorFilter = nil
                    } label: {
                        Text(settings.t("全部", "All"))
                            .font(.system(size: 11, weight: state.annotationColorFilter == nil ? .semibold : .regular))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(
                                state.annotationColorFilter == nil ? Color.accentColor.opacity(0.20) : Color.clear,
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)

                    ForEach(AnnotationColor.allCases) { swatch in
                        Button {
                            state.annotationColorFilter = (state.annotationColorFilter == swatch) ? nil : swatch
                        } label: {
                            Circle()
                                .fill(swatch.swiftUIColor)
                                .frame(width: 15, height: 15)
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

                HStack(spacing: 6) {
                    Text(settings.t("共 \(state.filteredAnnotations.count) 条标注", "\(state.filteredAnnotations.count) notes"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        state.copyAnnotationsAsMarkdown()
                    } label: {
                        Label(settings.t("复制摘录", "Copy Notes"), systemImage: "doc.on.doc")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.borderless)
                    .help(settings.t("复制为 Markdown 笔记摘录", "Copy annotations as Markdown"))

                    Button {
                        state.exportAnnotationsToMarkdownFile()
                    } label: {
                        Label(settings.t("导出", "Export"), systemImage: "square.and.arrow.up")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.borderless)
                    .help(settings.t("导出为笔记文件", "Export annotations file"))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            Divider()

            if state.filteredAnnotations.isEmpty {
                emptyHint(settings.t(
                    "划词选中文字即可弹出彩色标注气泡\n支持荧光高亮、下划线、删除线与便签笔记",
                    "Select any text to open the color bubble\nSupports Highlight, Underline, Strikethrough & Notes"
                ))
            } else {
                List(state.filteredAnnotations) { item in
                    Button {
                        state.jumpToAnnotation(item)
                    } label: {
                        HStack(alignment: .top, spacing: 8) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(item.color.swiftUIColor)
                                .frame(width: 4)
                                .padding(.vertical, 2)

                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 5) {
                                    Image(systemName: item.kind.iconName)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                    Text(item.kind.label(english: settings.isEnglish))
                                        .font(.system(size: 10.5, weight: .medium))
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
                                    .background(.quaternary.opacity(0.65), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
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
