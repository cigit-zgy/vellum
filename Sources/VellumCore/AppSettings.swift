import AppKit
import Combine
import Foundation
import PDFKit
import SwiftUI

// MARK: - Single Source of Truth: Hot Reload & SyncTeX Policy

public enum HotReloadPolicy {
    public static let autoReload: Bool = true
    public static let debounceSeconds: TimeInterval = 0.15
    public static let editor: SyncTeXEditorChoice = .auto
}

// MARK: - Reader & App Preference Enums

public enum AppLanguage: String, CaseIterable, Identifiable, Codable, Sendable {
    case system, zhHans, en
    public var id: String { rawValue }

    public func label(english: Bool) -> String {
        switch self {
        case .system: return english ? "Follow System" : "跟随系统"
        case .zhHans: return "简体中文"
        case .en:     return "English"
        }
    }

    public var isEnglishEffective: Bool {
        switch self {
        case .en:     return true
        case .zhHans: return false
        case .system: return !(Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") ?? false)
        }
    }

    public var locale: Locale {
        switch self {
        case .system: return .autoupdatingCurrent
        case .zhHans: return Locale(identifier: "zh-Hans")
        case .en:     return Locale(identifier: "en")
        }
    }
}

public enum AppThemeMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case system, light, dark
    public var id: String { rawValue }

    public func label(english: Bool) -> String {
        switch self {
        case .system: return english ? "Follow System" : "跟随系统"
        case .light:  return english ? "Light" : "白天模式"
        case .dark:   return english ? "Dark" : "黑夜模式"
        }
    }

    public var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light:  return .light
        case .dark:   return .dark
        }
    }

    public var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light:  return NSAppearance(named: .aqua)
        case .dark:   return NSAppearance(named: .darkAqua)
        }
    }
}

public enum FullScreenBackgroundStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case pureInk, warmCharcoal, matchAppearance
    public var id: String { rawValue }

    public func label(english: Bool) -> String {
        switch self {
        case .pureInk:         return english ? "Deep Ink" : "深邃墨黑"
        case .warmCharcoal:    return english ? "Warm Charcoal" : "暖炭灰"
        case .matchAppearance: return english ? "Match Paper Mode" : "跟随纸张外观"
        }
    }
}

public enum SyncTeXEditorChoice: String, CaseIterable, Identifiable, Codable, Sendable {
    case auto, cursor, vscode, zed, system
    public var id: String { rawValue }

    public func label(english: Bool) -> String {
        switch self {
        case .auto:   return english ? "Auto Detect" : "自动检测"
        case .cursor: return "Cursor"
        case .vscode: return "VS Code"
        case .zed:    return "Zed"
        case .system: return english ? "System Default" : "系统默认"
        }
    }
}

public enum DefaultZoomPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case fitWidth, p100, p125, p150
    public var id: String { rawValue }

    public func label(english: Bool) -> String {
        switch self {
        case .fitWidth: return english ? "Fit Width" : "适应宽度"
        case .p100:     return "100%"
        case .p125:     return "125%"
        case .p150:     return "150%"
        }
    }

    public var scaleFactor: CGFloat? {
        switch self {
        case .fitWidth: return nil
        case .p100:     return 1.0
        case .p125:     return 1.25
        case .p150:     return 1.50
        }
    }
}

public enum ReadingAppearance: String, CaseIterable, Identifiable, Sendable {
    case original = "原色"
    case vellum = "暖羊皮纸"
    case dark = "深色护眼"

    public var id: String { rawValue }

    public func label(english: Bool) -> String {
        switch self {
        case .original: return english ? "Original" : "原色"
        case .vellum:   return english ? "Warm Vellum" : "暖羊皮纸"
        case .dark:     return english ? "Smart Dark" : "深色护眼"
        }
    }

    public var iconName: String {
        switch self {
        case .original: return "sun.max"
        case .vellum:   return "doc.richtext"
        case .dark:     return "moon.stars"
        }
    }
}

public enum DisplayLayoutMode: String, CaseIterable, Identifiable, Sendable {
    case continuous = "连续滚动"
    case singlePage = "单页"
    case twoUp = "双页对照"

    public var id: String { rawValue }

    public func label(english: Bool) -> String {
        switch self {
        case .continuous: return english ? "Continuous" : "连续滚动"
        case .singlePage: return english ? "Single Page" : "单页"
        case .twoUp:      return english ? "Two-Page" : "双页对照"
        }
    }

    public var pdfDisplayMode: PDFDisplayMode {
        switch self {
        case .continuous: return .singlePageContinuous
        case .singlePage: return .singlePage
        case .twoUp:      return .twoUpContinuous
        }
    }

    public var iconName: String {
        switch self {
        case .continuous: return "scroll"
        case .singlePage: return "doc"
        case .twoUp:      return "book.pages"
        }
    }

