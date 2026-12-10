import AppKit
import Foundation
import SwiftUI

public enum AppThemeMode: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    public var id: String { rawValue }

    public func label(english: Bool) -> String {
        switch self {
        case .system: return english ? "Follow System" : "跟随系统"
        case .light: return english ? "Light" : "白天模式"
        case .dark: return english ? "Dark" : "黑夜模式"
        }
    }

    public var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    public var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

public enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case zhHans
    case en

    public var id: String { rawValue }

    public func label(english: Bool) -> String {
        switch self {
        case .system: return english ? "Follow System" : "跟随系统"
        case .zhHans: return english ? "Chinese (Simplified)" : "简体中文"
        case .en: return english ? "English" : "英文"
        }
    }

    public var isEnglishEffective: Bool {
        switch self {
        case .en: return true
        case .zhHans: return false
        case .system:
            let preferred = Locale.preferredLanguages.first?.lowercased() ?? "zh"
            return !preferred.hasPrefix("zh")
        }
    }

    public var locale: Locale {
        switch self {
        case .system: return Locale.autoupdatingCurrent
        case .zhHans: return Locale(identifier: "zh-Hans")
        case .en: return Locale(identifier: "en")
        }
    }
}

public enum FullScreenBackgroundStyle: String, CaseIterable, Identifiable {
    case pureInk
    case warmCharcoal
    case matchAppearance

    public var id: String { rawValue }

    public func label(english: Bool) -> String {
        switch self {
        case .pureInk: return english ? "Pure Obsidian" : "纯黑沉浸"
        case .warmCharcoal: return english ? "Warm Charcoal" : "暖炭护眼"
        case .matchAppearance: return english ? "Match Paper Mode" : "跟随纸张外观"
        }
    }
}

public enum SyncTeXEditorChoice: String, CaseIterable, Identifiable {
    case auto
    case cursor
    case vscode
    case zed
    case system

    public var id: String { rawValue }

    public func label(english: Bool) -> String {
        switch self {
        case .auto: return english ? "Auto Detect" : "自动检测"
        case .cursor: return "Cursor"
        case .vscode: return "VS Code"
        case .zed: return "Zed"
        case .system: return english ? "System Default" : "系统默认编辑器"
        }
    }
}

public enum DefaultZoomPreset: String, CaseIterable, Identifiable {
    case fitWidth
    case p100
    case p125
    case p150

    public var id: String { rawValue }

    public func label(english: Bool) -> String {
        switch self {
        case .fitWidth: return english ? "Fit Window" : "适应窗口"
        case .p100: return "100%"
        case .p125: return "125%"
        case .p150: return "150%"
        }
    }

    public var scaleFactor: CGFloat? {
        switch self {
        case .fitWidth: return nil
        case .p100: return 1.0
        case .p125: return 1.25
        case .p150: return 1.50
        }
    }
}

/// Rich dark-series 6-color highlighter palette inspired by Claude × Dracula & Dracula At Night themes.
public enum AnnotationColor: String, CaseIterable, Identifiable, Codable, Sendable {
    case amberGold
    case terracotta
    case emerald
    case midnightCyan
    case draculaViolet
    case crimsonRose

    public var id: String { rawValue }

    public func label(english: Bool) -> String {
        switch self {
        case .amberGold: return english ? "Dark Amber" : "暗金"
        case .terracotta: return english ? "Terracotta" : "陶土"
        case .emerald: return english ? "Deep Emerald" : "翠绿"
        case .midnightCyan: return english ? "Midnight Cyan" : "深青"
        case .draculaViolet: return english ? "Deep Violet" : "暗紫"
        case .crimsonRose: return english ? "Crimson Rose" : "绯红"
        }
    }

    public var rgb: (r: CGFloat, g: CGFloat, b: CGFloat) {
        switch self {
        case .amberGold:     return (0.851, 0.576, 0.149) // #D99326
        case .terracotta:    return (0.851, 0.467, 0.341) // #D97757
        case .emerald:       return (0.184, 0.659, 0.400) // #2FA866
        case .midnightCyan:  return (0.184, 0.557, 0.722) // #2F8EB8
        case .draculaViolet: return (0.541, 0.361, 0.847) // #8A5CD8
        case .crimsonRose:   return (0.839, 0.306, 0.420) // #D64E6B
        }
    }

    public var swiftUIColor: Color {
        let c = rgb
        return Color(red: c.r, green: c.g, blue: c.b)
    }

