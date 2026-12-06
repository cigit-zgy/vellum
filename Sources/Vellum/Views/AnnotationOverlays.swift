import SwiftUI

/// PDF Expert-style floating Liquid Glass popover shown immediately after selecting text.
/// Supports background Highlight, Underline, Strikethrough, 5K soft 6-color swatches, and quick Note.
public struct SelectionAnnotationBubble: View {
    @ObservedObject var state: ReaderState
    @ObservedObject private var settings = AppSettings.shared
    let context: SelectionPopoverContext
    let containerSize: CGSize

    public var body: some View {
        let pos = clampedPosition(anchor: context.anchorPoint, bubbleWidth: 376, bubbleHeight: 48)
        VellumGlassGroup(spacing: 8) {
            HStack(spacing: 8) {
                // Markup style selector: Highlight (background color) / Underline / Strikethrough
                HStack(spacing: 2) {
                    ForEach([AnnotationKind.highlight, .underline, .strikeOut], id: \.id) { kind in
                        Button {
                            state.activeMarkupKind = kind
                        } label: {
                            Image(systemName: kind.iconName)
                                .font(.system(size: 13, weight: .semibold))
                                .frame(width: 28, height: 26)
                                .background(
                                    state.activeMarkupKind == kind
                                    ? Color.accentColor.opacity(0.24)
                                    : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                                )
                                .foregroundStyle(state.activeMarkupKind == kind ? Color.accentColor : .primary)
                        }
                        .buttonStyle(.plain)
                        .help(kind.label(english: settings.isEnglish))
                    }
                }

                Divider().frame(height: 18)

                // 5K eye-care 6-color swatches — 1 click applies selected markup style immediately
                HStack(spacing: 7) {
                    ForEach(AnnotationColor.allCases) { swatch in
                        Button {
                            state.applyTextAnnotation(kind: state.activeMarkupKind, color: swatch)
                        } label: {
                            Circle()
                                .fill(swatch.swiftUIColor)
                                .frame(width: 20, height: 20)
                                .overlay(
                                    Circle().strokeBorder(
                                        swatch == settings.defaultAnnotationColor ? Color.primary.opacity(0.75) : Color.black.opacity(0.18),
                                        lineWidth: swatch == settings.defaultAnnotationColor ? 1.8 : 0.8
                                    )
                                )
                        }
                        .buttonStyle(.plain)
                        .help("\(state.activeMarkupKind.label(english: settings.isEnglish)) · \(swatch.label(english: settings.isEnglish))")
                    }
                }

                Divider().frame(height: 18)

                // Quick Highlight + Collapsible Sticky Note
                Button {
                    state.applyTextAnnotation(
                        kind: state.activeMarkupKind,
                        color: settings.defaultAnnotationColor,
                        openNoteEditorAfter: true
                    )
                } label: {
                    Image(systemName: "note.text.badge.plus")
                        .font(.system(size: 13.5, weight: .medium))
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.plain)
                .help(settings.t("标注并添加便签笔记", "Annotate & add note"))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .vellumGlassCapsule(interactive: true)
        }
        .position(x: pos.x, y: pos.y)
    }

    private func clampedPosition(anchor: CGPoint, bubbleWidth: CGFloat, bubbleHeight: CGFloat) -> CGPoint {
        let halfW = bubbleWidth / 2 + 12
        let x = min(max(anchor.x, halfW), max(halfW, containerSize.width - halfW))
        let preferredAbove = anchor.y - (bubbleHeight / 2 + 16)
        let y = preferredAbove > 36 ? preferredAbove : min(containerSize.height - 36, anchor.y + bubbleHeight / 2 + 28)
        return CGPoint(x: x, y: y)
    }
}

/// PDF Expert-style floating Liquid Glass popover shown when clicking an existing annotation.
/// Allows 1-click recolor, switching highlight/underline/strikethrough, collapsible note editing, and deletion.
public struct EditAnnotationBubble: View {
    @ObservedObject var state: ReaderState
    @ObservedObject private var settings = AppSettings.shared
    let context: ExistingAnnotationContext
    let containerSize: CGSize

    @State private var showNoteField: Bool = false
    @State private var noteDraft: String = ""