    public static func from(raw: Int) -> DisplayLayoutMode {
        switch PDFDisplayMode(rawValue: raw) {
        case .singlePage:           return .singlePage
        case .twoUp, .twoUpContinuous: return .twoUp
        default:                    return .continuous
        }
    }
}

public enum SidebarTab: String, CaseIterable, Identifiable, Sendable {
    case thumbnails, outline, annotations, bookmarks
    public var id: String { rawValue }

    public func label(english: Bool) -> String {
        switch self {
        case .thumbnails:  return english ? "Thumbnails" : "缩略图"
        case .outline:     return english ? "Table of Contents" : "目录"
        case .annotations: return english ? "Highlights and Notes" : "高亮标记和备注"
        case .bookmarks:   return english ? "Bookmarks" : "书签"
        }
    }
}

// MARK: - Dynamic Customizable Annotation Palette

/// Customizable PDF Expert-style highlighter swatch.
/// Default order: #73FDFF (Cyan), #FFFC79 (Yellow), #04E472 (Green), #FF8AD8 (Pink).
public struct AnnotationColor: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public var hex: String
    public var nameZh: String?
    public var nameEn: String?

    public init(id: String = UUID().uuidString, hex: String, nameZh: String? = nil, nameEn: String? = nil) {
        self.id = id
        self.hex = Self.normalizedHex(hex) ?? "#73FDFF"
        self.nameZh = nameZh
        self.nameEn = nameEn
    }

    public static let defaultPalette: [AnnotationColor] = [
        AnnotationColor(id: "default-cyan",   hex: "#73FDFF", nameZh: "亮青", nameEn: "Cyan"),
        AnnotationColor(id: "default-yellow", hex: "#FFFC79", nameZh: "亮黄", nameEn: "Yellow"),
        AnnotationColor(id: "default-green",  hex: "#04E472", nameZh: "亮绿", nameEn: "Green"),
        AnnotationColor(id: "default-pink",   hex: "#FF8AD8", nameZh: "亮粉", nameEn: "Pink")
    ]

    public static var defaultFirst: AnnotationColor { defaultPalette[0] }
    public var hexString: String { hex }

    public func label(english: Bool) -> String {
        if english, let en = nameEn, !en.isEmpty { return en }
        if !english, let zh = nameZh, !zh.isEmpty { return zh }
        return hex
    }

    public var rgb: (r: CGFloat, g: CGFloat, b: CGFloat) {
        Self.parseRGB(from: hex) ?? (0x73 / 255.0, 0xFD / 255.0, 0xFF / 255.0)
    }

    public var swiftUIColor: Color {
        let c = rgb
        return Color(red: c.r, green: c.g, blue: c.b)
    }

    public func nsColor(alpha: CGFloat = 1.0) -> NSColor {
        let c = rgb
        return NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: alpha)
    }

    public static func normalizedHex(_ raw: String) -> String? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if cleaned.hasPrefix("#") { cleaned.removeFirst() }
        if cleaned.count == 3 { cleaned = cleaned.map { "\($0)\($0)" }.joined() }
        guard cleaned.count == 6,
              cleaned.unicodeScalars.allSatisfy({
                  (48...57).contains($0.value) || (65...70).contains($0.value)
              }),
              UInt32(cleaned, radix: 16) != nil else { return nil }
        return "#\(cleaned)"
    }

    public static func parseRGB(from raw: String) -> (r: CGFloat, g: CGFloat, b: CGFloat)? {
        guard let norm = normalizedHex(raw),
              let value = UInt32(norm.dropFirst(), radix: 16) else { return nil }
        return (
            CGFloat((value >> 16) & 0xFF) / 255.0,
            CGFloat((value >> 8) & 0xFF) / 255.0,
            CGFloat(value & 0xFF) / 255.0
        )
    }

    public static func hex(from nsColor: NSColor) -> String {
        let srgb = nsColor.usingColorSpace(.sRGB) ?? nsColor
        let r = max(0, min(255, Int((srgb.redComponent * 255.0).rounded())))
        let g = max(0, min(255, Int((srgb.greenComponent * 255.0).rounded())))
        let b = max(0, min(255, Int((srgb.blueComponent * 255.0).rounded())))
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    public static func from(nsColor: NSColor, id: String? = nil) -> AnnotationColor {
        let h = hex(from: nsColor)
        return AnnotationColor(id: id ?? "custom-\(h)", hex: h)
    }

    public static func match(
        _ color: NSColor?,
        in palette: [AnnotationColor] = defaultPalette,
        preserveExactIfUnmatched: Bool = true
    ) -> AnnotationColor {
        let candidates = palette.isEmpty ? defaultPalette : palette
        guard let srgb = color?.usingColorSpace(.sRGB) else { return candidates[0] }
        let (r, g, b) = (srgb.redComponent, srgb.greenComponent, srgb.blueComponent)
        var best = candidates[0]
        var bestDist = CGFloat.greatestFiniteMagnitude
        for candidate in candidates {
            let c = candidate.rgb
            let dist = (r - c.r) * (r - c.r) + (g - c.g) * (g - c.g) + (b - c.b) * (b - c.b)
            if dist < bestDist { bestDist = dist; best = candidate }
        }
        if !preserveExactIfUnmatched || bestDist <= (0.085 * 0.085) { return best }
        return from(nsColor: srgb)
    }

    public func matchesVisually(_ other: AnnotationColor, tolerance: CGFloat = 0.085) -> Bool {
        if id == other.id || hex == other.hex { return true }
        let (a, b) = (rgb, other.rgb)
        return (a.r - b.r) * (a.r - b.r) + (a.g - b.g) * (a.g - b.g) + (a.b - b.b) * (a.b - b.b) <= tolerance * tolerance
    }
}

