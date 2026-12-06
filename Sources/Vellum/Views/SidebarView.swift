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
            Picker("", selection: $state.sidebarTab) {
                ForEach(SidebarTab.allCases) { tab in
                    Text(tab.label(english: settings.isEnglish)).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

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
                    emptyHint(settings.t("该 PDF 没有内置目录", "No table of contents in this PDF"))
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

            case .search:
                searchTab
            }
        }
        .frame(minWidth: 210, idealWidth: 240, maxWidth: 340)
    }

    private var annotationsTab: some View {
        VStack(spacing: 0) {
            // Color filter row + Markdown export buttons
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
                                        state.annotationColorFilter == swatch ? Color.primary : Color.black.opacity(0.18),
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
                        Label(settings.t("复制 MD", "Copy MD"), systemImage: "doc.on.doc")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.borderless)
                    .help(settings.t("复制为 Markdown 摘录", "Copy annotations as Markdown"))

                    Button {
                        state.exportAnnotationsToMarkdownFile()
                    } label: {
                        Label(settings.t("导出", "Export"), systemImage: "square.and.arrow.up")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.borderless)
                    .help(settings.t("导出为 .md 文件", "Export annotations to .md file"))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            Divider()

            if state.filteredAnnotations.isEmpty {
                emptyHint(settings.t(
                    "划词选中文字即可弹出彩色标注气泡\n支持高亮、下划线、删除线与便签笔记",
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
                                    Text(settings.t("第 \(item.pageLabel) 页", "p.\(item.pageLabel)"))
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

    private var searchTab: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField(settings.t("搜索全文…", "Search document…"), text: $state.searchQuery)
                    .textFieldStyle(.plain)
                    .onSubmit { state.performSearch(state.searchQuery) }
                if !state.searchQuery.isEmpty {
                    Button {
                        state.searchQuery = ""
                        state.performSearch("")
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
            .padding(.horizontal, 10)
            .padding(.top, 8)

            if state.searchHits.isEmpty {
                emptyHint(state.searchQuery.isEmpty
                    ? settings.t("输入关键词并回车搜索", "Type keywords and press Return")
                    : settings.t("没有匹配项", "No matches found"))
            } else {
                List(Array(state.searchHits.enumerated()), id: \.element.id) { idx, hit in
                    Button {
                        state.selectSearchHit(at: idx, focus: hit)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(settings.t("第 \(hit.pageLabel) 页", "Page \(hit.pageLabel)"))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(idx == state.activeSearchIndex ? Color.accentColor : .secondary)
                            Text(hit.snippet)
                                .font(.system(size: 12))
                                .lineLimit(2)
                                .foregroundStyle(.primary)
                        }
                        .padding(.vertical, 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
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