    public var body: some View {
        let bubbleHeight: CGFloat = showNoteField ? 148 : 48
        let pos = clampedPosition(anchor: context.anchorPoint, bubbleWidth: 360, bubbleHeight: bubbleHeight)

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if context.kind.isTextMarkup {
                    HStack(spacing: 2) {
                        ForEach([AnnotationKind.highlight, .underline, .strikeOut], id: \.id) { kind in
                            Button {
                                state.updateEditingAnnotationKind(kind)
                            } label: {
                                Image(systemName: kind.iconName)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .frame(width: 26, height: 24)
                                    .background(
                                        context.kind == kind ? Color.accentColor.opacity(0.24) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    )
                                    .foregroundStyle(context.kind == kind ? Color.accentColor : .primary)
                            }
                            .buttonStyle(.plain)
                            .help(kind.label(english: settings.isEnglish))
                        }
                    }
                    Divider().frame(height: 16)
                }

                // 6-color recolor swatches
                HStack(spacing: 6) {
                    ForEach(AnnotationColor.allCases) { swatch in
                        Button {
                            state.updateEditingAnnotationColor(swatch)
                        } label: {
                            Circle()
                                .fill(swatch.swiftUIColor)
                                .frame(width: 19, height: 19)
                                .overlay(
                                    Circle().strokeBorder(
                                        swatch == context.color ? Color.primary : Color.black.opacity(0.18),
                                        lineWidth: swatch == context.color ? 2.0 : 0.8
                                    )
                                )
                        }
                        .buttonStyle(.plain)
                        .help(swatch.label(english: settings.isEnglish))
                    }
                }

                Divider().frame(height: 16)

                // Toggle collapsible sticky note editor
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        showNoteField.toggle()
                    }
                } label: {
                    Image(systemName: (noteDraft.isEmpty ? "note.text" : "note.text.badge.plus"))
                        .font(.system(size: 13))
                        .foregroundStyle(showNoteField || !noteDraft.isEmpty ? Color.accentColor : .primary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help(settings.t("展开 / 编辑便签笔记", "Toggle / edit note"))

                // Delete annotation
                Button(role: .destructive) {
                    state.deleteEditingAnnotation()
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.red)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help(settings.t("删除标注", "Delete annotation"))
            }

            if showNoteField {
                VStack(alignment: .trailing, spacing: 6) {
                    TextEditor(text: $noteDraft)
                        .font(.system(size: 12.5))
                        .frame(width: 318, height: 64)
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                    HStack(spacing: 8) {
                        Button(settings.t("收起", "Close")) {
                            withAnimation(.easeInOut(duration: 0.14)) {
                                showNoteField = false
                            }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)

                        Button(settings.t("保存笔记", "Save Note")) {
                            state.updateEditingAnnotationNote(noteDraft)
                            withAnimation(.easeInOut(duration: 0.14)) {
                                showNoteField = false
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .vellumGlassRounded(showNoteField ? 16 : 22, interactive: true)
        .position(x: pos.x, y: pos.y)
        .onAppear {
            let existing = (context.annotation.contents ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            noteDraft = existing
            if !existing.isEmpty {
                showNoteField = true
            }
        }
        .onChange(of: ObjectIdentifier(context.annotation)) { _, _ in
            let existing = (context.annotation.contents ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            noteDraft = existing
            showNoteField = !existing.isEmpty
        }
    }

    private func clampedPosition(anchor: CGPoint, bubbleWidth: CGFloat, bubbleHeight: CGFloat) -> CGPoint {
        let halfW = bubbleWidth / 2 + 14
        let x = min(max(anchor.x, halfW), max(halfW, containerSize.width - halfW))
        let preferredAbove = anchor.y - (bubbleHeight / 2 + 16)
        let y = preferredAbove > (bubbleHeight / 2 + 14)
            ? preferredAbove
            : min(containerSize.height - bubbleHeight / 2 - 14, anchor.y + bubbleHeight / 2 + 24)
        return CGPoint(x: x, y: y)
    }
}

/// Floating Liquid Glass control pill revealed ONLY when the cursor approaches the top edge
/// during Preview-style Pure Full Screen mode.
public struct PureFullScreenTopBar: View {
    @ObservedObject var state: ReaderState
    @ObservedObject private var settings = AppSettings.shared

    public var body: some View {
        HStack(spacing: 10) {
            Text(state.fileURL?.lastPathComponent ?? "Vellum")
                .font(.system(size: 12.5, weight: .semibold))
                .lineLimit(1)
                .frame(maxWidth: 220, alignment: .leading)

            Divider().frame(height: 16)

            Button { state.goToPreviousPage() } label: { Image(systemName: "chevron.left") }
                .buttonStyle(.plain)
            Text("\(state.currentPageIndex + 1) / \(max(1, state.pageCount))")
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.secondary)
            Button { state.goToNextPage() } label: { Image(systemName: "chevron.right") }
                .buttonStyle(.plain)

            Divider().frame(height: 16)

            Button { state.zoomOut() } label: { Image(systemName: "minus.magnifyingglass") }
                .buttonStyle(.plain)
            Button { state.zoomToFit() } label: {
                Text("\(state.scalePercent)%")
                    .font(.system(size: 11.5, design: .monospaced))
            }
            .buttonStyle(.plain)
            Button { state.zoomIn() } label: { Image(systemName: "plus.magnifyingglass") }
                .buttonStyle(.plain)

            Divider().frame(height: 16)

            Button {
                state.isAreaSelectionMode.toggle()
            } label: {
                Image(systemName: "rectangle.dashed")
                    .foregroundStyle(state.isAreaSelectionMode ? Color.accentColor : .primary)
            }
            .buttonStyle(.plain)
            .help(settings.t("区域框选标注（公式/图表）", "Area box annotation (equations/figures)"))

            Button {
                let all = ReadingAppearance.allCases
                let idx = all.firstIndex(of: state.appearance) ?? 0
                state.setAppearance(all[(idx + 1) % all.count])
            } label: {
                Image(systemName: state.appearance.iconName)
            }
            .buttonStyle(.plain)
            .help(settings.t("切换护眼外观", "Cycle reading appearance"))

            Divider().frame(height: 16)

            Button {
                state.togglePureFullScreen()
            } label: {
                Label(settings.t("退出完全全屏 (Esc)", "Exit Pure Full Screen (Esc)"), systemImage: "arrow.down.right.and.arrow.up.left")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .vellumGlassCapsule(interactive: true)
    }
}
