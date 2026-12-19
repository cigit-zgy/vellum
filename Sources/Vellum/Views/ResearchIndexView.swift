import SwiftUI
import VellumCore

/// Performance-first Academic Research Index Sidebar (Figures/Tables/Equations, Glossary, Reference Backlinks).
struct ResearchIndexView: View {
    enum Section: String, CaseIterable, Identifiable, Sendable {
        case assets, acronyms, references
        var id: String { rawValue }

        private static let labels: [Self: (zh: String, en: String)] = [
            .assets: ("图表/公式", "Figs/Eqs"),
            .acronyms: ("缩略语", "Glossary"),
            .references: ("引文反查", "Backlinks"),
        ]
        func label(english: Bool) -> String { english ? Self.labels[self]!.en : Self.labels[self]!.zh }
    }

    private static let assetIcons: [AcademicAssetKind: String] = [
        .figure: "photo", .table: "tablecells", .equation: "function",
    ]

    @ObservedObject var state: ReaderState
    @ObservedObject private var settings = AppSettings.shared
    @State private var section: Section = .assets
    @State private var assetKindFilter: AcademicAssetKind? = nil
    @State private var query: String = ""
    @State private var expandedRefIDs: Set<String> = []

    private var idx: ResearchDocumentIndex { state.researchIndex }
    private var normalizedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    private var filteredAssets: [AcademicAssetEntry] {
        let q = normalizedQuery
        return idx.assets.filter { item in
            (assetKindFilter == nil || item.kind == assetKindFilter)
                && (q.isEmpty || item.label.lowercased().contains(q) || item.caption.lowercased().contains(q))
        }
    }

    private var filteredAcronyms: [AcronymEntry] {
        let q = normalizedQuery
        return q.isEmpty ? idx.acronyms : idx.acronyms.filter {
            $0.acronym.lowercased().contains(q) || $0.expansion.lowercased().contains(q)
        }
    }

