import SwiftUI

/// PDF Expert-style floating annotation bar shown immediately after selecting text:
/// - 1-click Highlight (any of the 6 Claude dark color dots)
/// - 1-click Underline (immediately applies underline in the current default color)
/// - 1-click Strikethrough (immediately applies strikethrough in the current default color)
/// - 1-click Highlight + Note
public struct SelectionAnnotationBubble: View {
    @ObservedObject var state: ReaderState
    @ObservedObject private var settings = AppSettings.shared
    let context: SelectionPopoverContext
    let containerSize: CGSize

    public var body: some View {
        let _ = settings.annotationPaletteVersion
        let pos = clampedPosition(anchor: context.anchorPoint, bubbleWidth: 340, bubbleHeight: 46)
        VellumGlassGroup(spacing: 8) {
            HStack(spacing: 8) {
                // 6-color swatches — 1 click immediately applies Highlight in that color
                HStack(spacing: 7) {
                    ForEach(AnnotationColor.allCases) { swatch in
                        Button {
                            state.applyTextAnnotation(kind: .highlight, color: swatch)
                        } label: {
                            Circle()
                                .fill(swatch.swiftUIColor)
                                .frame(width: 20, height: 20)
                                .overlay(
                                    Circle().strokeBorder(
                                        swatch == settings.defaultAnnotationColor ? Color.primary.opacity(0.85) : Color.primary.opacity(0.22),
                                        lineWidth: swatch == settings.defaultAnnotationColor ? 1.8 : 0.8
                                    )
                                )
                        }
                        .buttonStyle(.plain)
                        .help("\(AnnotationKind.highlight.label(english: settings.isEnglish)) · \(swatch.label(english: settings.isEnglish))")
                    }
                }

                Divider().frame(height: 18)

                // Direct 1-click Underline & Strikethrough (exact PDF Expert interaction)
                HStack(spacing: 4) {
                    Button {
                        state.applyTextAnnotation(kind: .underline, color: settings.defaultAnnotationColor)
                    } label: {
                        Image(systemName: "underline")
                            .font(.system(size: 13.5, weight: .semibold))
                            .frame(width: 28, height: 26)
                            .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help(settings.t("添加下划线", "Underline"))

                    Button {
                        state.applyTextAnnotation(kind: .strikeOut, color: settings.defaultAnnotationColor)
                    } label: {
                        Image(systemName: "strikethrough")
                            .font(.system(size: 13.5, weight: .semibold))
                            .frame(width: 28, height: 26)
                            .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help(settings.t("添加删除线", "Strikethrough"))

                    Button {
                        state.applyTextAnnotation(
                            kind: .highlight,
                            color: settings.defaultAnnotationColor,
                            openNoteEditorAfter: true
                        )
                    } label: {
                        Image(systemName: "note.text.badge.plus")
                            .font(.system(size: 13.5, weight: .medium))
                            .frame(width: 28, height: 26)
                            .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help(settings.t("高亮并添加便签笔记", "Highlight & add note"))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .vellumGlassRounded(VellumPalette.Radius.medium, interactive: true)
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

/// PDF Expert-style floating edit popover shown when clicking an existing annotation.
/// Supports 1-click recolor, switching highlight/underline/strikethrough, collapsible note editing, and deletion.
public struct EditAnnotationBubble: View {
    @ObservedObject var state: ReaderState
    @ObservedObject private var settings = AppSettings.shared
    let context: ExistingAnnotationContext
    let containerSize: CGSize

    @State private var showNoteField: Bool = false
    @State private var noteDraft: String = ""

    public var body: some View {
        let _ = settings.annotationPaletteVersion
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
                                        context.kind == kind ? VellumPalette.accentColor.opacity(0.24) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    )
                                    .foregroundStyle(context.kind == kind ? VellumPalette.accentColor : .primary)
                            }
                            .buttonStyle(.plain)
                            .help(kind.label(english: settings.isEnglish))
                        }
                    }
                    Divider().frame(height: 16)
                }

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
                                        swatch == context.color ? Color.primary : Color.primary.opacity(0.22),
                                        lineWidth: swatch == context.color ? 2.0 : 0.8
                                    )
                                )
                        }
                        .buttonStyle(.plain)
                        .help(swatch.label(english: settings.isEnglish))
                    }
                }

                Divider().frame(height: 16)

                if context.kind.isTextMarkup {
                    Button {
                        state.copyEditingAnnotationText()
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.primary)
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .help(settings.t("复制标注文字", "Copy annotated text"))
                } else if context.kind == .rectangle {
                    Button {
                        state.copyAreaAnnotationAsPNG(dpi: 300)
                    } label: {
                        Image(systemName: "photo.badge.arrow.down")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.primary)
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .help(settings.t("复制 300 DPI 高清图（Keynote / PPT）", "Copy 300 DPI PNG (Keynote / PPT)"))

                    Button {
                        state.copyAreaAnnotationAsPDFSlice()
                    } label: {
                        Image(systemName: "doc.richtext")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.primary)
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .help(settings.t("复制矢量 PDF 切片（Illustrator / LaTeX）", "Copy vector PDF slice (Illustrator / LaTeX)"))
                }

                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        showNoteField.toggle()
                    }
                } label: {
                    Image(systemName: (noteDraft.isEmpty ? "note.text" : "note.text.badge.plus"))
                        .font(.system(size: 13))
                        .foregroundStyle(showNoteField || !noteDraft.isEmpty ? VellumPalette.accentColor : .primary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help(settings.t("展开或编辑便签笔记", "Toggle or edit note"))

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
                        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 5, style: .continuous))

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
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .vellumGlassRounded(VellumPalette.Radius.medium, interactive: true)
        .position(x: pos.x, y: pos.y)
        .onAppear {
            let existing = (context.annotation.contents ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            noteDraft = existing
            if !existing.isEmpty || context.openNoteEditor {
                showNoteField = true
            }
        }
        .onChange(of: ObjectIdentifier(context.annotation)) { _, _ in
            let existing = (context.annotation.contents ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            noteDraft = existing
            showNoteField = !existing.isEmpty || context.openNoteEditor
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

/// Floating control pill revealed ONLY when the cursor approaches the top edge during Pure Full Screen mode.
public struct PureFullScreenTopBar: View {
    @ObservedObject var state: ReaderState
    let onExitFullScreen: () -> Void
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
                    .foregroundStyle(state.isAreaSelectionMode ? VellumPalette.accentColor : .primary)
            }
            .buttonStyle(.plain)
            .help(settings.t("区域框选标注", "Area box annotation"))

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
                onExitFullScreen()
            } label: {
                Label(settings.t("退出完全全屏", "Exit Pure Full Screen"), systemImage: "arrow.down.right.and.arrow.up.left")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .vellumGlassRounded(VellumPalette.Radius.medium, interactive: true)
    }
}

/// Brief animated pulse banner displayed when LaTeX Forward Sync (`vellum://sync`) jumps into the PDF.
public struct ForwardSyncPulseBanner: View {
    let token: Int
    let label: String
    @State private var isVisible: Bool = false

    public init(token: Int, label: String) {
        self.token = token
        self.label = label
    }

    public var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "scope")
                .foregroundStyle(VellumPalette.accentColor)
            Text(label)
                .font(.system(size: 12, weight: .semibold))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .vellumGlassRounded(VellumPalette.Radius.medium, interactive: false)
        .overlay(
            RoundedRectangle(cornerRadius: VellumPalette.Radius.medium, style: .continuous)
                .strokeBorder(VellumPalette.accentColor.opacity(0.65), lineWidth: 1.5)
        )
        .opacity(isVisible ? 1 : 0)
        .scaleEffect(isVisible ? 1.0 : 0.96)
        .onAppear { triggerPulse() }
        .onChange(of: token) { _, _ in triggerPulse() }
    }

    private func triggerPulse() {
        withAnimation(.easeOut(duration: 0.16)) { isVisible = true }
        let captured = token
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            guard captured == token else { return }
            withAnimation(.easeIn(duration: 0.35)) { isVisible = false }
        }
    }
}
