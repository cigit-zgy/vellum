import AppKit
import PDFKit
import SwiftUI

/// Async thumbnail card matching Apple Preview's sidebar thumbnail style,
/// always displaying physical 1-based page numbers (1, 2, 3...).
private struct SidebarThumbnailCell: View {
    let doc: PDFDocument
    let page: PDFPage
    let pageIndex: Int
    let mutationToken: Int
    let isCurrent: Bool

    @State private var image: NSImage? = nil

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                } else {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                        .aspectRatio(0.72, contentMode: .fit)
                }
            }
            .frame(maxWidth: 132, maxHeight: 186)
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .strokeBorder(
                        isCurrent ? Color.accentColor : Color.black.opacity(0.14),
                        lineWidth: isCurrent ? 2.5 : 0.6
                    )
            )
            .shadow(color: .black.opacity(isCurrent ? 0.22 : 0.12), radius: isCurrent ? 5 : 2.5, y: 1.5)

            // Physical 1-based page number (always starts from 1)
            Text("\(pageIndex + 1)")
                .font(.system(size: 11.5, weight: isCurrent ? .semibold : .regular, design: .monospaced))
                .foregroundStyle(isCurrent ? Color.white : .secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 1.5)
                .background(
                    isCurrent ? Color.accentColor : Color.clear,
                    in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                )
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .task(id: "\(ObjectIdentifier(doc))-\(mutationToken)-\(pageIndex)-\(page.rotation)") {
            image = await ThumbnailImageCache.shared.loadThumbnailAsync(
                for: page,
                docID: ObjectIdentifier(doc),
                mutationToken: mutationToken,
                index: pageIndex,
                pixelWidth: 136
            )
        }
    }
}

/// 1:1 Apple Preview native translucent sidebar — no redundant in-sidebar tab bar;
/// mode switching lives in the Preview top-left Sidebar dropdown (⌥⌘1 / ⌥⌘2 / ⌥⌘3 / ⌥⌘4 / ⌥⌘6).
struct SidebarView: View {
    @ObservedObject var state: ReaderState
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        Group {
            switch state.sidebarTab {
            case .thumbnails:
                if let doc = state.document, doc.pageCount > 0 {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 12) {
                                ForEach(0..<doc.pageCount, id: \.self) { idx in
                                    if let page = doc.page(at: idx) {
                                        SidebarThumbnailCell(
                                            doc: doc,
                                            page: page,
                                            pageIndex: idx,
                                            mutationToken: state.pageMutationToken,
                                            isCurrent: state.currentPageIndex == idx
                                        )
                                        .id(idx)
                                        .onTapGesture {
                                            state.jumpToPage(idx + 1)
                                        }
                                    }
                                }
                            }
                            .padding(.vertical, 12)
                            .padding(.horizontal, 10)
                        }
                        .onChange(of: state.currentPageIndex) { _, newIdx in
                            withAnimation(.easeOut(duration: 0.20)) {
                                proxy.scrollTo(newIdx, anchor: .center)
                            }
                        }
                    }
                } else {
                    emptyHint(settings.t("打开文档后显示页面缩略图", "Open a PDF to browse thumbnails"))
                }

            case .outline:
                if state.outlineNodes.isEmpty {
                    emptyHint(settings.t("该文档没有内置目录", "No Table of Contents"))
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
                                if let page = node.destination?.page, let doc = state.document {
                                    Text("\(doc.index(for: page) + 1)")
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
        .navigationSplitViewColumnWidth(min: 185, ideal: 215, max: 320)
    }

    private var annotationsTab: some View {
        VStack(spacing: 0) {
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
                    "Select text to highlight or annotate"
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
                                    Text(settings.t("第 \(item.pageIndex + 1) 页", "Page \(item.pageIndex + 1)"))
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