    private var filteredReferences: [ReferenceBacklinkEntry] {
        let q = normalizedQuery
        return q.isEmpty ? idx.references : idx.references.filter {
            $0.label.lowercased().contains(q) || $0.referenceText.lowercased().contains(q)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if state.document == nil {
                emptySectionHint(settings.t("打开 PDF 论文后自动提取图表、缩略语与引文反查", "Open a PDF manuscript to index figures, acronyms & backlinks"))
            } else {
                headerControls
                Divider()
                if state.isIndexingResearch {
                    VStack(spacing: 10) {
                        Spacer()
                        ProgressView().controlSize(.small)
                        Text(settings.t("正在后台单遍扫描文档结构…", "Scanning manuscript in background…"))
                            .font(.system(size: 11.5)).foregroundStyle(.secondary)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    switch section {
                    case .assets: assetsList
                    case .acronyms: acronymsList
                    case .references: referencesList
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { state.ensureResearchIndexLoaded() }
        .onChange(of: state.fileURL) { _, _ in
            expandedRefIDs.removeAll()
            state.ensureResearchIndexLoaded()
        }
        .onChange(of: state.pageMutationToken) { _, _ in state.ensureResearchIndexLoaded() }
    }

    private var headerControls: some View {
        VStack(spacing: 7) {
            Picker("", selection: $section) {
                ForEach(Section.allCases) { Text($0.label(english: settings.isEnglish)).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.small)

            HStack(spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(.secondary)
                    TextField(settings.t("筛选…", "Filter…"), text: $query).textFieldStyle(.plain).font(.system(size: 12))
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 7).padding(.vertical, 4)
                .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

                Button { state.ensureResearchIndexLoaded(force: true) } label: {
                    Image(systemName: "arrow.clockwise").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(settings.t("重新索引当前论文", "Re-index current manuscript"))
            }

            HStack(spacing: 6) {
                if section == .assets {
                    ForEach([(nil, settings.t("全部", "All")), (.figure, settings.t("图", "Fig")), (.table, settings.t("表", "Tab")), (.equation, settings.t("式", "Eq"))], id: \.1) { kind, title in
                        assetFilterChip(kind, title: title)
                    }
                } else {
                    let count = section == .acronyms ? filteredAcronyms.count : filteredReferences.count
                    let text = section == .acronyms
                        ? settings.t("共 \(count) 条术语", "\(count) terms")
                        : settings.t("共 \(count) 条文献", "\(count) references")
                    Text(text).font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
                Spacer()
                if idx.scannedPageCount > 0 {
                    Text(String(format: "%dp · %.1fms", idx.scannedPageCount, idx.elapsedMs))
                        .font(.system(size: 10, design: .monospaced)).foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
    }

    private func assetFilterChip(_ kind: AcademicAssetKind?, title: String) -> some View {
        let active = (assetKindFilter == kind)
        return Button { assetKindFilter = kind } label: {
            Text(title)
                .font(.system(size: 10.5, weight: active ? .semibold : .regular))
                .padding(.horizontal, 6).padding(.vertical, 2)
                .foregroundStyle(active ? VellumPalette.onAccentColor : Color.secondary)
                .background(active ? VellumPalette.accentColor : Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var assetsList: some View {
        let items = filteredAssets
        if items.isEmpty {
            emptySectionHint(settings.t("未识别到图表或公式编号", "No figures, tables, or equations detected"))
        } else {
            researchScrollList {
                ForEach(items) { item in
                    Button { state.jumpToResearchOccurrence(pageIndex: item.pageIndex, token: item.searchToken) } label: {
                        researchCard {
                            HStack(alignment: .top, spacing: 7) {
                                Image(systemName: Self.assetIcons[item.kind] ?? "doc")
                                    .font(.system(size: 11.5)).foregroundStyle(VellumPalette.accentColor)
                                    .frame(width: 16).padding(.top, 1)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack {
                                        Text(item.label).font(.system(size: 12, weight: .semibold)).foregroundStyle(.primary)
                                        Spacer()
                                        Text("p.\(item.pageIndex + 1)").font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.tertiary)
                                    }
                                    if !item.caption.isEmpty {
                                        Text(item.caption).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                                    }
                                }
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private var acronymsList: some View {
        let items = filteredAcronyms
        if items.isEmpty {
            emptySectionHint(settings.t("未识别到缩略语定义", "No acronym definitions detected"))
        } else {
            researchScrollList {
                ForEach(items) { item in
                    Button { state.jumpToResearchOccurrence(pageIndex: item.pageIndex, token: item.acronym) } label: {
                        researchCard {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(item.acronym).font(.system(size: 12, weight: .bold, design: .monospaced)).foregroundStyle(VellumPalette.accentColor)
                                    Spacer()
                                    Text(settings.t("首次定义 p.\(item.pageIndex + 1)", "Def p.\(item.pageIndex + 1)"))
                                        .font(.system(size: 10, design: .monospaced)).foregroundStyle(.tertiary)
                                }
                                Text(item.expansion).font(.system(size: 11.5, weight: .medium)).foregroundStyle(.primary).lineLimit(2)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private var referencesList: some View {
        let items = filteredReferences
        if items.isEmpty {
            emptySectionHint(settings.t("未识别到参考文献或正文引用", "No references or body citations detected"))
        } else {
            researchScrollList(spacing: 5) {
                ForEach(items) { ref in
                    let isExpanded = expandedRefIDs.contains(ref.id)
                    researchCard {
                        VStack(alignment: .leading, spacing: 4) {
                            Button {
                                if ref.citations.isEmpty { state.jumpToResearchOccurrence(pageIndex: ref.referencePageIndex, token: ref.label) }
                                else if isExpanded { expandedRefIDs.remove(ref.id) }
                                else { expandedRefIDs.insert(ref.id) }
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(ref.label).font(.system(size: 11.5, weight: .bold, design: .monospaced)).foregroundStyle(VellumPalette.accentColor)
                                        if !ref.citations.isEmpty {
                                            Text(settings.t("正文引用 \(ref.citations.count) 处", "\(ref.citations.count) cite(s)"))
                                                .font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                                                .padding(.horizontal, 5).padding(.vertical, 1)
                                                .background(.quaternary.opacity(0.65), in: Capsule())
                                        }
                                        Spacer()
                                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                            .font(.system(size: 9.5, weight: .semibold)).foregroundStyle(.tertiary)
                                    }
                                    Text(ref.referenceText).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(isExpanded ? 4 : 2)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if isExpanded {
                                Divider()
                                Button { state.jumpToResearchOccurrence(pageIndex: ref.referencePageIndex, token: ref.label) } label: {
                                    Label(
                                        settings.t("跳至文末文献表 (p.\(ref.referencePageIndex + 1))", "Jump to Reference List (p.\(ref.referencePageIndex + 1))"),
                                        systemImage: "book.closed"
                                    )
                                    .font(.system(size: 10.5, weight: .medium)).foregroundStyle(VellumPalette.accentColor)
                                }
                                .buttonStyle(.plain)
                                .padding(.bottom, 2)

                                ForEach(ref.citations) { occ in
                                    Button { state.jumpToResearchOccurrence(pageIndex: occ.pageIndex, token: occ.matchedToken) } label: {
                                        HStack(alignment: .top, spacing: 5) {
                                            Text("p.\(occ.pageIndex + 1)")
                                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                                .foregroundStyle(VellumPalette.accentColor)
                                                .frame(width: 30, alignment: .leading)
                                            Text(occ.snippet).font(.system(size: 10.5)).foregroundStyle(.primary).lineLimit(2)
                                        }
                                        .padding(.vertical, 3).padding(.horizontal, 5)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func researchScrollList<Content: View>(spacing: CGFloat = 4, @ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: spacing) { content() }
                .padding(.horizontal, 8).padding(.vertical, 6)
        }
    }

    private func researchCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(.horizontal, 8).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
    }

    private func emptySectionHint(_ text: String) -> some View {
        VStack {
            Spacer()
            Text(text).font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
