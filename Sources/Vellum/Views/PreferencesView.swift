import SwiftUI

/// Native macOS Settings / Preferences window (Cmd+,) with live bilingual switching
/// and controls for Eye-Care Appearance, Liquid Glass, Annotations, Reload/SyncTeX, and Reading Defaults.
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
                    Label(settings.t("热重载与 SyncTeX", "Reload & SyncTeX"), systemImage: "arrow.triangle.2.circlepath")
                }
        }
        .padding(18)
        .frame(width: 540, height: 420)
    }

    private var generalTab: some View {
        Form {
            Section(settings.t("语言 / Language", "Language")) {
                Picker(settings.t("界面语言", "Interface Language"), selection: $settings.language) {
                    ForEach(AppLanguage.allCases) { lang in
                        Text(lang.label(english: settings.isEnglish)).tag(lang)
                    }
                }
                .pickerStyle(.segmented)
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

                Toggle(settings.t("记住每篇 PDF 的阅读页码与缩放位置", "Remember last reading page & zoom per PDF"), isOn: $settings.rememberPosition)
                Toggle(settings.t("记住窗口尺寸与位置", "Remember window size & position"), isOn: $settings.rememberWindowSize)
            }

            HStack {
                Spacer()
                Button(settings.t("恢复默认设置", "Reset to Defaults")) {
                    settings.resetToDefaults()
                }
            }
            .padding(.top, 6)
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

            Section(settings.t("5K 护眼纸张外观", "5K Eye-Care Paper Mode")) {
                Picker(settings.t("默认阅读外观", "Default Appearance"), selection: $settings.defaultAppearance) {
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

            Section(settings.t("Liquid Glass 液态玻璃与全屏", "Liquid Glass & Full Screen")) {
                Picker(settings.t("玻璃材质风格", "Glass Material Style"), selection: $settings.glassStyle) {
                    ForEach(GlassVisualStyle.allCases) { style in
                        Text(style.label(english: settings.isEnglish)).tag(style)
                    }
                }

                Picker(settings.t("完全全屏画布背景", "Pure Full Screen Backdrop"), selection: $settings.fullScreenBackground) {
                    ForEach(FullScreenBackgroundStyle.allCases) { bg in
                        Text(bg.label(english: settings.isEnglish)).tag(bg)
                    }
                }

                Toggle(settings.t("显示底部液态玻璃状态提示胶囊", "Show bottom Liquid Glass status pill"), isOn: $settings.showStatusToast)
            }
        }
        .formStyle(.grouped)
    }

    private var annotationsTab: some View {
        Form {
            Section(settings.t("PDF Expert 风格标注", "PDF Expert Annotations")) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(settings.t("默认标注颜色（5K 护眼 6 色）", "Default Annotation Color (5K Soft 6-Color Palette)"))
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
                                                settings.defaultAnnotationColor == swatch ? Color.primary : Color.black.opacity(0.18),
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
                    Text(settings.t("背景高亮透明度", "Highlight Opacity"))
                    Slider(value: $settings.highlightOpacity, in: 0.25...0.85, step: 0.03)
                    Text("\(Int((settings.highlightOpacity * 100).rounded()))%")
                        .font(.system(size: 11.5, design: .monospaced))
                        .frame(width: 42, alignment: .trailing)
                }

                Toggle(settings.t("每次标注后自动直接回写原 PDF 文件", "Auto-save annotations directly back to PDF"), isOn: $settings.autoSaveAnnotations)
            }
        }
        .formStyle(.grouped)
    }

    private var reloadSyncTeXTab: some View {
        Form {
            Section(settings.t("无缝热重载（LaTeX / Typst / Pandoc）", "Seamless Hot Reload (LaTeX / Typst / Pandoc)")) {
                Toggle(settings.t("文件更新时自动无感刷新并保持原位置", "Auto-reload on disk change while preserving position"), isOn: $settings.autoHotReload)

                HStack {
                    Text(settings.t("防抖延迟", "Debounce Delay"))
                    Slider(value: $settings.hotReloadDebounce, in: 0.15...1.0, step: 0.05)
                    Text(String(format: "%.2fs", settings.hotReloadDebounce))
                        .font(.system(size: 11.5, design: .monospaced))
                        .frame(width: 46, alignment: .trailing)
                }
            }

            Section(settings.t("SyncTeX 反向跳转（⌘⇧ + 单击）", "SyncTeX Inverse Search (⌘⇧ + Click)")) {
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
