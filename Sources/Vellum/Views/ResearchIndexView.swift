import SwiftUI
import VellumCore

/// Performance-first Academic Research Index Sidebar:
/// - 0 ms impact on PDF open: lazily runs single-pass background scan on first appear
/// - 3 tabs: Figures/Tables/Equations, Acronym & Symbol Auto-Glossary, Reference Backlinks
/// - Live filter & 1-click jump with token highlight
struct ResearchIndexView: View {
    enum Section: String, CaseIterable, Identifiable {
        case assets
        case acronyms
        case references

        var id: String { rawValue }

        func label(english: Bool) -> String {
            switch self {
            case .assets: return english ? "Figs/Eqs" : "图表/公式"
            case .acronyms: return english ? "Glossary" : "缩略语"
            case .references: return english ? "Backlinks" : "引文反查"
            }
        }
    }

    @ObservedObject var state: ReaderState
    @ObservedObject private var settings = AppSettings.shared
    @State private var section: Section = .assets
    @State private var assetKindFilter: AcademicAssetKind? = nil
    @State private var query: String = ""
    @State private var expandedRefIDs: Set<String> = []

    private var en: Bool { settings.isEnglish }
    private var idx: ResearchDocumentIndex { state.researchIndex }

    private var filteredAssets: [AcademicAssetEntry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return idx.assets.filter { item in
            if let k = assetKindFilter, item.kind != k { return false }
            if q.isEmpty { return true }
            return item.label.lowercased().contains(q) || item.caption.lowercased().contains(q)
        }
    }