    public func nsColor(alpha: CGFloat = 1.0) -> NSColor {
        let c = rgb
        return NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: alpha)
    }

    public static func nearest(to color: NSColor?) -> AnnotationColor {
        guard let srgb = color?.usingColorSpace(.sRGB) else { return .amberGold }
        let r = srgb.redComponent
        let g = srgb.greenComponent
        let b = srgb.blueComponent
        var best: AnnotationColor = .amberGold
        var bestDist = CGFloat.greatestFiniteMagnitude
        for candidate in AnnotationColor.allCases {
            let c = candidate.rgb
            let dr = r - c.r
            let dg = g - c.g
            let db = b - c.b
            let dist = dr * dr + dg * dg + db * db
            if dist < bestDist {
                bestDist = dist
                best = candidate
            }
        }
        return best
    }
}

@MainActor
public final class AppSettings: ObservableObject {
    public static let shared = AppSettings()

    private let defaults = UserDefaults.standard

    // Language & Theme
    @Published public var language: AppLanguage {
        didSet {
            defaults.set(language.rawValue, forKey: "vellum.language")
            syncAppleLanguages()
            if language != oldValue {
                needsRelaunchForSystemMenus = true
            }
        }
    }
    @Published public var needsRelaunchForSystemMenus: Bool = false
    public var isResettingDefaults: Bool = false

    @Published public var appTheme: AppThemeMode {
        didSet {
            defaults.set(appTheme.rawValue, forKey: "vellum.appTheme")
            applyAppTheme()
        }
    }

    // Appearance & Liquid Glass (explicit toggle + macOS-style opacity/frost slider)
    @Published public var defaultAppearance: ReadingAppearance {
        didSet { defaults.set(defaultAppearance.rawValue, forKey: "vellum.appearance") }
    }
    @Published public var warmthIntensity: Double {
        didSet { defaults.set(warmthIntensity, forKey: "vellum.warmthIntensity") }
    }
    @Published public var darkContrast: Double {
        didSet { defaults.set(darkContrast, forKey: "vellum.darkContrast") }
    }
    @Published public var enableLiquidGlass: Bool {
        didSet { defaults.set(enableLiquidGlass, forKey: "vellum.enableLiquidGlass") }
    }
    /// Controls frosted tint opacity over Liquid Glass (0.15 = pure macOS clear glass ... 0.92 = high-contrast frosted mask).
    @Published public var glassTintOpacity: Double {
        didSet { defaults.set(glassTintOpacity, forKey: "vellum.glassTintOpacity") }
    }
    @Published public var showStatusToast: Bool {
        didSet { defaults.set(showStatusToast, forKey: "vellum.showStatusToast") }
    }
    @Published public var fullScreenBackground: FullScreenBackgroundStyle {
        didSet { defaults.set(fullScreenBackground.rawValue, forKey: "vellum.fullScreenBackground") }
    }

    // Annotations
    @Published public var defaultAnnotationColor: AnnotationColor {
        didSet { defaults.set(defaultAnnotationColor.rawValue, forKey: "vellum.defaultAnnotationColorV2") }
    }
    @Published public var highlightOpacity: Double {
        didSet { defaults.set(highlightOpacity, forKey: "vellum.highlightOpacityV2") }
    }
    @Published public var autoSaveAnnotations: Bool {
        didSet { defaults.set(autoSaveAnnotations, forKey: "vellum.autoSaveAnnotations") }
    }

    // Hot Reload & SyncTeX
    @Published public var autoHotReload: Bool {
        didSet { defaults.set(autoHotReload, forKey: "vellum.autoHotReload") }
    }
    @Published public var hotReloadDebounce: Double {
        didSet { defaults.set(hotReloadDebounce, forKey: "vellum.hotReloadDebounce") }
    }
    @Published public var syncTeXEditor: SyncTeXEditorChoice {
        didSet { defaults.set(syncTeXEditor.rawValue, forKey: "vellum.syncTeXEditor") }
    }

    // Reading Defaults
    @Published public var defaultLayout: DisplayLayoutMode {
        didSet { defaults.set(defaultLayout.rawValue, forKey: "vellum.defaultLayout") }
    }
    @Published public var defaultZoomPreset: DefaultZoomPreset {
        didSet { defaults.set(defaultZoomPreset.rawValue, forKey: "vellum.defaultZoomPreset") }
    }
    @Published public var rememberPosition: Bool {
        didSet { defaults.set(rememberPosition, forKey: "vellum.rememberPosition") }
    }
    @Published public var rememberWindowSize: Bool {
        didSet { defaults.set(rememberWindowSize, forKey: "vellum.rememberWindowSize") }
    }

