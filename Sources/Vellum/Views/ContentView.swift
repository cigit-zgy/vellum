import AppKit
import SwiftUI
import UniformTypeIdentifiers

public struct ContentView: View {
    @ObservedObject public var state: ReaderState
    @State private var pageInput: String = "1"
    @FocusState private var searchFieldFocused: Bool

    public init(state: ReaderState) {
        self.state = state
    }

    public var body: some View {
        NavigationSplitView(columnVisibility: Binding(
            get: { state.showSidebar ? .all : .detailOnly },
            set: { state.showSidebar = ($0 != .detailOnly) }
        )) {
            SidebarView(state: state)
        } detail: {
            ZStack(alignment: .top) {
                if state.document != nil {
                    VellumPDFView(state: state)
                        .ignoresSafeArea(.container, edges: .bottom)
                } else {
                    welcomeDropZone
                }

                // Inline Preview-style Find bar (Cmd+F)
                if state.showSearchBar && state.document != nil {
                    findBar
                        .padding(.top, 10)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }

                // Subtle bottom status pill for hot-reload / SyncTeX feedback
                if let msg = state.statusMessage {
                    VStack {
                        Spacer()
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                                .foregroundStyle(.green)
                            Text(msg)
                                .font(.system(size: 12, weight: .medium))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 0.5))
                        .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
                        .padding(.bottom, 18)
                    }
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
        }
        .navigationTitle(state.fileURL?.lastPathComponent ?? "Vellum")
        .navigationSubtitle(state.pageCount > 0 ? "第 \(state.currentPageIndex + 1) / \(state.pageCount) 页" : "macOS 原生 PDF 阅读器")
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button {
                    openFilePanel()
                } label: {
                    Label("打开", systemImage: "folder")
                }
                .help("打开 PDF (⌘O)")
            }

            ToolbarItemGroup(placement: .principal) {
                if state.document != nil {
                    HStack(spacing: 4) {
                        Button { state.goToPreviousPage() } label: {
                            Image(systemName: "chevron.left")
                        }
                        .help("上一页")

                        TextField("", text: $pageInput)
                            .frame(width: 44)
                            .multilineTextAlignment(.center)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                            .onSubmit {
                                if let num = Int(pageInput.trimmingCharacters(in: .whitespaces)) {
                                    state.jumpToPage(num)
                                }
                            }

                        Text("/ \(state.pageCount)")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.secondary)

                        Button { state.goToNextPage() } label: {
                            Image(systemName: "chevron.right")
                        }
                        .help("下一页")
                    }
                }
            }

            ToolbarItemGroup(placement: .primaryAction) {
                if state.document != nil {
                    Button { state.zoomOut() } label: { Image(systemName: "minus.magnifyingglass") }
                        .help("缩小 (⌘-)")
                    Button { state.zoomToFit() } label: {
                        Text("\(state.scalePercent)%")
                            .font(.system(size: 11.5, design: .monospaced))
                            .frame(minWidth: 40)
                    }
                    .help("适应窗口宽度 (⌘9)")
                    Button { state.zoomIn() } label: { Image(systemName: "plus.magnifyingglass") }
                        .help("放大 (⌘+)")

                    Picker("版式", selection: $state.displayLayout) {
                        ForEach(DisplayLayoutMode.allCases) { mode in
                            Label(mode.rawValue, systemImage: mode.iconName).tag(mode)
                        }
                    }
                    .pickerStyle(.menu)
                    .help("切换单页 / 连续 / 双页对照")

                    Picker("外观", selection: Binding(
                        get: { state.appearance },
                        set: { state.setAppearance($0) }
                    )) {
                        ForEach(ReadingAppearance.allCases) { app in
                            Label(app.rawValue, systemImage: app.iconName).tag(app)
                        }
                    }
                    .pickerStyle(.menu)
                    .help("5K 护眼外观（原色 / 暖羊皮纸 / 深色护眼）")

                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            state.showSearchBar.toggle()
                        }
                        if state.showSearchBar {
                            searchFieldFocused = true
                        }
                    } label: {
                        Label("搜索", systemImage: "magnifyingglass")
                    }
                    .help("搜索全文 (⌘F)")

                    Button {
                        state.reloadCurrentDocumentPreservingPosition()
                    } label: {
                        Label("刷新", systemImage: "arrow.clockwise")
                    }
                    .help("手动无感刷新并保持当前位置 (⌘R)")
                }
            }
        }
        .onChange(of: state.currentPageIndex) { _, newIdx in
            pageInput = "\(newIdx + 1)"
        }
        .onChange(of: state.showSearchBar) { _, shown in
            if shown { searchFieldFocused = true }
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleDrop(providers)
        }
        .frame(minWidth: 760, minHeight: 540)
    }

    private var findBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("搜索文档…", text: $state.searchQuery)
                .textFieldStyle(.plain)
                .frame(width: 220)
                .focused($searchFieldFocused)
                .onSubmit { state.performSearch(state.searchQuery) }
            if !state.searchHits.isEmpty {
                Text("\(state.activeSearchIndex + 1) / \(state.searchHits.count)")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                Button { state.previousSearchHit() } label: { Image(systemName: "chevron.up") }
                    .buttonStyle(.plain)
                Button { state.nextSearchHit() } label: { Image(systemName: "chevron.down") }
                    .buttonStyle(.plain)
            }
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    state.showSearchBar = false
                }
                state.pdfView?.highlightedSelections = nil
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.12), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
    }

    private var welcomeDropZone: some View {
        VStack(spacing: 16) {
            Image(systemName: "doc.text.magnifyingglass")
                .font(.system(size: 48, weight: .light))
                .foregroundStyle(.secondary)
            Text("Vellum")
                .font(.system(size: 26, weight: .semibold))
            Text("拖入任意 PDF 文件，或按 ⌘O 打开\n重编译 PDF 时自动无感刷新并精准保持当前位置 · ⌘⇧点击支持 SyncTeX 反向跳转")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(4)
            Button("打开 PDF 文件…") {
                openFilePanel()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }

    public func openFilePanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            state.openFile(url)
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            guard let data = item as? Data,
                  let url = URL(dataRepresentation: data, relativeTo: nil),
                  url.pathExtension.lowercased() == "pdf" else { return }
            Task { @MainActor in
                state.openFile(url)
            }
        }
        return true
    }
}
