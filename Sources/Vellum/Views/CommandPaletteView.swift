import SwiftUI
import VellumCore

/// Floating Liquid Glass `⌘K` Quick Command Palette for instant keyboard navigation
/// (jump to page, jump to TOC section, toggle Split View / Visual Diff / Preflight / Eye-Care Paper).
public struct CommandPaletteView: View {
    @ObservedObject var workspace: WorkspaceController
    @ObservedObject private var settings = AppSettings.shared
    let onDismiss: () -> Void

    @State private var query: String = ""
    @State private var selectedIndex: Int = 0
    @FocusState private var isQueryFocused: Bool

    public init(workspace: WorkspaceController, onDismiss: @escaping () -> Void) {
        self.workspace = workspace
        self.onDismiss = onDismiss
    }

    private var active: ReaderState { workspace.focusedState }

    private var allItems: [CommandPaletteItem] {
        var items: [CommandPaletteItem] = []
        let en = settings.isEnglish

        if let directPage = CommandPaletteMatcher.parseDirectPageNumber(query, pageCount: active.pageCount) {
            items.append(CommandPaletteItem(
                id: "jump-page:\(directPage)",
                title: en ? "Jump to Page \(directPage)" : "跳转到第 \(directPage) 页",
                subtitle: en ? "of \(active.pageCount) pages" : "共 \(active.pageCount) 页",
                keywords: ["page", "jump", "页"],
                shortcut: "↵",
                iconName: "arrow.right.doc.on.clipboard",
                category: .navigation
            ))
        }

        items.append(contentsOf: [
            CommandPaletteItem(
                id: "cmd:split-same",
                title: workspace.isSplitViewActive
                    ? (en ? "Close Split View" : "关闭分屏对照")
                    : (en ? "Same-Document Split View" : "同文档分屏对照（固定图表/公式）"),
                subtitle: en ? "Split current PDF side-by-side" : "左右独立浏览同一篇论文",
                keywords: ["split", "same", "compare", "分屏", "对照"],
                shortcut: "⌘\\",
                iconName: "rectangle.split.2x1",
                category: .view
            ),
            CommandPaletteItem(
                id: "cmd:visual-diff",
                title: workspace.isVisualDiffEnabled
                    ? (en ? "Disable Split Visual Diff" : "关闭分屏视觉 Diff 对比")
                    : (en ? "Enable Split Visual Diff (Linked Scroll)" : "开启分屏视觉 Diff 对比（联动滚动）"),
                subtitle: en ? "Highlight pixel differences between Left and Right PDFs" : "高亮标出左右修订稿的像素差异",
                keywords: ["diff", "compare", "revision", "visual", "对比", "差异"],
                shortcut: "⌥⌘D",
                iconName: "square.on.square.intersection.dashed",
                category: .research
            ),
            CommandPaletteItem(
                id: "cmd:research-index",
                title: en ? "Research Index (Figures, Acronyms & Citation Backlinks)" : "科研索引（图表/公式 · 缩略语 · 引文反查）",
                subtitle: en ? "Single-pass index of figures, glossary terms & reference backlinks" : "后台单遍扫描全篇图表公式、缩略语词典与参考文献反查",
                keywords: ["research", "figure", "table", "equation", "acronym", "glossary", "citation", "backlink", "科研", "图表", "公式", "缩略语", "引文"],
                shortcut: "⌥⌘7",
                iconName: "sparkles.rectangle.stack",
                category: .research
            ),
            CommandPaletteItem(
                id: "cmd:preflight",
                title: en ? "Pre-Submission Preflight & Anonymize PDF…" : "投稿前预检与双盲匿名导出…",
                subtitle: en ? "Check A4/Letter consistency, strip Author/Creator & flatten" : "检查页面尺寸一致性、一键剥离元数据并展平",
                keywords: ["preflight", "anonymize", "flatten", "blind", "预检", "匿名", "投稿"],
                shortcut: "⇧⌘I",
                iconName: "shield.lefthalf.filled.badge.checkmark",
                category: .research
            ),
            CommandPaletteItem(
                id: "cmd:nav-back",
                title: en ? "Navigate Back" : "返回跳转前位置",
                subtitle: en ? "Return to previous reading anchor" : "回到上一次目录/链接跳转前的视口",
                keywords: ["back", "history", "返回", "后退"],
                shortcut: "⌘[",
                iconName: "chevron.backward",
                category: .navigation
            ),
            CommandPaletteItem(
                id: "cmd:nav-forward",
                title: en ? "Navigate Forward" : "前进至下一跳转位置",
                subtitle: en ? "Move forward in jump history" : "在跳转历史栈中前进",
                keywords: ["forward", "history", "前进"],
                shortcut: "⌘]",
                iconName: "chevron.forward",
                category: .navigation
            ),
            CommandPaletteItem(
                id: "cmd:paper",
                title: en ? "Cycle Eye-Care Paper Mode" : "切换护眼纸张外观",
                subtitle: active.appearance.label(english: en),
                keywords: ["paper", "dark", "vellum", "theme", "护眼", "羊皮纸", "深色"],
                shortcut: "⇧⌘D",
                iconName: active.appearance.iconName,
                category: .view
            ),
            CommandPaletteItem(
                id: "cmd:area-box",
                title: en ? "Toggle Area Box Selection (Formula/Figure)" : "切换区域框选标注（公式与图表导出）",
                subtitle: en ? "Draw box to copy 300 DPI PNG or vector PDF slice" : "框选后可一键复制 300 DPI 高清图或矢量 PDF 切片",
                keywords: ["area", "box", "formula", "figure", "crop", "框选", "公式", "截图"],
                shortcut: "⇧⌘B",
                iconName: "rectangle.dashed",
                category: .research
            ),
            CommandPaletteItem(
                id: "cmd:contact-sheet",
                title: en ? "Toggle Contact Sheet" : "切换缩图清单（页面管理）",
                subtitle: en ? "Reorder, rotate, copy or delete pages" : "批量排序、旋转、复制或删除页面",
                keywords: ["contact", "thumbnails", "pages", "缩图", "页面"],
                shortcut: "⌥⌘6",
                iconName: "square.grid.2x2",
                category: .view
            ),
            CommandPaletteItem(
                id: "cmd:open-file",
                title: en ? "Open PDF / PSD / SVG / TIFF…" : "打开 PDF / PSD / SVG / TIFF 素材…",
                subtitle: en ? "Open manuscript or scientific figure" : "支持论文与多格式科研图表预览",
                keywords: ["open", "psd", "svg", "tiff", "打开"],
                shortcut: "⌘O",
                iconName: "folder",
                category: .file
            ),
        ])

        // Append flattened TOC outline entries for instant section jump
        if active.document != nil {
            var flatOutline: [(OutlineNode, Int)] = []
            func walk(_ nodes: [OutlineNode], depth: Int) {
                for n in nodes {
                    flatOutline.append((n, depth))
                    if let kids = n.children {
                        walk(kids, depth: depth + 1)
                    }
                }
            }
            walk(active.outlineNodes, depth: 0)
            for (node, depth) in flatOutline.prefix(120) {
                let pageLabel: String
                if let page = node.destination?.page, let doc = active.document {
                    let idx = doc.index(for: page)
                    pageLabel = idx >= 0 ? (en ? "Page \(idx + 1)" : "第 \(idx + 1) 页") : ""
                } else {
                    pageLabel = ""
                }
                let indent = String(repeating: "  ", count: min(depth, 3))
                items.append(CommandPaletteItem(
                    id: "toc:\(node.id)",
                    title: "\(indent)\(node.displayLabel(english: en))",
                    subtitle: pageLabel,
                    keywords: ["toc", "section", "目录"],
                    iconName: "list.bullet.indent",
                    category: .outline
                ))
            }
        }
        return items
    }