    public var isEnglish: Bool { language.isEnglishEffective }
    public var effectiveLocale: Locale { language.locale }

    public func t(_ zh: String, _ en: String) -> String {
        isEnglish ? en : zh
    }

    private init() {
        self.language = AppLanguage(rawValue: defaults.string(forKey: "vellum.language") ?? "") ?? .system
        self.appTheme = AppThemeMode(rawValue: defaults.string(forKey: "vellum.appTheme") ?? "") ?? .system
        self.defaultAppearance = ReadingAppearance(rawValue: defaults.string(forKey: "vellum.appearance") ?? "") ?? .original
        let savedWarmth = defaults.object(forKey: "vellum.warmthIntensity") as? Double
        self.warmthIntensity = savedWarmth ?? 1.0
        let savedContrast = defaults.object(forKey: "vellum.darkContrast") as? Double
        self.darkContrast = savedContrast ?? 0.88
        self.enableLiquidGlass = (defaults.object(forKey: "vellum.enableLiquidGlass") as? Bool) ?? true
        let savedGlassOpacity = defaults.object(forKey: "vellum.glassTintOpacity") as? Double
        self.glassTintOpacity = savedGlassOpacity ?? 0.82
        self.showStatusToast = (defaults.object(forKey: "vellum.showStatusToast") as? Bool) ?? true
        self.fullScreenBackground = FullScreenBackgroundStyle(rawValue: defaults.string(forKey: "vellum.fullScreenBackground") ?? "") ?? .pureInk

        self.defaultAnnotationColor = AnnotationColor(rawValue: defaults.string(forKey: "vellum.defaultAnnotationColorV2") ?? "") ?? .amberGold
        let savedOpacity = defaults.object(forKey: "vellum.highlightOpacityV2") as? Double
        self.highlightOpacity = savedOpacity ?? 0.50
        self.autoSaveAnnotations = (defaults.object(forKey: "vellum.autoSaveAnnotations") as? Bool) ?? true

        self.autoHotReload = (defaults.object(forKey: "vellum.autoHotReload") as? Bool) ?? true
        let savedDebounce = defaults.object(forKey: "vellum.hotReloadDebounce") as? Double
        self.hotReloadDebounce = savedDebounce ?? 0.25
        self.syncTeXEditor = SyncTeXEditorChoice(rawValue: defaults.string(forKey: "vellum.syncTeXEditor") ?? "") ?? .auto

        self.defaultLayout = DisplayLayoutMode(rawValue: defaults.string(forKey: "vellum.defaultLayout") ?? "") ?? .continuous
        self.defaultZoomPreset = DefaultZoomPreset(rawValue: defaults.string(forKey: "vellum.defaultZoomPreset") ?? "") ?? .fitWidth
        self.rememberPosition = (defaults.object(forKey: "vellum.rememberPosition") as? Bool) ?? true
        self.rememberWindowSize = (defaults.object(forKey: "vellum.rememberWindowSize") as? Bool) ?? true

        syncAppleLanguages()
    }

    public func syncAppleLanguages() {
        switch language {
        case .system:
            defaults.removeObject(forKey: "AppleLanguages")
        case .zhHans:
            defaults.set(["zh-Hans"], forKey: "AppleLanguages")
        case .en:
            defaults.set(["en"], forKey: "AppleLanguages")
        }
    }

    public func relaunchApplication() {
        syncAppleLanguages()
        defaults.synchronize()
        let bundleURL = Bundle.main.bundleURL
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: bundleURL, configuration: config) { app, error in
            DispatchQueue.main.async {
                guard app != nil, error == nil else { return }
                NSApp.terminate(nil)
            }
        }
    }

    public func applyAppTheme() {
        NSApp?.appearance = appTheme.nsAppearance
    }

    public func resetToDefaults() {
        isResettingDefaults = true
        defer { isResettingDefaults = false }
        language = .system
        appTheme = .system
        warmthIntensity = 1.0
        darkContrast = 0.88
        defaultAppearance = .original
        enableLiquidGlass = true
        glassTintOpacity = 0.82
        showStatusToast = true
        fullScreenBackground = .pureInk
        defaultAnnotationColor = .amberGold
        highlightOpacity = 0.50
        autoSaveAnnotations = true
        autoHotReload = true
        hotReloadDebounce = 0.25
        syncTeXEditor = .auto
        defaultLayout = .continuous
        defaultZoomPreset = .fitWidth
        rememberPosition = true
        rememberWindowSize = true
    }
}
