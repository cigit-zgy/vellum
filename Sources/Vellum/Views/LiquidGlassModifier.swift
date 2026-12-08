import AppKit
import SwiftUI

/// Design tokens: Apple Preview layout with Claude's warm palette.
/// Warm neutrals instead of cool grays, a single terracotta accent, soft continuous corners.
public enum VellumPalette {
    // MARK: Accent (Claude terracotta)

    /// AppKit accent: #D97757 light / #E08A6E dark.
    public static let nsAccent = NSColor(name: "VellumAccent") { appearance in
        isDark(appearance)
            ? NSColor(srgbRed: 0.878, green: 0.541, blue: 0.431, alpha: 1)
            : NSColor(srgbRed: 0.851, green: 0.467, blue: 0.341, alpha: 1)
    }

    public static let accentColor = Color(nsColor: nsAccent)

    public static func accent(_ scheme: ColorScheme) -> Color {
        accentColor
    }

    // MARK: Surfaces

    /// PDF canvas behind pages: warm paper gray #E9E7E0 light / warm charcoal #262624 dark.
    public static let nsCanvas = NSColor(name: "VellumCanvas") { appearance in
        isDark(appearance)
            ? NSColor(srgbRed: 0.149, green: 0.149, blue: 0.141, alpha: 1)
            : NSColor(srgbRed: 0.914, green: 0.906, blue: 0.878, alpha: 1)
    }

    public static func canvasBackground(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.149, green: 0.149, blue: 0.141)
            : Color(red: 0.914, green: 0.906, blue: 0.878)
    }

    public static func sidebarBackground(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.165, green: 0.161, blue: 0.153).opacity(0.72)
            : Color(red: 0.961, green: 0.953, blue: 0.929).opacity(0.72)
    }

    /// Floating panels and popovers: ivory #FAF9F5 light / #30302E dark.
    public static func floatingSurface(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.188, green: 0.188, blue: 0.180)
            : Color(red: 0.980, green: 0.976, blue: 0.961)
    }

    public static func nsFloatingSurface(isDark: Bool, alpha: CGFloat) -> NSColor {
        isDark
            ? NSColor(srgbRed: 0.188, green: 0.188, blue: 0.180, alpha: alpha)
            : NSColor(srgbRed: 0.980, green: 0.976, blue: 0.961, alpha: alpha)
    }

    public static func controlSurface(_ scheme: ColorScheme) -> Color {
        Color(nsColor: .controlBackgroundColor)
    }

    public static func hairlineBorder(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.10) : Color(red: 0.24, green: 0.20, blue: 0.14).opacity(0.13)
    }

    /// Selected-row / selected-tab fill in warm neutral.
    public static func selectionFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.11) : Color(red: 0.24, green: 0.20, blue: 0.14).opacity(0.085)
    }

    // MARK: Shape

    public enum Radius {
        public static let small: CGFloat = 6
        public static let medium: CGFloat = 10
        public static let large: CGFloat = 14
    }

    private static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.darkAqua, .vibrantDark, .aqua, .vibrantLight]).map { $0 == .darkAqua || $0 == .vibrantDark } ?? false
    }
}

/// Configurable native macOS Liquid Glass / Frosted Glass surface modifier:
/// - Toggleable on/off in Preferences (`enableLiquidGlass`)
/// - Continuous tint/frost intensity slider (`glassTintOpacity`: 15% macOS Clear Glass -> 95% frosted mask)
public struct VellumGlassModifier<S: InsettableShape>: ViewModifier {
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.colorScheme) private var colorScheme
    let shape: S
    let interactive: Bool

    private var tintOpacity: Double {
        if !settings.enableLiquidGlass {
            return 0.96
        }
        return max(0.10, min(0.95, settings.glassTintOpacity))
    }

    private var adaptiveSurfaceColor: Color {
        VellumPalette.floatingSurface(colorScheme).opacity(tintOpacity)
    }

    public func body(content: Content) -> some View {
        if settings.enableLiquidGlass {
            if #available(macOS 26.0, *) {
                let glassBase: Glass = settings.glassTintOpacity < 0.45
                    ? (interactive ? .clear.interactive() : .clear)
                    : (interactive ? .regular.interactive() : .regular)
                content
                    .background {
                        ZStack {
                            if settings.glassTintOpacity > 0.35 {
                                shape.fill(.regularMaterial)
                            }
                            shape.fill(adaptiveSurfaceColor)
                        }
                    }
                    .overlay(shape.strokeBorder(VellumPalette.hairlineBorder(colorScheme), lineWidth: 0.6))
                    .glassEffect(glassBase, in: shape)
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.32 : 0.10), radius: 14, y: 5)
            } else {
                frostedFallback(content)
            }
        } else {
            content
                .background(adaptiveSurfaceColor, in: shape)
                .overlay(shape.strokeBorder(VellumPalette.hairlineBorder(colorScheme), lineWidth: 0.7))
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.32 : 0.10), radius: 14, y: 5)
        }
    }

    @ViewBuilder
    private func frostedFallback(_ content: Content) -> some View {
        content
            .background {
                ZStack {
                    shape.fill(.regularMaterial)
                    shape.fill(adaptiveSurfaceColor)
                }
            }
            .overlay(shape.strokeBorder(VellumPalette.hairlineBorder(colorScheme), lineWidth: 0.7))
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.32 : 0.10), radius: 14, y: 5)
    }
}

public extension View {
    func vellumGlass<S: InsettableShape>(in shape: S, interactive: Bool = false) -> some View {
        modifier(VellumGlassModifier(shape: shape, interactive: interactive))
    }

    func vellumGlassCapsule(interactive: Bool = false) -> some View {
        modifier(VellumGlassModifier(shape: Capsule(), interactive: interactive))
    }

    func vellumGlassRounded(_ radius: CGFloat = VellumPalette.Radius.medium, interactive: Bool = false) -> some View {
        modifier(VellumGlassModifier(shape: RoundedRectangle(cornerRadius: radius, style: .continuous), interactive: interactive))
    }
}

public struct VellumGlassGroup<Content: View>: View {
    @ObservedObject private var settings = AppSettings.shared
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    public init(spacing: CGFloat = 10, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    public var body: some View {
        if settings.enableLiquidGlass, #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}
