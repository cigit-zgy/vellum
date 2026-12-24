import SwiftUI
import VellumCore

private struct CatalogCacheKey: Equatable {
    let isEnglish: Bool
    let isSplitActive: Bool
    let canShowVisualDiff: Bool
    let isVisualDiffEnabled: Bool
    let hasPrimaryContent: Bool
    let appearance: ReadingAppearance
    let hasDocument: Bool
    let pageMutationToken: Int
    let windowID: UUID
}

/// Floating Liquid Glass `⌘K` Quick Command Palette backed by `PreparedCommandPaletteCatalog`.
public struct CommandPaletteView: View {
    @ObservedObject var workspace: WorkspaceController
    @ObservedObject private var settings = AppSettings.shared
    let onDismiss: () -> Void

    @State private var query: String = ""
    @State private var selectedIndex: Int = 0
    @State private var cachedKey: CatalogCacheKey?
    @State private var cachedCatalog = PreparedCommandPaletteCatalog(items: [])
    @FocusState private var isQueryFocused: Bool

    public init(workspace: WorkspaceController, onDismiss: @escaping () -> Void) {
        self.workspace = workspace
        self.onDismiss = onDismiss
    }

    private var active: ReaderState { workspace.focusedState }

    private var currentKey: CatalogCacheKey {
        CatalogCacheKey(
            isEnglish: settings.isEnglish,
            isSplitActive: workspace.isSplitViewActive,
            canShowVisualDiff: workspace.canShowVisualDiff,
            isVisualDiffEnabled: workspace.isVisualDiffEnabled,
            hasPrimaryContent: workspace.primaryState.hasLoadedContent,
            appearance: active.appearance,
            hasDocument: active.document != nil,
            pageMutationToken: active.pageMutationToken,
            windowID: active.windowID
        )
    }

