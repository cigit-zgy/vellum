import AppKit
import Foundation
import SwiftUI
import VellumCore

public enum AppThemeMode: String, CaseIterable, Identifiable, Sendable {
    case system, light, dark
    public var id: String { rawValue }

    private static let specs: [Self: (zh: String, en: String, scheme: ColorScheme?, appearanceRaw: String?)] = [
        .system: ("跟随系统", "Follow System", nil, nil),
        .light: ("白天模式", "Light", .light, NSAppearance.Name.aqua.rawValue),
        .dark: ("黑夜模式", "Dark", .dark, NSAppearance.Name.darkAqua.rawValue),
    ]
    public func label(english: Bool) -> String { english ? Self.specs[self]!.en : Self.specs[self]!.zh }
    public var colorScheme: ColorScheme? { Self.specs[self]!.scheme }
    public var nsAppearance: NSAppearance? { Self.specs[self]!.appearanceRaw.flatMap { NSAppearance(named: NSAppearance.Name($0)) } }
}

public enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case system, zhHans, en
    public var id: String { rawValue }

    private static let labels: [Self: (zh: String, en: String)] = [
        .system: ("跟随系统", "Follow System"),
        .zhHans: ("简体中文", "Chinese (Simplified)"),
        .en: ("英文", "English"),
    ]
    public func label(english: Bool) -> String { english ? Self.labels[self]!.en : Self.labels[self]!.zh }

    public var isEnglishEffective: Bool {
        switch self {
        case .en: return true
        case .zhHans: return false
        case .system: return !(Locale.preferredLanguages.first?.lowercased() ?? "zh").hasPrefix("zh")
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

public enum FullScreenBackgroundStyle: String, CaseIterable, Identifiable, Sendable {
    case pureInk, warmCharcoal, matchAppearance
    public var id: String { rawValue }

    private static let labels: [Self: (zh: String, en: String)] = [
        .pureInk: ("纯黑沉浸", "Pure Obsidian"),
        .warmCharcoal: ("暖炭护眼", "Warm Charcoal"),
        .matchAppearance: ("跟随纸张外观", "Match Paper Mode"),
    ]
    public func label(english: Bool) -> String { english ? Self.labels[self]!.en : Self.labels[self]!.zh }
}

public enum SyncTeXEditorChoice: String, CaseIterable, Identifiable, Sendable {
    case auto, cursor, vscode, zed, system
    public var id: String { rawValue }

    private static let labels: [Self: (zh: String, en: String)] = [
        .auto: ("自动检测", "Auto Detect"),
        .cursor: ("Cursor", "Cursor"),
        .vscode: ("VS Code", "VS Code"),
        .zed: ("Zed", "Zed"),
        .system: ("系统默认编辑器", "System Default"),
    ]
    public func label(english: Bool) -> String { english ? Self.labels[self]!.en : Self.labels[self]!.zh }
}

public enum DefaultZoomPreset: String, CaseIterable, Identifiable, Sendable {
    case fitWidth, p100, p125, p150
    public var id: String { rawValue }

    private static let specs: [Self: (zh: String, en: String, scale: CGFloat?)] = [
        .fitWidth: ("适应窗口", "Fit Window", nil),
        .p100: ("100%", "100%", 1.0),
        .p125: ("125%", "125%", 1.25),
        .p150: ("150%", "150%", 1.50),
    ]
    public func label(english: Bool) -> String { english ? Self.specs[self]!.en : Self.specs[self]!.zh }
    public var scaleFactor: CGFloat? { Self.specs[self]!.scale }
}

/// 4-color highlighter palette backed directly by `VellumCore.AnnotationPaletteSlot` & `AnnotationPaletteCodec` (SSOT).
public enum AnnotationColor: String, CaseIterable, Identifiable, Codable, Sendable {
    case cyan, yellow, green, pink
    public var id: String { rawValue }

    private static let labels: [Self: (zh: String, en: String)] = [
        .cyan: ("冰青", "Cyan"), .yellow: ("亮黄", "Yellow"), .green: ("翠绿", "Green"), .pink: ("粉红", "Pink")
    ]
    private var slot: AnnotationPaletteSlot { AnnotationPaletteSlot(rawValue: rawValue)! }
    fileprivate var customDefaultsKey: String { "vellum.annotationColorHex.\(rawValue)" }

    public func label(english: Bool) -> String { english ? Self.labels[self]!.en : Self.labels[self]!.zh }
    public var defaultHex: String { slot.defaultHex }

    public var hexString: String {
        if let saved = UserDefaults.standard.string(forKey: customDefaultsKey),
           let parsed = AnnotationPaletteCodec.parseHex(saved) {
            return AnnotationPaletteCodec.formatHex(parsed)
        }
        return defaultHex
    }

    public var rgb: (r: CGFloat, g: CGFloat, b: CGFloat) {
        let t = AnnotationPaletteCodec.parseHex(hexString) ?? slot.defaultRGB
        return (CGFloat(t.r), CGFloat(t.g), CGFloat(t.b))
    }

    public static func parseHex(_ hex: String) -> (r: CGFloat, g: CGFloat, b: CGFloat)? {
        AnnotationPaletteCodec.parseHex(hex).map { (CGFloat($0.r), CGFloat($0.g), CGFloat($0.b)) }
    }

    public static func hexFromNSColor(_ color: NSColor) -> String? {
        guard let srgb = color.usingColorSpace(.sRGB) else { return nil }
        return AnnotationPaletteCodec.formatHex(RGBTuple(r: Double(srgb.redComponent), g: Double(srgb.greenComponent), b: Double(srgb.blueComponent)))
    }

    public var swiftUIColor: Color { let c = rgb; return Color(red: c.r, green: c.g, blue: c.b) }
    public func nsColor(alpha: CGFloat = 1.0) -> NSColor { let c = rgb; return NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: alpha) }

    public static func nearest(to color: NSColor?) -> AnnotationColor {
        guard let srgb = color?.usingColorSpace(.sRGB) else { return .cyan }
        let (r, g, b) = (srgb.redComponent, srgb.greenComponent, srgb.blueComponent)
        return allCases.min { lhs, rhs in
            let lc = lhs.rgb, rc = rhs.rgb
            let dl = (r - lc.r) * (r - lc.r) + (g - lc.g) * (g - lc.g) + (b - lc.b) * (b - lc.b)
            let dr = (r - rc.r) * (r - rc.r) + (g - rc.g) * (g - rc.g) + (b - rc.b) * (b - rc.b)
            return dl < dr
        } ?? .cyan
    }
}

@MainActor
public final class AppSettings: ObservableObject {
    public static let shared = AppSettings()

    private enum DefaultsSpec {
        static let language: AppLanguage = .system
        static let appTheme: AppThemeMode = .system
        static let appearance: ReadingAppearance = .original
        static let warmthIntensity: Double = 1.0
        static let darkContrast: Double = 0.88
        static let enableLiquidGlass: Bool = true
        static let glassTintOpacity: Double = 0.82
        static let showStatusToast: Bool = true
        static let fullScreenBackground: FullScreenBackgroundStyle = .pureInk
        static let annotationColor: AnnotationColor = .cyan
        static let highlightOpacity: Double = 0.50
        static let autoSaveAnnotations: Bool = true
        static let defaultLayout: DisplayLayoutMode = .continuous
        static let defaultZoomPreset: DefaultZoomPreset = .fitWidth
        static let rememberPosition: Bool = true
        static let rememberWindowSize: Bool = false
    }

    private let defaults = UserDefaults.standard
    @Published public var needsRelaunchForSystemMenus: Bool = false
    public var isResettingDefaults: Bool = false
    @Published public var annotationPaletteVersion: Int = 0

    public let autoHotReload: Bool = true
    public let hotReloadDebounce: Double = 0.15
    public let syncTeXEditor: SyncTeXEditorChoice = .auto

    @Published public var language: AppLanguage {
        didSet {
            defaults.set(language.rawValue, forKey: "vellum.language")
            syncAppleLanguages()
            if language != oldValue { needsRelaunchForSystemMenus = true }
        }
    }
    @Published public var appTheme: AppThemeMode {
        didSet { defaults.set(appTheme.rawValue, forKey: "vellum.appTheme"); applyAppTheme() }
    }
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
    @Published public var glassTintOpacity: Double {
        didSet { defaults.set(glassTintOpacity, forKey: "vellum.glassTintOpacity") }
    }
    @Published public var showStatusToast: Bool {
        didSet { defaults.set(showStatusToast, forKey: "vellum.showStatusToast") }
    }
    @Published public var fullScreenBackground: FullScreenBackgroundStyle {
        didSet { defaults.set(fullScreenBackground.rawValue, forKey: "vellum.fullScreenBackground") }
    }
    @Published public var defaultAnnotationColor: AnnotationColor {
        didSet { defaults.set(defaultAnnotationColor.rawValue, forKey: "vellum.defaultAnnotationColorV3") }
    }
    @Published public var highlightOpacity: Double {
        didSet { defaults.set(highlightOpacity, forKey: "vellum.highlightOpacityV2") }
    }
    @Published public var autoSaveAnnotations: Bool {
        didSet { defaults.set(autoSaveAnnotations, forKey: "vellum.autoSaveAnnotations") }
    }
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
    public func t(_ zh: String, _ en: String) -> String { isEnglish ? en : zh }

    public func setCustomColor(_ color: Color, for swatch: AnnotationColor) {
        guard let hex = AnnotationColor.hexFromNSColor(NSColor(color)) else { return }
        defaults.set(hex, forKey: swatch.customDefaultsKey)
        annotationPaletteVersion += 1
    }

    public func resetAnnotationColors() {
        for swatch in AnnotationColor.allCases { defaults.removeObject(forKey: swatch.customDefaultsKey) }
        annotationPaletteVersion += 1
    }

    private init() {
        let ud = UserDefaults.standard
        func rawEnum<T: RawRepresentable>(_ key: String, _ fallback: T) -> T where T.RawValue == String {
            guard let raw = ud.string(forKey: key), let parsed = T(rawValue: raw) else { return fallback }
            return parsed
        }
        language = rawEnum("vellum.language", DefaultsSpec.language)
        appTheme = rawEnum("vellum.appTheme", DefaultsSpec.appTheme)
        defaultAppearance = rawEnum("vellum.appearance", DefaultsSpec.appearance)
        warmthIntensity = (ud.object(forKey: "vellum.warmthIntensity") as? Double) ?? DefaultsSpec.warmthIntensity
        darkContrast = (ud.object(forKey: "vellum.darkContrast") as? Double) ?? DefaultsSpec.darkContrast
        enableLiquidGlass = (ud.object(forKey: "vellum.enableLiquidGlass") as? Bool) ?? DefaultsSpec.enableLiquidGlass
        glassTintOpacity = (ud.object(forKey: "vellum.glassTintOpacity") as? Double) ?? DefaultsSpec.glassTintOpacity
        showStatusToast = (ud.object(forKey: "vellum.showStatusToast") as? Bool) ?? DefaultsSpec.showStatusToast
        fullScreenBackground = rawEnum("vellum.fullScreenBackground", DefaultsSpec.fullScreenBackground)
        defaultAnnotationColor = rawEnum("vellum.defaultAnnotationColorV3", DefaultsSpec.annotationColor)
        highlightOpacity = (ud.object(forKey: "vellum.highlightOpacityV2") as? Double) ?? DefaultsSpec.highlightOpacity
        autoSaveAnnotations = (ud.object(forKey: "vellum.autoSaveAnnotations") as? Bool) ?? DefaultsSpec.autoSaveAnnotations
        defaultLayout = rawEnum("vellum.defaultLayout", DefaultsSpec.defaultLayout)
        defaultZoomPreset = rawEnum("vellum.defaultZoomPreset", DefaultsSpec.defaultZoomPreset)
        rememberPosition = (ud.object(forKey: "vellum.rememberPosition") as? Bool) ?? DefaultsSpec.rememberPosition
        rememberWindowSize = (ud.object(forKey: "vellum.rememberWindowSize") as? Bool) ?? DefaultsSpec.rememberWindowSize

        ud.set(true, forKey: "vellum.autoHotReload")
        ud.set(0.15, forKey: "vellum.hotReloadDebounce")
        syncAppleLanguages()
    }

    public func syncAppleLanguages() {
        switch language {
        case .system: defaults.removeObject(forKey: "AppleLanguages")
        case .zhHans: defaults.set(["zh-Hans"], forKey: "AppleLanguages")
        case .en: defaults.set(["en"], forKey: "AppleLanguages")
        }
    }

    public func relaunchApplication() {
        syncAppleLanguages()
        defaults.synchronize()
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { app, error in
            DispatchQueue.main.async {
                if app != nil, error == nil { NSApp.terminate(nil) }
            }
        }
    }

    public func applyAppTheme() { NSApp?.appearance = appTheme.nsAppearance }

    public func resetToDefaults() {
        isResettingDefaults = true
        defer { isResettingDefaults = false }
        language = DefaultsSpec.language
        appTheme = DefaultsSpec.appTheme
        warmthIntensity = DefaultsSpec.warmthIntensity
        darkContrast = DefaultsSpec.darkContrast
        defaultAppearance = DefaultsSpec.appearance
        enableLiquidGlass = DefaultsSpec.enableLiquidGlass
        glassTintOpacity = DefaultsSpec.glassTintOpacity
        showStatusToast = DefaultsSpec.showStatusToast
        fullScreenBackground = DefaultsSpec.fullScreenBackground
        defaultAnnotationColor = DefaultsSpec.annotationColor
        resetAnnotationColors()
        highlightOpacity = DefaultsSpec.highlightOpacity
        autoSaveAnnotations = DefaultsSpec.autoSaveAnnotations
        defaultLayout = DefaultsSpec.defaultLayout
        defaultZoomPreset = DefaultsSpec.defaultZoomPreset
        rememberPosition = DefaultsSpec.rememberPosition
        rememberWindowSize = DefaultsSpec.rememberWindowSize
    }
}
