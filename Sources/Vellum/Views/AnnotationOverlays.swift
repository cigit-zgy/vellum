import SwiftUI
import VellumCore

/// Shared circular annotation swatch dot used in floating bubbles, continuous bar, and sidebar filters.
struct PaletteSwatchDot: View {
    let color: Color
    let size: CGFloat
    let isSelected: Bool

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .overlay(
                Circle().strokeBorder(
                    isSelected ? Color.primary : Color.black.opacity(0.22),
                    lineWidth: isSelected ? 1.9 : 0.8
                )
            )
    }
}

private func clampedPopoverPosition(
    anchor: CGPoint,
    bubbleWidth: CGFloat,
    bubbleHeight: CGFloat,
    containerSize: CGSize,
    edgePadding: CGFloat = 14
) -> CGPoint {
    let halfW = bubbleWidth / 2 + edgePadding
    let x = min(max(anchor.x, halfW), max(halfW, containerSize.width - halfW))
    let preferredAbove = anchor.y - (bubbleHeight / 2 + 16)
    let minY = max(36, bubbleHeight / 2 + edgePadding)
    let y = preferredAbove > minY
        ? preferredAbove
        : min(containerSize.height - minY, anchor.y + bubbleHeight / 2 + 26)
    return CGPoint(x: x, y: y)
}

/// PDF Expert-style floating annotation bar shown immediately after selecting text.
public struct SelectionAnnotationBubble: View {
    @ObservedObject var state: ReaderState
    @ObservedObject private var settings = AppSettings.shared
    let context: SelectionPopoverContext
    let containerSize: CGSize

    public var body: some View {
        let palette = settings.annotationPalette
        let pos = clampedPopoverPosition(
            anchor: context.anchorPoint,
            bubbleWidth: CGFloat(palette.count) * 28 + 188,
            bubbleHeight: 46,
            containerSize: containerSize,
            edgePadding: 12
        )
        VellumGlassGroup(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(Array(palette.enumerated()), id: \.element.id) { idx, swatch in
                        Button {
                            state.applyTextAnnotation(kind: .highlight, color: swatch)
                        } label: {
                            PaletteSwatchDot(
                                color: swatch.swiftUIColor,
                                size: 20,
                                isSelected: swatch.id == settings.defaultAnnotationColor.id
                            )
                        }
                        .buttonStyle(.plain)
                        .help("\(AnnotationKind.highlight.label(english: settings.isEnglish)) · \(swatch.label(english: settings.isEnglish)) (\(idx + 1))")
                    }
                }

                Divider().frame(height: 18)

                HStack(spacing: 4) {
                    iconAction("underline", weight: .semibold, help: settings.t("添加下划线 (U)", "Underline (U)")) {
                        state.applyTextAnnotation(kind: .underline, color: settings.defaultAnnotationColor)
                    }
                    iconAction("strikethrough", weight: .semibold, help: settings.t("添加删除线 (S)", "Strikethrough (S)")) {
                        state.applyTextAnnotation(kind: .strikeOut, color: settings.defaultAnnotationColor)
                    }
                    iconAction("note.text.badge.plus", weight: .medium, help: settings.t("高亮并添加便签笔记 (N)", "Highlight & add note (N)")) {
                        state.applyTextAnnotation(kind: .highlight, color: settings.defaultAnnotationColor, openNoteEditorAfter: true)
                    }
                    iconAction("doc.on.doc", size: 12.5, weight: .medium, help: settings.t("复制文字", "Copy text")) {
                        state.copySelectionPopoverText()
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .vellumGlassRounded(VellumPalette.Radius.medium, interactive: true)
        }
        .position(pos)
    }

    private func iconAction(_ symbol: String, size: CGFloat = 13.5, weight: Font.Weight, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: weight))
                .frame(width: 28, height: 26)
                .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// PDF Expert-style floating edit popover shown when editing an existing annotation or its note.
public struct EditAnnotationBubble: View {
    @ObservedObject var state: ReaderState
    @ObservedObject private var settings = AppSettings.shared
    let context: ExistingAnnotationContext
    let containerSize: CGSize

    @State private var showNoteField: Bool = false
    @State private var noteDraft: String = ""

