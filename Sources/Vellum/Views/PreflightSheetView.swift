import AppKit
import SwiftUI
import VellumCore

/// Pre-Submission PDF Preflight & 1-Click Anonymize/Flatten Export Sheet (`⇧⌘I`).
public struct PreflightSheetView: View {
    @ObservedObject var state: ReaderState
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.dismiss) private var dismiss

    @State private var includeAnnotationAppearance: Bool = true

    public init(state: ReaderState) {
        self.state = state
    }

    public var body: some View {
        let report = state.computePreflightReport()

        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(settings.t("投稿前预检与双盲匿名导出", "Pre-Submission Preflight & Anonymize"))
                        .font(.system(size: 15, weight: .semibold))
                    if let name = state.fileURL?.lastPathComponent {
                        Text(name)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            if let report {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        // Summary metrics row
                        HStack(spacing: 12) {
                            metricCard(
                                title: settings.t("页数", "Pages"),
                                value: "\(report.pageCount)",
                                ok: true
                            )
                            metricCard(
                                title: settings.t("文件大小", "File Size"),
                                value: ByteCountFormatter.string(fromByteCount: report.fileSizeBytes, countStyle: .file),
                                ok: true
                            )
                            metricCard(
                                title: settings.t("风险项", "Warnings"),
                                value: "\(report.warningCount)",
                                ok: report.warningCount == 0
                            )
                        }

                        // Page Size Uniformity
                        sectionBox(title: settings.t("页面尺寸一致性", "Page Size Uniformity")) {
                            ForEach(report.pageSizeGroups) { group in
                                HStack {
                                    Text(group.paperLabel)
                                        .font(.system(size: 12, weight: .medium))
                                    Spacer()
                                    Text(settings.t(
                                        "\(group.pageIndices.count) 页",
                                        "\(group.pageIndices.count) page(s)"
                                    ))
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                }
                            }
                            if report.hasMixedPageSizes {
                                Label(
                                    settings.t("检测到混排页面尺寸（如 A4 与 US Letter 混用）", "Mixed page sizes detected (e.g., A4 and US Letter)"),
                                    systemImage: "exclamationmark.triangle.fill"
                                )
                                .font(.system(size: 11.5))
                                .foregroundStyle(.orange)
                            }
                        }

                        // Interactive Annotations & Forms
                        sectionBox(title: settings.t("交互式批注与表单", "Interactive Annotations & Forms")) {
                            HStack {
                                Text(settings.t("未展平批注", "Unflattened Annotations"))
                                    .font(.system(size: 12))
                                Spacer()
                                Text("\(report.annotationCount)")
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(report.annotationCount > 0 ? .orange : .green)
                            }
                            HStack {
                                Text(settings.t("表单控件", "Form Fields"))
                                    .font(.system(size: 12))
                                Spacer()
                                Text("\(report.formFieldCount)")
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(report.formFieldCount > 0 ? .orange : .green)
                            }
                        }

                        // Double-Blind Identifying Metadata
                        sectionBox(title: settings.t("双盲审稿元数据检查", "Double-Blind Metadata Audit")) {
                            if !report.metadata.hasIdentifyingMetadata {
                                Label(
                                    settings.t("未发现作者/创建器等身份元数据", "No identifying Author/Creator metadata found"),
                                    systemImage: "checkmark.seal.fill"
                                )
                                .font(.system(size: 12))
                                .foregroundStyle(.green)
                            } else {
                                metaLine("Author", report.metadata.author)
                                metaLine("Creator", report.metadata.creator)
                                metaLine("Producer", report.metadata.producer)
                                metaLine("Title", report.metadata.title)
                                metaLine("Subject", report.metadata.subject)
                                metaLine("Keywords", report.metadata.keywords)
                            }
                        }
                    }
                }
                .frame(maxHeight: 340)

                Divider()

                Toggle(
                    settings.t("展平时保留高亮/批注的视觉外观（移除交互对象与作者信息）", "Preserve visual highlight appearance when flattening (removes interactive objects & metadata)"),
                    isOn: $includeAnnotationAppearance
                )
                .font(.system(size: 12))

                HStack {
                    Button(settings.t("关闭", "Close")) {
                        dismiss()
                    }
                    Spacer()
                    Button {
                        state.exportAnonymizedFlattenedPDF(includeAnnotationAppearance: includeAnnotationAppearance)
                        dismiss()
                    } label: {
                        Label(
                            settings.t("一键展平并导出匿名 PDF…", "Export Anonymized & Flattened PDF…"),
                            systemImage: "shield.lefthalf.filled.badge.checkmark"
                        )
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else {
                Text(settings.t("当前未打开 PDF 文档", "No PDF document is open."))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(18)
        .frame(width: 460)
    }

    private func metricCard(title: String, value: String, ok: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 14, weight: .semibold, design: .monospaced))
                .foregroundStyle(ok ? Color.primary : Color.orange)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func sectionBox<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    @ViewBuilder
    private func metaLine(_ key: String, _ value: String?) -> some View {
        if let value {
            HStack(alignment: .top) {
                Text(key)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 74, alignment: .leading)
                Text(value)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            }
        }
    }
}
