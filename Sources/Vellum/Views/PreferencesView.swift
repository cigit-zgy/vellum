import SwiftUI
import VellumCore

/// Native macOS Settings / Preferences window (`⌘,`) with single-language ZH/EN consistency and live Liquid Glass preview.
public struct PreferencesView: View {
    @ObservedObject private var settings = AppSettings.shared

    public init() {}

    public var body: some View {
        TabView {
            generalTab
                .tabItem { Label(settings.t("通用", "General"), systemImage: "gearshape") }
            annotationsTab
                .tabItem { Label(settings.t("标注", "Annotations"), systemImage: "highlighter") }
        }
        .padding(18)
        .frame(width: 560, height: 540)
    }

    private var generalTab: some View {
        Form {
            Section(settings.t("界面语言", "Language")) {
                Picker(settings.t("显示语言", "Interface Language"), selection: $settings.language) {
                    ForEach(AppLanguage.allCases) { Text($0.label(english: settings.isEnglish)).tag($0) }
                }
                .pickerStyle(.segmented)

                if settings.needsRelaunchForSystemMenus {
                    HStack {
                        Text(settings.t("重启应用可让顶部系统菜单与右键菜单完全同步该语言", "Relaunch to sync macOS system menus to this language"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(settings.t("立即重启", "Relaunch Now")) { settings.relaunchApplication() }
                            .controlSize(.small)
                    }
                }
            }

            Section(settings.t("阅读默认值", "Reading Defaults")) {
                Picker(settings.t("默认版式", "Default Layout"), selection: $settings.defaultLayout) {
                    ForEach(DisplayLayoutMode.allCases) { Label($0.label(english: settings.isEnglish), systemImage: $0.iconName).tag($0) }
                }
                Picker(settings.t("默认缩放", "Default Zoom"), selection: $settings.defaultZoomPreset) {
                    ForEach(DefaultZoomPreset.allCases) { Text($0.label(english: settings.isEnglish)).tag($0) }
                }
                Toggle(settings.t("记住每篇文档的阅读页码与缩放位置", "Remember last reading page & zoom per document"), isOn: $settings.rememberPosition)
                Toggle(settings.t("记住窗口尺寸与位置", "Remember window size & position"), isOn: $settings.rememberWindowSize)
            }

            Section(settings.t("应用界面主题（默认跟随系统）", "App Theme (Default: Follow System)")) {
                Picker(settings.t("白天 / 黑夜模式", "Light / Dark Mode"), selection: $settings.appTheme) {
                    ForEach(AppThemeMode.allCases) { Text($0.label(english: settings.isEnglish)).tag($0) }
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
                            Text(settings.t("清透", "Clear")).font(.system(size: 11)).foregroundStyle(.secondary)
                            Slider(value: $settings.glassTintOpacity, in: LiquidGlassMetrics.minOpacity...LiquidGlassMetrics.maxOpacity, step: 0.05)
                            Text(settings.t("高遮罩", "Tinted")).font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }

                    ZStack {
                        Text(settings.t("正文背景示例文字 12345 对比度测试", "Sample background text 12345 legibility check"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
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
                    ForEach(FullScreenBackgroundStyle.allCases) { Text($0.label(english: settings.isEnglish)).tag($0) }
                }
                Toggle(settings.t("显示底部操作提示胶囊", "Show bottom status pill"), isOn: $settings.showStatusToast)
            }

            Section(settings.t("护眼纸张外观", "Eye-Care Paper Mode")) {
                Picker(settings.t("默认纸张外观", "Default Paper Mode"), selection: $settings.defaultAppearance) {
                    ForEach(ReadingAppearance.allCases) { Label($0.label(english: settings.isEnglish), systemImage: $0.iconName).tag($0) }
                }
                .pickerStyle(.segmented)

                percentSliderRow(settings.t("暖羊皮纸色温强度", "Warm Vellum Tint"), value: $settings.warmthIntensity, range: 0.3...1.3, step: 0.05)
                percentSliderRow(settings.t("深色护眼对比度", "Smart Dark Contrast"), value: $settings.darkContrast, range: 0.75...1.05, step: 0.02)
            }

            HStack {
                Spacer()
                Button(settings.t("恢复默认设置", "Reset to Defaults")) { settings.resetToDefaults() }
            }
            .padding(.top, 4)
        }
        .formStyle(.grouped)
    }

    private var glassLevelLabel: String {
        let pct = Int((settings.glassTintOpacity * 100).rounded())
        if settings.glassTintOpacity < 0.35 { return settings.t("清透 \(pct)%", "Clear \(pct)%") }
        if settings.glassTintOpacity < 0.70 { return settings.t("均衡 \(pct)%", "Balanced \(pct)%") }
        return settings.t("高遮罩 \(pct)%", "Frosted \(pct)%")
    }

    private var annotationsTab: some View {
        let _ = settings.annotationPaletteVersion
        return Form {
            Section(settings.t("荧光笔标注配色与自定义", "Highlighter Palette & Custom Colors")) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(settings.t("默认标注颜色（点击圆点设为默认，右侧色块可自定义）", "Default Color (Click dot to select, use picker to customize)"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(settings.t("恢复默认配色", "Reset Colors")) { settings.resetAnnotationColors() }
                            .controlSize(.small)
                    }

                    ForEach(AnnotationColor.allCases) { swatch in
                        let isDefault = settings.defaultAnnotationColor == swatch
                        HStack(spacing: 12) {
                            Button { settings.defaultAnnotationColor = swatch } label: {
                                HStack(spacing: 8) {
                                    Circle()
                                        .fill(swatch.swiftUIColor)
                                        .frame(width: 22, height: 22)
                                        .overlay(
                                            Circle().strokeBorder(
                                                isDefault ? Color.primary : Color.primary.opacity(0.25),
                                                lineWidth: isDefault ? 2.2 : 0.8
                                            )
                                        )
                                    Text(swatch.label(english: settings.isEnglish))
                                        .font(.system(size: 12.5, weight: isDefault ? .semibold : .regular))
                                }
                            }
                            .buttonStyle(.plain)
                            Spacer()
                            Text("#\(swatch.hexString)")
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                            ColorPicker(
                                "",
                                selection: Binding(
                                    get: { swatch.swiftUIColor },
                                    set: { settings.setCustomColor($0, for: swatch) }
                                ),
                                supportsOpacity: false
                            )
                            .labelsHidden()
                        }
                    }
                }

                percentSliderRow(settings.t("荧光笔背景浓度", "Highlighter Opacity"), value: $settings.highlightOpacity, range: 0.30...0.88, step: 0.03)
                Toggle(settings.t("每次标注后自动直接回写原文件", "Auto-save annotations directly back to PDF"), isOn: $settings.autoSaveAnnotations)
            }
        }
        .formStyle(.grouped)
    }

    private func percentSliderRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double) -> some View {
        HStack {
            Text(title)
            Slider(value: value, in: range, step: step)
            Text("\(Int((value.wrappedValue * 100).rounded()))%")
                .font(.system(size: 11.5, design: .monospaced))
                .frame(width: 42, alignment: .trailing)
        }
    }
}