    private var filteredItems: [CommandPaletteItem] {
        CommandPaletteMatcher.filterAndRank(query: query, items: allItems, limit: 16)
    }

    public var body: some View {
        ZStack {
            Color.black.opacity(0.24)
                .ignoresSafeArea()
                .onTapGesture { onDismiss() }

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.secondary)
                    TextField(
                        settings.t("输入命令、目录章节或页码（如 p42）…", "Type a command, TOC section, or page (e.g. p42)…"),
                        text: $query
                    )
                    .textFieldStyle(.plain)
                    .font(.system(size: 14.5))
                    .focused($isQueryFocused)
                    .onSubmit {
                        executeSelected()
                    }
                    Text("ESC")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                Divider()

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            let list = filteredItems
                            if list.isEmpty {
                                Text(settings.t("无匹配命令或章节", "No matching commands or sections"))
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(.secondary)
                                    .padding(.vertical, 24)
                            } else {
                                ForEach(Array(list.enumerated()), id: \.element.id) { idx, item in
                                    paletteRow(item: item, isSelected: idx == selectedIndex)
                                        .id(item.id)
                                        .onTapGesture {
                                            execute(item)
                                        }
                                }
                            }
                        }
                        .padding(6)
                    }
                    .frame(maxHeight: 340)
                    .onChange(of: selectedIndex) { _, newIdx in
                        let list = filteredItems
                        if newIdx >= 0 && newIdx < list.count {
                            proxy.scrollTo(list[newIdx].id, anchor: .center)
                        }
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
            selectedIndex = 0
            isQueryFocused = true
            DispatchQueue.main.async { isQueryFocused = true }
        }
        .onChange(of: query) { _, _ in
            selectedIndex = 0
        }
        .onKeyPress(.upArrow) {
            let count = filteredItems.count
            if count > 0 { selectedIndex = (selectedIndex - 1 + count) % count }
            return .handled
        }
        .onKeyPress(.downArrow) {
            let count = filteredItems.count
            if count > 0 { selectedIndex = (selectedIndex + 1) % count }
            return .handled
        }
        .onKeyPress(.return) {
            executeSelected()
            return .handled
        }
        .onKeyPress(.escape) {
            onDismiss()
            return .handled
        }
    }

    private func paletteRow(item: CommandPaletteItem, isSelected: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: item.iconName)
                .font(.system(size: 13))
                .foregroundStyle(isSelected ? VellumPalette.accentColor : .secondary)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 1) {
                Text(item.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
                if !item.subtitle.isEmpty {
                    Text(item.subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer()

            if let shortcut = item.shortcut {
                Text(shortcut)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 4))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            isSelected ? VellumPalette.accentColor.opacity(0.16) : Color.clear,
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .contentShape(Rectangle())
    }

    private func executeSelected() {
        let list = filteredItems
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
            if let node = findOutlineNode(id: targetID, in: active.outlineNodes), let dest = node.destination {
                active.recordJumpAnchorBeforeNavigation()
                active.pdfView?.go(to: dest)
            }
            return
        }
        switch item.id {
        case "cmd:split-same":
            workspace.toggleSplitView()
        case "cmd:visual-diff":
            workspace.toggleVisualDiff()
        case "cmd:research-index":
            workspace.setSidebarMode(visible: true, tab: .research)
        case "cmd:preflight":
            workspace.showPreflightSheet = true
        case "cmd:nav-back":
            active.navigateBack()
        case "cmd:nav-forward":
            active.navigateForward()
        case "cmd:paper":
            let all = ReadingAppearance.allCases
            let idx = all.firstIndex(of: active.appearance) ?? 0
            active.setAppearance(all[(idx + 1) % all.count])
        case "cmd:area-box":
            active.isAreaSelectionMode.toggle()
        case "cmd:contact-sheet":
            workspace.toggleContactSheet()
        case "cmd:open-file":
            WindowRouter.shared.promptOpenFiles()
        default:
            break
        }
    }

    private func findOutlineNode(id: String, in nodes: [OutlineNode]) -> OutlineNode? {
        for node in nodes {
            if node.id == id { return node }
            if let kids = node.children, let found = findOutlineNode(id: id, in: kids) {
                return found
            }
        }
        return nil
    }
}
