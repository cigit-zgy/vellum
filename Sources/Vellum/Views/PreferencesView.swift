import SwiftUI

/// Native macOS Settings / Preferences window (Cmd+,) with strict single-language ZH / EN consistency,
/// Liquid Glass toggle + macOS-style intensity slider with live preview.
public struct PreferencesView: View {
    @ObservedObject private var settings = AppSettings.shared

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

            reloadSyncTeXTab
                .tabItem {
                    Label(settings.t("热重载与跳转", "Reload & Sync"), systemImage: "arrow.triangle.2.circlepath")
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
        Form {
            Section(settings.t("荧光笔标注配色与浓度", "Highlighter Palette & Opacity")) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(settings.t("默认标注颜色（暗色系 6 色）", "Default Annotation Color (Dark 6-Color Palette)"))
                        .font(.system(size: 12.5))
                    HStack(spacing: 12) {
                        ForEach(AnnotationColor.allCases) { swatch in
                            Button {
                                settings.defaultAnnotationColor = swatch
                            } label: {
                                VStack(spacing: 4) {
                                    Circle()
                                        .fill(swatch.swiftUIColor)
                                        .frame(width: 24, height: 24)
                                        .overlay(
                                            Circle().strokeBorder(
                                                settings.defaultAnnotationColor == swatch ? Color.primary : Color.primary.opacity(0.22),
                                                lineWidth: settings.defaultAnnotationColor == swatch ? 2.2 : 0.8
                                            )
                                        )
                                    Text(swatch.label(english: settings.isEnglish))
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                HStack {
                    Text(settings.t("荧光笔背景浓度", "Highlighter Opacity"))
                    Slider(value: $settings.highlightOpacity, in: 0.30...0.88, step: 0.03)
                    Text("\(Int((settings.highlightOpacity * 100).rounded()))%")
                        .font(.system(size: 11.5, design: .monospaced))
                        .frame(width: 42, alignment: .trailing)
                }

                Toggle(settings.t("每次标注后自动直接回写原文件", "Auto-save annotations directly back to PDF"), isOn: $settings.autoSaveAnnotations)
            }
        }
        .formStyle(.grouped)
    }

    private var reloadSyncTeXTab: some View {
        Form {
            Section(settings.t("重编译无缝热重载", "Seamless Hot Reload")) {
                Toggle(settings.t("文件更新时自动无感刷新并保持原位置", "Auto-reload on disk change while preserving position"), isOn: $settings.autoHotReload)

                HStack {
                    Text(settings.t("防抖延迟", "Debounce Delay"))
                    Slider(value: $settings.hotReloadDebounce, in: 0.15...1.0, step: 0.05)
                    Text(String(format: "%.2f %@", settings.hotReloadDebounce, settings.t("秒", "s")))
                        .font(.system(size: 11.5, design: .monospaced))
                        .frame(width: 52, alignment: .trailing)
                }
            }

            Section(settings.t("源码反向跳转（⌘⇧ + 单击）", "Source Inverse Jump (⌘⇧ + Click)")) {
                Picker(settings.t("目标编辑器", "Target Editor"), selection: $settings.syncTeXEditor) {
                    ForEach(SyncTeXEditorChoice.allCases) { choice in
                        Text(choice.label(english: settings.isEnglish)).tag(choice)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}
