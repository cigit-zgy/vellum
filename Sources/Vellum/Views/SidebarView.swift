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

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $state.sidebarTab) {
                ForEach(SidebarTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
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
                    NativeThumbnailView(
                        pdfView: state.pdfView,
                        reloadToken: state.reloadTriggerCount,
                        attachToken: state.pdfViewAttachToken
                    )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    emptyHint("打开 PDF 后显示页面缩略图")
                }

            case .outline:
                if state.outlineNodes.isEmpty {
                    emptyHint("该 PDF 没有内置目录")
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

            case .search:
                VStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        TextField("搜索全文…", text: $state.searchQuery)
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
                        emptyHint(state.searchQuery.isEmpty ? "输入关键词并回车搜索" : "没有匹配项")
                    } else {
                        List(Array(state.searchHits.enumerated()), id: \.element.id) { idx, hit in
                            Button {
                                state.selectSearchHit(at: idx, focus: hit)
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("第 \(hit.pageLabel) 页")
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
        }
        .frame(minWidth: 190, idealWidth: 220, maxWidth: 320)
    }

    @ViewBuilder
    private func emptyHint(_ text: String) -> some View {
        VStack {
            Spacer()
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding()
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