    private var filteredAcronyms: [AcronymEntry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return idx.acronyms }
        return idx.acronyms.filter {
            $0.acronym.lowercased().contains(q) || $0.expansion.lowercased().contains(q)
        }
    }

    private var filteredReferences: [ReferenceBacklinkEntry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return idx.references }
        return idx.references.filter {
            $0.label.lowercased().contains(q) || $0.referenceText.lowercased().contains(q)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if state.document == nil {
                Spacer()
                Text(settings.t("打开 PDF 论文后自动提取图表、缩略语与引文反查", "Open a PDF manuscript to index figures, acronyms & backlinks"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding()
                Spacer()
            } else {
                headerControls
                Divider()

                if state.isIndexingResearch {
                    VStack(spacing: 10) {
                        Spacer()
                        ProgressView()
                            .controlSize(.small)
                        Text(settings.t("正在后台单遍扫描文档结构…", "Scanning manuscript in background…"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    switch section {
                    case .assets:
                        assetsList
                    case .acronyms:
                        acronymsList
                    case .references:
                        referencesList
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            state.ensureResearchIndexLoaded()
        }
        .onChange(of: state.fileURL) { _, _ in
            expandedRefIDs.removeAll()
            state.ensureResearchIndexLoaded()
        }
        .onChange(of: state.pageMutationToken) { _, _ in
            state.ensureResearchIndexLoaded()
        }
    }

    private var headerControls: some View {
        VStack(spacing: 7) {
            Picker("", selection: $section) {
                ForEach(Section.allCases) { sec in
                    Text(sec.label(english: en)).tag(sec)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)

            HStack(spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField(settings.t("筛选…", "Filter…"), text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

                Button {
                    state.ensureResearchIndexLoaded(force: true)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(settings.t("重新索引当前论文", "Re-index current manuscript"))
            }

            HStack(spacing: 6) {
                if section == .assets {
                    assetFilterChip(nil, title: settings.t("全部", "All"))
                    assetFilterChip(.figure, title: settings.t("图", "Fig"))
                    assetFilterChip(.table, title: settings.t("表", "Tab"))
                    assetFilterChip(.equation, title: settings.t("式", "Eq"))
                } else if section == .acronyms {
                    Text(settings.t("共 \(filteredAcronyms.count) 条术语", "\(filteredAcronyms.count) terms"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                } else {
                    Text(settings.t("共 \(filteredReferences.count) 条文献", "\(filteredReferences.count) references"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if idx.scannedPageCount > 0 {
                    Text(String(format: "%dp · %.1fms", idx.scannedPageCount, idx.elapsedMs))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private func assetFilterChip(_ kind: AcademicAssetKind?, title: String) -> some View {
        let active = assetKindFilter == kind
        return Button {
            assetKindFilter = kind
        } label: {
            Text(title)
                .font(.system(size: 10.5, weight: active ? .semibold : .regular))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .foregroundStyle(active ? VellumPalette.onAccentColor : Color.secondary)
                .background(
                    active ? VellumPalette.accentColor : Color.primary.opacity(0.07),
                    in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var assetsList: some View {
        let items = filteredAssets
        if items.isEmpty {
            emptySectionHint(settings.t("未识别到图表或公式编号", "No figures, tables, or equations detected"))
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(items) { item in
                        Button {
                            state.jumpToResearchOccurrence(pageIndex: item.pageIndex, token: item.searchToken)
                        } label: {
                            HStack(alignment: .top, spacing: 7) {
                                Image(systemName: iconName(for: item.kind))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(VellumPalette.accentColor)
                                    .frame(width: 16, alignment: .center)
                                    .padding(.top, 1)

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack {
                                        Text(item.label)
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(.primary)
                                        Spacer()
                                        Text("p.\(item.pageIndex + 1)")
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundStyle(.tertiary)
                                    }
                                    if !item.caption.isEmpty {
                                        Text(item.caption)
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
        }
    }

    @ViewBuilder
    private var acronymsList: some View {
        let items = filteredAcronyms
        if items.isEmpty {
            emptySectionHint(settings.t("未识别到缩略语定义", "No acronym definitions detected"))
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(items) { item in
                        Button {
                            state.jumpToResearchOccurrence(pageIndex: item.pageIndex, token: item.acronym)
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(item.acronym)
                                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                                        .foregroundStyle(VellumPalette.accentColor)
                                    Spacer()
                                    Text(settings.t("首次定义 p.\(item.pageIndex + 1)", "Def p.\(item.pageIndex + 1)"))
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(.tertiary)
                                }
                                Text(item.expansion)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
        }
    }

    @ViewBuilder
    private var referencesList: some View {
        let items = filteredReferences
        if items.isEmpty {
            emptySectionHint(settings.t("未识别到参考文献或正文引用", "No references or body citations detected"))
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 5) {
                    ForEach(items) { ref in
                        let isExpanded = expandedRefIDs.contains(ref.id)
                        VStack(alignment: .leading, spacing: 4) {
                            Button {
                                if ref.citations.isEmpty {
                                    state.jumpToResearchOccurrence(pageIndex: ref.referencePageIndex, token: ref.label)
                                } else if isExpanded {
                                    expandedRefIDs.remove(ref.id)
                                } else {
                                    expandedRefIDs.insert(ref.id)
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(ref.label)
                                            .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                                            .foregroundStyle(VellumPalette.accentColor)
                                        if !ref.citations.isEmpty {
                                            Text(settings.t("正文引用 \(ref.citations.count) 处", "\(ref.citations.count) cite(s)"))
                                                .font(.system(size: 10, weight: .medium))
                                                .foregroundStyle(.secondary)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(.quaternary.opacity(0.65), in: Capsule())
                                        }
                                        Spacer()
                                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                            .font(.system(size: 9.5, weight: .semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                    Text(ref.referenceText)
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(isExpanded ? 4 : 2)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if isExpanded {
                                Divider()
                                HStack {
                                    Button {
                                        state.jumpToResearchOccurrence(pageIndex: ref.referencePageIndex, token: ref.label)
                                    } label: {
                                        Label(
                                            settings.t("跳至文末文献表 (p.\(ref.referencePageIndex + 1))", "Jump to Reference List (p.\(ref.referencePageIndex + 1))"),
                                            systemImage: "book.closed"
                                        )
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(VellumPalette.accentColor)
                                    }
                                    .buttonStyle(.plain)
                                    Spacer()
                                }
                                .padding(.bottom, 2)

                                ForEach(ref.citations) { occ in
                                    Button {
                                        state.jumpToResearchOccurrence(pageIndex: occ.pageIndex, token: occ.matchedToken)
                                    } label: {
                                        HStack(alignment: .top, spacing: 5) {
                                            Text("p.\(occ.pageIndex + 1)")
                                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                                .foregroundStyle(VellumPalette.accentColor)
                                                .frame(width: 30, alignment: .leading)
                                            Text(occ.snippet)
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(.primary)
                                                .lineLimit(2)
                                        }
                                        .padding(.vertical, 3)
                                        .padding(.horizontal, 5)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
        }
    }

    private func iconName(for kind: AcademicAssetKind) -> String {
        switch kind {
        case .figure: return "photo"
        case .table: return "tablecells"
        case .equation: return "function"
        }
    }

    @ViewBuilder
    private func emptySectionHint(_ text: String) -> some View {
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
