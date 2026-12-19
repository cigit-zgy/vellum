import SwiftUI
import VellumCore

/// Shared 4-color swatch bar used by both floating selection and existing-annotation popovers.
private struct AnnotationSwatchBar: View {
    let selectedColor: AnnotationColor
    let dotSize: CGFloat
    let spacing: CGFloat
    let helpForSwatch: (AnnotationColor) -> String
    let onSelect: (AnnotationColor) -> Void

    var body: some View {
        HStack(spacing: spacing) {
            ForEach(AnnotationColor.allCases) { swatch in
                let isSelected = (swatch == selectedColor)
                Button { onSelect(swatch) } label: {
                    Circle()
                        .fill(swatch.swiftUIColor)
                        .frame(width: dotSize, height: dotSize)
                        .overlay(
                            Circle().strokeBorder(
                                isSelected ? Color.primary.opacity(0.9) : Color.primary.opacity(0.22),
                                lineWidth: isSelected ? 2.0 : 0.8
                            )
                        )
                }
                .buttonStyle(.plain)
                .help(helpForSwatch(swatch))
            }
        }
    }
}

/// PDF Expert-style floating annotation bar shown immediately after selecting text.
public struct SelectionAnnotationBubble: View {
    @ObservedObject var state: ReaderState
    @ObservedObject private var settings = AppSettings.shared
    let context: SelectionPopoverContext
    let containerSize: CGSize

