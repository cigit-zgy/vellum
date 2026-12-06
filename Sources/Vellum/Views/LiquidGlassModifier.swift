import AppKit
import SwiftUI

/// 1:1 native macOS Apple Preview color & surface tokens adapting cleanly to Light and Dark modes.
public enum VellumPalette {
    public static func accent(_ scheme: ColorScheme) -> Color {
        Color.accentColor
    }

    public static func sidebarBackground(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(nsColor: .windowBackgroundColor).opacity(0.65)
            : Color(nsColor: .controlBackgroundColor)
    }

    /// Exact Apple Preview PDF canvas backdrop (#323232 dark / #E5E5E5 light).
    public static func canvasBackground(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.196, green: 0.196, blue: 0.196)
            : Color(red: 0.898, green: 0.898, blue: 0.898)
    }

    public static func controlSurface(_ scheme: ColorScheme) -> Color {
        Color(nsColor: .controlBackgroundColor)
    }

    public static func hairlineBorder(_ scheme: ColorScheme) -> Color {
        Color(nsColor: .separatorColor)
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
        if colorScheme == .dark {
            return Color(red: 0.175, green: 0.175, blue: 0.178).opacity(tintOpacity)
        } else {
            return Color(red: 0.975, green: 0.975, blue: 0.980).opacity(tintOpacity)
        }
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
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.34 : 0.14), radius: 12, y: 4)
            } else {
                frostedFallback(content)
            }
        } else {
            content
                .background(adaptiveSurfaceColor, in: shape)
                .overlay(shape.strokeBorder(VellumPalette.hairlineBorder(colorScheme), lineWidth: 0.7))
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.34 : 0.13), radius: 10, y: 4)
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
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.36 : 0.15), radius: 12, y: 4)
    }
}

public extension View {
    func vellumGlass<S: InsettableShape>(in shape: S, interactive: Bool = false) -> some View {
        modifier(VellumGlassModifier(shape: shape, interactive: interactive))
    }

    func vellumGlassCapsule(interactive: Bool = false) -> some View {
        modifier(VellumGlassModifier(shape: Capsule(), interactive: interactive))
    }

    func vellumGlassRounded(_ radius: CGFloat = 5, interactive: Bool = false) -> some View {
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