    public var body: some View {
        let palette = settings.annotationPalette
        let pos = clampedPopoverPosition(
            anchor: context.anchorPoint,
            bubbleWidth: max(340, CGFloat(palette.count) * 26 + 210),
            bubbleHeight: showNoteField ? 148 : 48,
            containerSize: containerSize
        )

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if context.kind.isTextMarkup {
                    HStack(spacing: 2) {
                        ForEach([AnnotationKind.highlight, .underline, .strikeOut], id: \.id) { kind in
                            Button { state.updateEditingAnnotationKind(kind) } label: {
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
                    ForEach(palette) { swatch in
                        Button { state.updateEditingAnnotationColor(swatch) } label: {
                            PaletteSwatchDot(
                                color: swatch.swiftUIColor,
                                size: 19,
                                isSelected: swatch.matchesVisually(context.color)
                            )
                        }
                        .buttonStyle(.plain)
                        .help("\(swatch.label(english: settings.isEnglish)) (\(swatch.hex))")
                    }
                }

                Divider().frame(height: 16)

                Button {
                    withAnimation(.easeInOut(duration: 0.16)) { showNoteField.toggle() }
                } label: {
                    Image(systemName: noteDraft.isEmpty ? "note.text" : "note.text.badge.plus")
                        .font(.system(size: 13))
                        .foregroundStyle(showNoteField || !noteDraft.isEmpty ? VellumPalette.accentColor : .primary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help(settings.t("展开或编辑便签笔记", "Toggle or edit note"))

                Button(role: .destructive) { state.deleteEditingAnnotation() } label: {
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
                            withAnimation(.easeInOut(duration: 0.14)) { showNoteField = false }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)

                        Button(settings.t("保存笔记", "Save Note")) {
                            state.updateEditingAnnotationNote(noteDraft)
                            withAnimation(.easeInOut(duration: 0.14)) { showNoteField = false }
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
        .position(pos)
        .onAppear { syncNoteDraft() }
        .onChange(of: ObjectIdentifier(context.annotation)) { _, _ in syncNoteDraft() }
    }

    private func syncNoteDraft() {
        let existing = (context.annotation.contents ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        noteDraft = existing
        showNoteField = !existing.isEmpty || context.openNoteEditor
    }
}

/// PDF Expert-style floating continuous annotation pill shown when continuous markup mode is active.
public struct ContinuousAnnotateBar: View {
    @ObservedObject var state: ReaderState
    @ObservedObject private var settings = AppSettings.shared

    public var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 3) {
                ForEach([AnnotationKind.highlight, .underline, .strikeOut], id: \.id) { kind in
                    let isSelected = (state.continuousMarkupKind == kind)
                    Button {
                        state.continuousMarkupKind = kind
                        state.activeMarkupKind = kind
                    } label: {
                        Image(systemName: kind.iconName)
                            .font(.system(size: 12.5, weight: .semibold))
                            .frame(width: 26, height: 24)
                            .background(
                                isSelected ? VellumPalette.accentColor.opacity(0.24) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                            )
                            .foregroundStyle(isSelected ? VellumPalette.accentColor : .primary)
                    }
                    .buttonStyle(.plain)
                    .help(kind.label(english: settings.isEnglish))
                }
            }

            Divider().frame(height: 16)

            HStack(spacing: 7) {
                ForEach(Array(settings.annotationPalette.enumerated()), id: \.element.id) { idx, swatch in
                    Button { settings.defaultAnnotationColorID = swatch.id } label: {
                        PaletteSwatchDot(
                            color: swatch.swiftUIColor,
                            size: 18,
                            isSelected: swatch.id == settings.defaultAnnotationColor.id
                        )
                    }
                    .buttonStyle(.plain)
                    .help("\(swatch.label(english: settings.isEnglish)) (\(idx + 1))")
                }
            }

            Divider().frame(height: 16)

            Text(settings.t("连续标注 · Esc 退出", "Continuous · Esc"))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)

            Button { state.continuousMarkupKind = nil } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help(settings.t("退出连续标注模式", "Exit continuous annotation mode"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .vellumGlassRounded(VellumPalette.Radius.medium, interactive: true)
    }
}

/// Floating control pill revealed when the cursor approaches the top edge during Pure Full Screen mode.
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

            Button { state.goToPreviousPage() } label: { Image(systemName: "chevron.left") }.buttonStyle(.plain)
            Text("\(state.currentPageIndex + 1) / \(max(1, state.pageCount))")
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.secondary)
            Button { state.goToNextPage() } label: { Image(systemName: "chevron.right") }.buttonStyle(.plain)

            Divider().frame(height: 16)

            Button { state.zoomOut() } label: { Image(systemName: "minus.magnifyingglass") }.buttonStyle(.plain)
            Button { state.zoomToFit() } label: {
                Text("\(state.scalePercent)%").font(.system(size: 11.5, design: .monospaced))
            }.buttonStyle(.plain)
            Button { state.zoomIn() } label: { Image(systemName: "plus.magnifyingglass") }.buttonStyle(.plain)

            Divider().frame(height: 16)

            Button { state.isAreaSelectionMode.toggle() } label: {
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

            Button(action: onExitFullScreen) {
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