    public var body: some View {
        let _ = settings.annotationPaletteVersion
        let pos = ViewportOverlayGeometry.clampOverlayCenter(
            anchor: context.anchorPoint,
            overlaySize: CGSize(width: 340, height: 46),
            containerSize: containerSize,
            edgeMargin: 12,
            aboveGap: 16,
            belowGap: 28
        )
        VellumGlassGroup(spacing: 8) {
            HStack(spacing: 8) {
                AnnotationSwatchBar(
                    selectedColor: settings.defaultAnnotationColor,
                    dotSize: 20,
                    spacing: 7,
                    helpForSwatch: { "\(AnnotationKind.highlight.label(english: settings.isEnglish)) · \($0.label(english: settings.isEnglish))" },
                    onSelect: { state.applyTextAnnotation(kind: .highlight, color: $0) }
                )
                Divider().frame(height: 18)
                HStack(spacing: 4) {
                    quickButton("underline", help: settings.t("添加下划线", "Underline")) {
                        state.applyTextAnnotation(kind: .underline, color: settings.defaultAnnotationColor)
                    }
                    quickButton("strikethrough", help: settings.t("添加删除线", "Strikethrough")) {
                        state.applyTextAnnotation(kind: .strikeOut, color: settings.defaultAnnotationColor)
                    }
                    quickButton("note.text.badge.plus", help: settings.t("高亮并添加便签笔记", "Highlight & add note")) {
                        state.applyTextAnnotation(kind: .highlight, color: settings.defaultAnnotationColor, openNoteEditorAfter: true)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .vellumGlassRounded(VellumPalette.Radius.medium, interactive: true)
        }
        .position(x: pos.x, y: pos.y)
    }

    private func quickButton(_ icon: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13.5, weight: .semibold))
                .frame(width: 28, height: 26)
                .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// PDF Expert-style floating edit popover shown when clicking an existing annotation.
public struct EditAnnotationBubble: View {
    @ObservedObject var state: ReaderState
    @ObservedObject private var settings = AppSettings.shared
    let context: ExistingAnnotationContext
    let containerSize: CGSize
    @State private var showNoteField: Bool = false
    @State private var noteDraft: String = ""

    public var body: some View {
        let _ = settings.annotationPaletteVersion
        let pos = ViewportOverlayGeometry.clampOverlayCenter(
            anchor: context.anchorPoint,
            overlaySize: CGSize(width: 360, height: showNoteField ? 148 : 48),
            containerSize: containerSize,
            edgeMargin: 14,
            aboveGap: 16,
            belowGap: 24
        )

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if context.kind.isTextMarkup {
                    HStack(spacing: 2) {
                        ForEach([AnnotationKind.highlight, .underline, .strikeOut], id: \.id) { kind in
                            let active = (context.kind == kind)
                            Button { state.updateEditingAnnotationKind(kind) } label: {
                                Image(systemName: kind.iconName)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .frame(width: 26, height: 24)
                                    .background(active ? VellumPalette.accentColor.opacity(0.24) : .clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                    .foregroundStyle(active ? VellumPalette.accentColor : .primary)
                            }
                            .buttonStyle(.plain)
                            .help(kind.label(english: settings.isEnglish))
                        }
                    }
                    Divider().frame(height: 16)
                }

                AnnotationSwatchBar(
                    selectedColor: context.color,
                    dotSize: 19,
                    spacing: 6,
                    helpForSwatch: { $0.label(english: settings.isEnglish) },
                    onSelect: { state.updateEditingAnnotationColor($0) }
                )

                Divider().frame(height: 16)

                if context.kind.isTextMarkup {
                    editIconButton("doc.on.doc", help: settings.t("复制标注文字", "Copy annotated text")) {
                        state.copyEditingAnnotationText()
                    }
                } else if context.kind == .rectangle {
                    editIconButton("photo.badge.arrow.down", help: settings.t("复制 300 DPI 高清图（Keynote / PPT）", "Copy 300 DPI PNG (Keynote / PPT)")) {
                        state.copyAreaAnnotationAsPNG(dpi: 300)
                    }
                    editIconButton("doc.richtext", help: settings.t("复制矢量 PDF 切片（Illustrator / LaTeX）", "Copy vector PDF slice (Illustrator / LaTeX)")) {
                        state.copyAreaAnnotationAsPDFSlice()
                    }
                }

                editIconButton(
                    noteDraft.isEmpty ? "note.text" : "note.text.badge.plus",
                    tint: (showNoteField || !noteDraft.isEmpty) ? VellumPalette.accentColor : .primary,
                    help: settings.t("展开或编辑便签笔记", "Toggle or edit note")
                ) {
                    withAnimation(.easeInOut(duration: 0.16)) { showNoteField.toggle() }
                }

                editIconButton("trash", tint: .red, help: settings.t("删除标注", "Delete annotation")) {
                    state.deleteEditingAnnotation()
                }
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
        .position(x: pos.x, y: pos.y)
        .onAppear { syncNoteState() }
        .onChange(of: ObjectIdentifier(context.annotation)) { _, _ in syncNoteState() }
    }

    private func syncNoteState() {
        let existing = (context.annotation.contents ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        noteDraft = existing
        showNoteField = !existing.isEmpty || context.openNoteEditor
    }

    private func editIconButton(_ icon: String, tint: Color = .primary, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 12.5)).foregroundStyle(tint).frame(width: 24, height: 24)
        }
        .buttonStyle(.plain)
        .help(help)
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
                .font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
            Button { state.goToNextPage() } label: { Image(systemName: "chevron.right") }.buttonStyle(.plain)
            Divider().frame(height: 16)
            Button { state.zoomOut() } label: { Image(systemName: "minus.magnifyingglass") }.buttonStyle(.plain)
            Button { state.zoomToFit() } label: { Text("\(state.scalePercent)%").font(.system(size: 11.5, design: .monospaced)) }.buttonStyle(.plain)
            Button { state.zoomIn() } label: { Image(systemName: "plus.magnifyingglass") }.buttonStyle(.plain)
            Divider().frame(height: 16)
            Button { state.isAreaSelectionMode.toggle() } label: {
                Image(systemName: "rectangle.dashed").foregroundStyle(state.isAreaSelectionMode ? VellumPalette.accentColor : .primary)
            }
            .buttonStyle(.plain)
            .help(settings.t("区域框选标注", "Area box annotation"))

            Button {
                let all = ReadingAppearance.allCases
                state.setAppearance(all[((all.firstIndex(of: state.appearance) ?? 0) + 1) % all.count])
            } label: { Image(systemName: state.appearance.iconName) }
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
            Image(systemName: "scope").foregroundStyle(VellumPalette.accentColor)
            Text(label).font(.system(size: 12, weight: .semibold))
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