    private func buildCatalog() -> PreparedCommandPaletteCatalog {
        let en = settings.isEnglish
        var items: [CommandPaletteItem] = []
        if workspace.isSplitViewActive || active.document != nil {
            items.append(CommandPaletteItem(
                id: "cmd:toggle-split",
                title: workspace.isSplitViewActive ? settings.t("退出分屏", "Exit Split View") : settings.t("并排打开同一份 PDF", "Open Same PDF Side by Side"),
                subtitle: workspace.isSplitViewActive
                    ? settings.t("返回标签页并保留阅读位置", "Return to tabs and keep reading positions")
                    : settings.t("从当前页开始独立浏览", "Read independently from the current page"),
                keywords: ["split", "same", "compare", "分屏", "对照"], shortcut: "⌘\\", iconName: "rectangle.split.2x1", category: .view
            ))
        }
        if !workspace.isSplitViewActive && workspace.primaryState.hasLoadedContent {
            items.append(CommandPaletteItem(
                id: "cmd:open-file-on-right", title: settings.t("在右侧打开文件…", "Open File on Right…"),
                subtitle: settings.t("选择要并排浏览的文件", "Choose a file to view alongside this one"),
                keywords: ["open", "split", "right", "打开", "分屏", "右侧"], iconName: "rectangle.split.2x1", category: .view
            ))
        }
        if workspace.canShowVisualDiff {
            items.append(CommandPaletteItem(
                id: "cmd:visual-diff",
                title: workspace.isVisualDiffEnabled ? settings.t("关闭像素差异", "Hide Visual Diff") : settings.t("显示像素差异", "Show Visual Diff"),
                subtitle: settings.t("切换左右 PDF 的像素差异高亮", "Toggle the pixel-difference overlay for the two PDFs"),
                keywords: ["diff", "compare", "revision", "visual", "对比", "差异"], shortcut: "⌥⌘D", iconName: "square.on.square.intersection.dashed", category: .research
            ))
        }
        items += [
            CommandPaletteItem(
                id: "cmd:research-index",
                title: en ? "Research Index (Figures, Acronyms & Citation Backlinks)" : "科研索引（图表/公式 · 缩略语 · 引文反查）",
                subtitle: en ? "Single-pass index of figures, glossary terms & reference backlinks" : "后台单遍扫描全篇图表公式、缩略语词典与参考文献反查",
                keywords: ["research", "figure", "table", "equation", "acronym", "glossary", "citation", "backlink", "科研", "图表", "公式", "缩略语", "引文"],
                shortcut: "⌥⌘7", iconName: "sparkles.rectangle.stack", category: .research
            ),
            CommandPaletteItem(
                id: "cmd:preflight",
                title: en ? "Pre-Submission Preflight & Anonymize PDF…" : "投稿前预检与双盲匿名导出…",
                subtitle: en ? "Check A4/Letter consistency, strip Author/Creator & flatten" : "检查页面尺寸一致性、一键剥离元数据并展平",
                keywords: ["preflight", "anonymize", "flatten", "blind", "预检", "匿名", "投稿"],
                shortcut: "⇧⌘I", iconName: "shield.lefthalf.filled.badge.checkmark", category: .research
            ),
            CommandPaletteItem(
                id: "cmd:compress",
                title: en ? "Compress Document, Figures & Archive Bundle…" : "压缩文档/图表与投稿归档打包…",
                subtitle: en ? "300/150 DPI PDF, TinyPNG-grade 8-bit PNG, LZW-TIFF, SVG minify & .zip/.tar.gz/.tar.xz" : "支持 PDF 分级瘦身、PNG 8-bit 量化、LZW-TIFF、SVG 精简与 .zip/.tar.gz/.tar.xz 打包",
                keywords: ["compress", "zip", "tar", "xz", "slim", "optimize", "psd", "png", "tiff", "svg", "压缩", "瘦身", "打包", "归档"],
                shortcut: "⌥⌘C", iconName: "archivebox.fill", category: .file
            ),
            CommandPaletteItem(
                id: "cmd:nav-back", title: en ? "Navigate Back" : "返回跳转前位置",
                subtitle: en ? "Return to previous reading anchor" : "回到上一次目录/链接跳转前的视口",
                keywords: ["back", "history", "返回", "后退"], shortcut: "⌘[", iconName: "chevron.backward", category: .navigation
            ),
            CommandPaletteItem(
                id: "cmd:nav-forward", title: en ? "Navigate Forward" : "前进至下一跳转位置",
                subtitle: en ? "Move forward in jump history" : "在跳转历史栈中前进",
                keywords: ["forward", "history", "前进"], shortcut: "⌘]", iconName: "chevron.forward", category: .navigation
            ),
            CommandPaletteItem(
                id: "cmd:paper", title: en ? "Cycle Eye-Care Paper Mode" : "切换护眼纸张外观",
                subtitle: active.appearance.label(english: en),
                keywords: ["paper", "dark", "vellum", "theme", "护眼", "羊皮纸", "深色"],
                shortcut: "⇧⌘D", iconName: active.appearance.iconName, category: .view
            ),
            CommandPaletteItem(
                id: "cmd:area-box", title: en ? "Toggle Area Box Selection (Formula/Figure)" : "切换区域框选标注（公式与图表导出）",
                subtitle: en ? "Draw box to copy 300 DPI PNG or vector PDF slice" : "框选后可一键复制 300 DPI 高清图或矢量 PDF 切片",
                keywords: ["area", "box", "formula", "figure", "crop", "框选", "公式", "截图"],
                shortcut: "⇧⌘B", iconName: "rectangle.dashed", category: .research
            ),
            CommandPaletteItem(
                id: "cmd:contact-sheet", title: en ? "Toggle Contact Sheet" : "切换缩图清单（页面管理）",
                subtitle: en ? "Reorder, rotate, copy or delete pages" : "批量排序、旋转、复制或删除页面",
                keywords: ["contact", "thumbnails", "pages", "缩图", "页面"], shortcut: "⌥⌘6", iconName: "square.grid.2x2", category: .view
            ),
            CommandPaletteItem(
                id: "cmd:open-file", title: en ? "Open PDF / PSD / SVG / TIFF…" : "打开 PDF / PSD / SVG / TIFF 素材…",
                subtitle: en ? "Open manuscript or scientific figure" : "支持论文与多格式科研图表预览",
                keywords: ["open", "psd", "svg", "tiff", "打开"], shortcut: "⌘O", iconName: "folder", category: .file
            ),
        ]

        if active.document != nil {
            for (node, depth) in active.flattenedOutline.prefix(120) {
                let pageLabel = node.pageIndex.map { en ? "Page \($0 + 1)" : "第 \($0 + 1) 页" } ?? ""
                let indent = String(repeating: "  ", count: min(depth, 3))
                items.append(CommandPaletteItem(
                    id: "toc:\(node.id)", title: "\(indent)\(node.displayLabel(english: en))",
                    subtitle: pageLabel, keywords: ["toc", "section", "目录"], iconName: "list.bullet.indent", category: .outline
                ))
            }
        }
        return PreparedCommandPaletteCatalog(items: items)
    }

    private var directPageItem: CommandPaletteItem? {
        guard let directPage = CommandPaletteMatcher.parseDirectPageNumber(query, pageCount: active.pageCount) else { return nil }
        let en = settings.isEnglish
        return CommandPaletteItem(
            id: "jump-page:\(directPage)",
            title: en ? "Jump to Page \(directPage)" : "跳转到第 \(directPage) 页",
            subtitle: en ? "of \(active.pageCount) pages" : "共 \(active.pageCount) 页",
            keywords: ["page", "jump", "页"], shortcut: "↵", iconName: "arrow.right.doc.on.clipboard", category: .navigation
        )
    }

