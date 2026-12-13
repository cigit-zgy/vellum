import SwiftUI
import VellumCore

/// Native macOS Settings / Preferences window (Cmd+,) with strict single-language ZH / EN consistency,
/// Liquid Glass toggle + macOS-style intensity slider with live preview.
public struct PreferencesView: View {
    @ObservedObject private var settings = AppSettings.shared
    @State private var hexDraft: String = ""

    public init() {}

    public var body: some View {
        TabView {
            generalTab
                .tabItem {
                    Label(settings.t("通用", "General"), systemImage: "gearshape")
                }

            appearanceTab
                .tabItem {
                    Label(settings.t("外观与玻璃", "Appearance"), systemImage: "sparkles")
                }

            annotationsTab
                .tabItem {
                    Label(settings.t("标注", "Annotations"), systemImage: "highlighter")
                }
        }
        .padding(18)
        .frame(width: 550, height: 470)
    }

    private var generalTab: some View {
        Form {
            Section(settings.t("界面语言", "Language")) {
                Picker(settings.t("显示语言", "Interface Language"), selection: $settings.language) {
                    ForEach(AppLanguage.allCases) { lang in
                        Text(lang.label(english: settings.isEnglish)).tag(lang)
                    }
                }
                .pickerStyle(.segmented)

                if settings.needsRelaunchForSystemMenus {
                    HStack {
                        Text(settings.t("重启应用可让顶部系统菜单与右键菜单完全同步该语言", "Relaunch to sync macOS system menus to this language"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(settings.t("立即重启", "Relaunch Now")) {
                            settings.relaunchApplication()
                        }
                        .controlSize(.small)
                    }
                }
            }

            Section(settings.t("阅读默认值", "Reading Defaults")) {
                Picker(settings.t("默认版式", "Default Layout"), selection: $settings.defaultLayout) {
                    ForEach(DisplayLayoutMode.allCases) { mode in
                        Label(mode.label(english: settings.isEnglish), systemImage: mode.iconName).tag(mode)
                    }
                }

                Picker(settings.t("默认缩放", "Default Zoom"), selection: $settings.defaultZoomPreset) {
                    ForEach(DefaultZoomPreset.allCases) { preset in
                        Text(preset.label(english: settings.isEnglish)).tag(preset)
                    }
                }

                Toggle(settings.t("记住每篇文档的阅读页码与缩放位置", "Remember last reading page & zoom per document"), isOn: $settings.rememberPosition)
                Toggle(settings.t("记住窗口尺寸与位置", "Remember window size & position"), isOn: $settings.rememberWindowSize)
            }

            HStack {
                Spacer()
                Button(settings.t("恢复默认设置", "Reset to Defaults")) {
                    settings.resetToDefaults()
                }
            }
            .padding(.top, 4)
        }
        .formStyle(.grouped)
    }

    private var appearanceTab: some View {
        Form {
            Section(settings.t("应用界面主题（默认跟随系统）", "App Theme (Default: Follow System)")) {
                Picker(settings.t("白天 / 黑夜模式", "Light / Dark Mode"), selection: $settings.appTheme) {
                    ForEach(AppThemeMode.allCases) { mode in
                        Text(mode.label(english: settings.isEnglish)).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }

            Section(settings.t("液态玻璃效果", "Liquid Glass")) {
                Toggle(settings.t("开启液态玻璃", "Enable Liquid Glass"), isOn: $settings.enableLiquidGlass)

                if settings.enableLiquidGlass {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(settings.t("遮罩与磨砂程度", "Tint & Frost Intensity"))
                            Spacer()
                            Text(glassLevelLabel)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        HStack(spacing: 8) {
                            Text(settings.t("清透", "Clear"))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Slider(value: $settings.glassTintOpacity, in: 0.15...0.95, step: 0.05)
                            Text(settings.t("高遮罩", "Tinted"))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    }

                    // Live preview of current glass intensity over simulated text
                    ZStack {
                        HStack(spacing: 10) {
                            Text(settings.t("正文背景示例文字 12345 对比度测试", "Sample background text 12345 legibility check"))
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 38)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))

                        Text(settings.t("悬浮条预览 · 3 / 22", "Overlay Preview · 3 / 22"))
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .vellumGlassRounded(VellumPalette.Radius.medium)
                    }
                }

                Picker(settings.t("完全全屏画布背景", "Pure Full Screen Backdrop"), selection: $settings.fullScreenBackground) {
                    ForEach(FullScreenBackgroundStyle.allCases) { bg in
                        Text(bg.label(english: settings.isEnglish)).tag(bg)
                    }
                }

                Toggle(settings.t("显示底部操作提示胶囊", "Show bottom status pill"), isOn: $settings.showStatusToast)
            }

            Section(settings.t("护眼纸张外观", "Eye-Care Paper Mode")) {
                Picker(settings.t("默认纸张外观", "Default Paper Mode"), selection: $settings.defaultAppearance) {
                    ForEach(ReadingAppearance.allCases) { mode in
                        Label(mode.label(english: settings.isEnglish), systemImage: mode.iconName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                HStack {
                    Text(settings.t("暖羊皮纸色温强度", "Warm Vellum Tint"))
                    Slider(value: $settings.warmthIntensity, in: 0.3...1.3, step: 0.05)
                    Text("\(Int((settings.warmthIntensity * 100).rounded()))%")
                        .font(.system(size: 11.5, design: .monospaced))
                        .frame(width: 42, alignment: .trailing)
                }

                HStack {
                    Text(settings.t("深色护眼对比度", "Smart Dark Contrast"))
                    Slider(value: $settings.darkContrast, in: 0.75...1.05, step: 0.02)
                    Text("\(Int((settings.darkContrast * 100).rounded()))%")
                        .font(.system(size: 11.5, design: .monospaced))
                        .frame(width: 42, alignment: .trailing)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var glassLevelLabel: String {
        let pct = Int((settings.glassTintOpacity * 100).rounded())
        if settings.glassTintOpacity < 0.35 {
            return settings.t("清透 \(pct)%", "Clear \(pct)%")
        } else if settings.glassTintOpacity < 0.70 {
            return settings.t("均衡 \(pct)%", "Balanced \(pct)%")
        } else {
            return settings.t("高遮罩 \(pct)%", "Frosted \(pct)%")
        }
    }

    private var annotationsTab: some View {
        let activeSwatch = settings.defaultAnnotationColor
        let activeIndex = settings.annotationPalette.firstIndex(where: { $0.id == activeSwatch.id }) ?? 0

        let selectedColorBinding = Binding<Color>(
            get: { settings.defaultAnnotationColor.swiftUIColor },
            set: { newColor in
                let ns = NSColor(newColor)
                let hex = AnnotationColor.hex(from: ns)
                settings.updatePaletteColor(id: settings.defaultAnnotationColor.id, hex: hex)
                hexDraft = hex
            }
        )

        return Form {
            Section(settings.t("标注调色板（参考 PDF Expert，支持自由改色与增删）", "Annotation Palette (PDF Expert Style — Customize, Add & Reorder)")) {
                VStack(alignment: .leading, spacing: 12) {
                    // Swatch row + Add button
                    HStack(spacing: 12) {
                        ForEach(Array(settings.annotationPalette.enumerated()), id: \.element.id) { idx, swatch in
                            let isSelected = (swatch.id == activeSwatch.id)
                            Button {
                                settings.defaultAnnotationColorID = swatch.id
                                hexDraft = swatch.hex
                            } label: {
                                VStack(spacing: 4) {
                                    ZStack {
                                        Circle()
                                            .fill(swatch.swiftUIColor)
                                            .frame(width: 28, height: 28)
                                            .overlay(
                                                Circle().strokeBorder(
                                                    Color.black.opacity(0.22),
                                                    lineWidth: 0.9
                                                )
                                            )
                                        if isSelected {
                                            Circle()
                                                .strokeBorder(Color.primary, lineWidth: 2.0)
                                                .frame(width: 34, height: 34)
                                            Image(systemName: "checkmark")
                                                .font(.system(size: 11, weight: .bold))
                                                .foregroundStyle(Color(red: 0.12, green: 0.12, blue: 0.14))
                                        }
                                    }
                                    .frame(width: 34, height: 34)

                                    Text("\(idx + 1)")
                                        .font(.system(size: 10, weight: isSelected ? .semibold : .regular, design: .monospaced))
                                        .foregroundStyle(isSelected ? .primary : .secondary)
                                }
                            }
                            .buttonStyle(.plain)
                            .help("\(swatch.label(english: settings.isEnglish)) (\(swatch.hex)) · \(settings.t("右键可排序或删除", "Right-click to reorder or remove"))")
                            .contextMenu {
                                Button(settings.t("设为默认颜色", "Set as Default")) {
                                    settings.defaultAnnotationColorID = swatch.id
                                    hexDraft = swatch.hex
                                }
                                if idx > 0 {
                                    Button(settings.t("向左移动", "Move Left")) {
                                        settings.movePaletteColor(id: swatch.id, by: -1)
                                    }
                                }
                                if idx < settings.annotationPalette.count - 1 {
                                    Button(settings.t("向右移动", "Move Right")) {
                                        settings.movePaletteColor(id: swatch.id, by: 1)
                                    }
                                }
                                if settings.annotationPalette.count > 1 {
                                    Divider()
                                    Button(role: .destructive) {
                                        settings.removePaletteColor(id: swatch.id)
                                        hexDraft = settings.defaultAnnotationColor.hex
                                    } label: {
                                        Text(settings.t("删除此颜色", "Remove Color"))
                                    }
                                }
                                Divider()
                                Button(settings.t("恢复默认配色", "Restore Default Colors")) {
                                    settings.restoreDefaultAnnotationPalette()
                                    hexDraft = settings.defaultAnnotationColor.hex
                                }
                            }
                        }

                        if settings.annotationPalette.count < 8 {
                            Button {
                                if let added = settings.addPaletteColor(hex: "#FFB366") {
                                    hexDraft = added.hex
                                }
                            } label: {
                                VStack(spacing: 4) {
                                    ZStack {
                                        Circle()
                                            .strokeBorder(Color.secondary.opacity(0.45), style: StrokeStyle(lineWidth: 1.2, dash: [3, 2]))
                                            .frame(width: 28, height: 28)
                                        Image(systemName: "plus")
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(.secondary)
                                    }
                                    .frame(width: 34, height: 34)
                                    Text(settings.t("新增", "Add"))
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                            .help(settings.t("添加自定义颜色（最多 8 个）", "Add custom color (up to 8)"))
                        }
                    }

                    Divider()

                    // Inline custom color editor for currently selected swatch (ColorPicker + Hex + Reorder/Remove/Restore)
                    HStack(spacing: 12) {
                        ColorPicker(
                            settings.t("修改第 \(activeIndex + 1) 色", "Edit Color #\(activeIndex + 1)"),
                            selection: selectedColorBinding,
                            supportsOpacity: false
                        )
                        .font(.system(size: 12.5))

                        HStack(spacing: 4) {
                            Text("Hex")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                            TextField("#73FDFF", text: $hexDraft)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12, design: .monospaced))
                                .frame(width: 84)
                                .onSubmit {
                                    applyHexDraft()
                                }
                        }

                        Spacer()

                        HStack(spacing: 4) {
                            Button {
                                settings.movePaletteColor(id: activeSwatch.id, by: -1)
                            } label: {
                                Image(systemName: "chevron.left")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .controlSize(.small)
                            .disabled(activeIndex <= 0)
                            .help(settings.t("左移顺序", "Move left"))

                            Button {
                                settings.movePaletteColor(id: activeSwatch.id, by: 1)
                            } label: {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .controlSize(.small)
                            .disabled(activeIndex >= settings.annotationPalette.count - 1)
                            .help(settings.t("右移顺序", "Move right"))

                            Button {
                                settings.removePaletteColor(id: activeSwatch.id)
                                hexDraft = settings.defaultAnnotationColor.hex
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 11))
                            }
                            .controlSize(.small)
                            .disabled(settings.annotationPalette.count <= 1)
                            .help(settings.t("删除当前色", "Remove selected color"))
                        }
                    }

                    HStack {
                        Text(settings.t("点击色板圆点或取色器即可用色轮 / 吸管 / 十六进制码自由换色。", "Click any color dot or picker to customize via color wheel, eyedropper, or Hex."))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(settings.t("恢复默认配色", "Restore Defaults")) {
                            settings.restoreDefaultAnnotationPalette()
                            hexDraft = settings.defaultAnnotationColor.hex
                        }
                        .controlSize(.small)
                    }
                }
                .padding(.vertical, 2)
            }

            Section(settings.t("荧光笔与标注交互", "Highlighter & Behavior")) {
                HStack {
                    Text(settings.t("荧光笔背景浓度", "Highlighter Opacity"))
                    Slider(value: $settings.highlightOpacity, in: 0.35...1.0, step: 0.05)
                    Text("\(Int((settings.highlightOpacity * 100).rounded()))%")
                        .font(.system(size: 11.5, design: .monospaced))
                        .frame(width: 42, alignment: .trailing)
                }

                Toggle(settings.t("每次标注后自动直接回写原文件", "Auto-save annotations directly back to PDF"), isOn: $settings.autoSaveAnnotations)

                Text(settings.t(
                    "快捷键：划词后按 1–\(settings.annotationPalette.count) 对应色板高亮 · H 高亮 · U 下划线 · S 删除线 · N 高亮并记笔记 · ⇧⌘H 连续标注模式",
                    "Shortcuts: Select text then press 1–\(settings.annotationPalette.count) for palette highlight · H Highlight · U Underline · S Strikeout · N Note · ⇧⌘H Continuous Mode"
                ))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            hexDraft = settings.defaultAnnotationColor.hex
        }
        .onChange(of: settings.defaultAnnotationColorID) { _, _ in
            hexDraft = settings.defaultAnnotationColor.hex
        }
    }

    private func applyHexDraft() {
        if let norm = AnnotationColor.normalizedHex(hexDraft) {
            settings.updatePaletteColor(id: settings.defaultAnnotationColor.id, hex: norm)
            hexDraft = norm
        } else {
            hexDraft = settings.defaultAnnotationColor.hex
        }
    }
}