// MARK: - AppSettings (SSOT with Injectable UserDefaults for Hermetic Testing)

@MainActor
public final class AppSettings: ObservableObject {
    public static let shared = AppSettings()
    public static let maxPaletteSize = 8

    private let defaults: UserDefaults

    @Published public var language: AppLanguage {
        didSet {
            defaults.set(language.rawValue, forKey: "vellum.language")
            syncAppleLanguages()
            if language != oldValue { needsRelaunchForSystemMenus = true }
        }
    }
    @Published public var needsRelaunchForSystemMenus: Bool = false
    public var isResettingDefaults: Bool = false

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

    /// Invariant: `1 <= annotationPalette.count <= maxPaletteSize`, and `defaultAnnotationColorID` always exists in it.
    @Published public var annotationPalette: [AnnotationColor] {
        didSet {
            if annotationPalette.isEmpty {
                annotationPalette = AnnotationColor.defaultPalette
                return
            }
            if annotationPalette.count > Self.maxPaletteSize {
                annotationPalette = Array(annotationPalette.prefix(Self.maxPaletteSize))
                return
            }
            if let data = try? JSONEncoder().encode(annotationPalette) {
                defaults.set(data, forKey: "vellum.annotationPaletteV1")
            }
            if !annotationPalette.contains(where: { $0.id == defaultAnnotationColorID }) {
                defaultAnnotationColorID = annotationPalette[0].id
            }
        }
    }
    @Published public var defaultAnnotationColorID: String {
        didSet { defaults.set(defaultAnnotationColorID, forKey: "vellum.defaultAnnotationColorIDV1") }
    }
    public var defaultAnnotationColor: AnnotationColor {
        get {
            annotationPalette.first(where: { $0.id == defaultAnnotationColorID })
                ?? annotationPalette.first
                ?? AnnotationColor.defaultFirst
        }
        set {
            if let existing = annotationPalette.first(where: { $0.id == newValue.id || $0.hex == newValue.hex }) {
                defaultAnnotationColorID = existing.id
            } else if annotationPalette.count < Self.maxPaletteSize {
                annotationPalette.append(newValue)
                defaultAnnotationColorID = newValue.id
            } else if let idx = annotationPalette.firstIndex(where: { $0.id == defaultAnnotationColorID }) {
                annotationPalette[idx].hex = newValue.hex
                annotationPalette[idx].nameZh = nil
                annotationPalette[idx].nameEn = nil
            }
        }
    }
    @Published public var highlightOpacity: Double {
        didSet { defaults.set(highlightOpacity, forKey: "vellum.highlightOpacityV3") }
    }
    @Published public var autoSaveAnnotations: Bool {
        didSet { defaults.set(autoSaveAnnotations, forKey: "vellum.autoSaveAnnotations") }
    }

    // Hot Reload & SyncTeX — sourced directly from HotReloadPolicy SSOT.
    public var autoHotReload: Bool { HotReloadPolicy.autoReload }
    public var hotReloadDebounce: Double { HotReloadPolicy.debounceSeconds }
    public var syncTeXEditor: SyncTeXEditorChoice { HotReloadPolicy.editor }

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

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.language = AppLanguage(rawValue: defaults.string(forKey: "vellum.language") ?? "") ?? .system
        self.appTheme = AppThemeMode(rawValue: defaults.string(forKey: "vellum.appTheme") ?? "") ?? .system
        self.defaultAppearance = ReadingAppearance(rawValue: defaults.string(forKey: "vellum.appearance") ?? "") ?? .original
        self.warmthIntensity = (defaults.object(forKey: "vellum.warmthIntensity") as? Double) ?? 1.0
        self.darkContrast = (defaults.object(forKey: "vellum.darkContrast") as? Double) ?? 0.88
        self.enableLiquidGlass = (defaults.object(forKey: "vellum.enableLiquidGlass") as? Bool) ?? true
        self.glassTintOpacity = (defaults.object(forKey: "vellum.glassTintOpacity") as? Double) ?? 0.82
        self.showStatusToast = (defaults.object(forKey: "vellum.showStatusToast") as? Bool) ?? true
        self.fullScreenBackground = FullScreenBackgroundStyle(rawValue: defaults.string(forKey: "vellum.fullScreenBackground") ?? "") ?? .pureInk