    private var filteredItems: [CommandPaletteItem] {
        let catalog = (cachedKey == currentKey) ? cachedCatalog : buildCatalog()
        return catalog.filterAndRank(query: query, leadingItem: directPageItem, limit: 16)
    }

    public var body: some View {
        let list = filteredItems
        ZStack {
            Color.black.opacity(0.24).ignoresSafeArea().onTapGesture { onDismiss() }

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").font(.system(size: 15, weight: .medium)).foregroundStyle(.secondary)
                    TextField(settings.t("输入命令、目录章节或页码（如 p42）…", "Type a command, TOC section, or page (e.g. p42)…"), text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 14.5))
                        .focused($isQueryFocused)
                        .onSubmit { executeSelected(in: list) }
                    Text("ESC")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
                }
                .padding(.horizontal, 14).padding(.vertical, 12)

                Divider()

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            if list.isEmpty {
                                Text(settings.t("无匹配命令或章节", "No matching commands or sections"))
                                    .font(.system(size: 12.5)).foregroundStyle(.secondary).padding(.vertical, 24)
                            } else {
                                ForEach(Array(list.enumerated()), id: \.element.id) { idx, item in
                                    paletteRow(item: item, isSelected: idx == selectedIndex)
                                        .id(item.id)
                                        .onTapGesture { execute(item) }
                                }
                            }
                        }
                        .padding(6)
                    }
                    .frame(maxHeight: 340)
                    .onChange(of: selectedIndex) { _, newIdx in
                        if newIdx >= 0 && newIdx < list.count { proxy.scrollTo(list[newIdx].id, anchor: .center) }
                    }
                }
            }
            .frame(width: 540)
            .vellumGlassRounded(VellumPalette.Radius.large, interactive: true)
            .shadow(color: .black.opacity(0.28), radius: 28, y: 12)
            .padding(.top, 72)
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .onAppear {
            refreshCatalog()
            selectedIndex = 0
            isQueryFocused = true
            DispatchQueue.main.async { isQueryFocused = true }
        }
        .onChange(of: currentKey) { _, _ in refreshCatalog() }
        .onChange(of: query) { _, _ in selectedIndex = 0 }
        .onKeyPress(.upArrow) {
            if !list.isEmpty { selectedIndex = (selectedIndex - 1 + list.count) % list.count }
            return .handled
        }
        .onKeyPress(.downArrow) {
            if !list.isEmpty { selectedIndex = (selectedIndex + 1) % list.count }
            return .handled
        }
        .onKeyPress(.return) {
            executeSelected(in: list)
            return .handled
        }
        .onKeyPress(.escape) {
            onDismiss()
            return .handled
        }
    }

    private func refreshCatalog() {
        cachedCatalog = buildCatalog()
        cachedKey = currentKey
    }

    private func paletteRow(item: CommandPaletteItem, isSelected: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: item.iconName)
                .font(.system(size: 13))
                .foregroundStyle(isSelected ? VellumPalette.accentColor : .secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).font(.system(size: 13, weight: isSelected ? .semibold : .regular)).lineLimit(1)
                if !item.subtitle.isEmpty {
                    Text(item.subtitle).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            if let shortcut = item.shortcut {
                Text(shortcut)
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 4))
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(isSelected ? VellumPalette.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .contentShape(Rectangle())
    }

    private func executeSelected(in list: [CommandPaletteItem]) {
        guard selectedIndex >= 0, selectedIndex < list.count else { return }
        execute(list[selectedIndex])
    }

    private func execute(_ item: CommandPaletteItem) {
        onDismiss()
        if item.id.hasPrefix("jump-page:"), let page = Int(item.id.dropFirst("jump-page:".count)) {
            active.jumpToPage(page)
            return
        }
        if item.id.hasPrefix("toc:") {
            let targetID = String(item.id.dropFirst("toc:".count))
            if let dest = active.outlineNode(id: targetID)?.destination {
                active.navigateToDestination(dest)
            }
            return
        }
        switch item.id {
        case "cmd:toggle-split": workspace.toggleSplitView()
        case "cmd:open-file-on-right": workspace.promptOpenFileOnRight()
        case "cmd:visual-diff": workspace.toggleVisualDiff()
        case "cmd:research-index": workspace.setSidebarMode(visible: true, tab: .research)
        case "cmd:preflight": workspace.showPreflightSheet = true
        case "cmd:compress": workspace.showCompressionSheet = true
        case "cmd:nav-back": active.navigateBack()
        case "cmd:nav-forward": active.navigateForward()
        case "cmd:paper":
            let all = ReadingAppearance.allCases
            active.setAppearance(all[((all.firstIndex(of: active.appearance) ?? 0) + 1) % all.count])
        case "cmd:area-box": active.isAreaSelectionMode.toggle()
        case "cmd:contact-sheet": workspace.toggleContactSheet()
        case "cmd:open-file": WindowRouter.shared.promptOpenFiles()
        default: break
        }
    }
}