        let loadedPalette: [AnnotationColor]
        if let data = defaults.data(forKey: "vellum.annotationPaletteV1"),
           let decoded = try? JSONDecoder().decode([AnnotationColor].self, from: data),
           !decoded.isEmpty {
            loadedPalette = Array(decoded.prefix(Self.maxPaletteSize))
        } else {
            loadedPalette = AnnotationColor.defaultPalette
        }
        self.annotationPalette = loadedPalette
        let savedID = defaults.string(forKey: "vellum.defaultAnnotationColorIDV1")
        self.defaultAnnotationColorID = (savedID != nil && loadedPalette.contains { $0.id == savedID })
            ? savedID! : loadedPalette[0].id

        self.highlightOpacity = (defaults.object(forKey: "vellum.highlightOpacityV3") as? Double) ?? 0.85
        self.autoSaveAnnotations = (defaults.object(forKey: "vellum.autoSaveAnnotations") as? Bool) ?? true
        self.defaultLayout = DisplayLayoutMode(rawValue: defaults.string(forKey: "vellum.defaultLayout") ?? "") ?? .continuous
        self.defaultZoomPreset = DefaultZoomPreset(rawValue: defaults.string(forKey: "vellum.defaultZoomPreset") ?? "") ?? .fitWidth
        self.rememberPosition = (defaults.object(forKey: "vellum.rememberPosition") as? Bool) ?? true
        self.rememberWindowSize = (defaults.object(forKey: "vellum.rememberWindowSize") as? Bool) ?? true

        if defaults === UserDefaults.standard { syncAppleLanguages() }
    }

    public func updatePaletteColor(id: String, hex: String) {
        guard let norm = AnnotationColor.normalizedHex(hex),
              let idx = annotationPalette.firstIndex(where: { $0.id == id }),
              annotationPalette[idx].hex != norm else { return }
        annotationPalette[idx].hex = norm
        let preset = AnnotationColor.defaultPalette.first { $0.hex == norm }
        annotationPalette[idx].nameZh = preset?.nameZh
        annotationPalette[idx].nameEn = preset?.nameEn
    }

    @discardableResult
    public func addPaletteColor(hex: String = "#FFB366") -> AnnotationColor? {
        guard annotationPalette.count < Self.maxPaletteSize,
              let norm = AnnotationColor.normalizedHex(hex) else { return nil }
        let preset = AnnotationColor.defaultPalette.first { $0.hex == norm }
        let added = AnnotationColor(id: UUID().uuidString, hex: norm, nameZh: preset?.nameZh, nameEn: preset?.nameEn)
        annotationPalette.append(added)
        defaultAnnotationColorID = added.id
        return added
    }

    public func removePaletteColor(id: String) {
        guard annotationPalette.count > 1,
              let idx = annotationPalette.firstIndex(where: { $0.id == id }) else { return }
        annotationPalette.remove(at: idx)
        if defaultAnnotationColorID == id {
            defaultAnnotationColorID = annotationPalette[min(idx, annotationPalette.count - 1)].id
        }
    }

    public func movePaletteColor(id: String, by offset: Int) {
        guard let idx = annotationPalette.firstIndex(where: { $0.id == id }) else { return }
        let target = idx + offset
        guard target >= 0, target < annotationPalette.count else { return }
        let item = annotationPalette.remove(at: idx)
        annotationPalette.insert(item, at: target)
    }

    public func restoreDefaultAnnotationPalette() {
        annotationPalette = AnnotationColor.defaultPalette
        defaultAnnotationColorID = AnnotationColor.defaultFirst.id
    }

    public func syncAppleLanguages() {
        switch language {
        case .system: defaults.removeObject(forKey: "AppleLanguages")
        case .zhHans: defaults.set(["zh-Hans"], forKey: "AppleLanguages")
        case .en:     defaults.set(["en"], forKey: "AppleLanguages")
        }
    }

    public func relaunchApplication() {
        syncAppleLanguages()
        defaults.synchronize()
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { app, error in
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
        restoreDefaultAnnotationPalette()
        highlightOpacity = 0.85
        autoSaveAnnotations = true
        defaultLayout = .continuous
        defaultZoomPreset = .fitWidth
        rememberPosition = true
        rememberWindowSize = true
    }
}
