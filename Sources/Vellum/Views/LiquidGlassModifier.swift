import SwiftUI

/// T3 Code (Claude × Dracula) inspired surface & accent palette, adapting cleanly to Light and Dark modes.
public enum VellumPalette {
    public static func accent(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.851, green: 0.467, blue: 0.341) // #D97757
            : Color(red: 0.761, green: 0.380, blue: 0.247) // #C2613F
    }

    public static func sidebarBackground(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.122, green: 0.118, blue: 0.114) // #1F1E1D
            : Color(red: 0.961, green: 0.957, blue: 0.945)
    }

    public static func canvasBackground(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.149, green: 0.149, blue: 0.141) // #262624
            : Color(red: 0.984, green: 0.980, blue: 0.973)
    }

    public static func controlSurface(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.188, green: 0.188, blue: 0.180) // #30302E
            : Color(red: 0.925, green: 0.918, blue: 0.902)
    }

    public static func hairlineBorder(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.227, green: 0.224, blue: 0.208) // #3A3935
            : Color.black.opacity(0.09)
    }
}

/// Configurable Liquid Glass / Frosted Glass surface modifier:
/// - Toggleable on/off in Preferences (`enableLiquidGlass`)
/// - Continuous tint/frost intensity slider (`glassTintOpacity`: 15% macOS Clear Glass -> 95% dense frosted mask)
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
            return Color(red: 0.180, green: 0.180, blue: 0.173).opacity(tintOpacity)
        } else {
            return Color(red: 0.978, green: 0.975, blue: 0.967).opacity(tintOpacity)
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
                    .overlay(shape.strokeBorder(VellumPalette.hairlineBorder(colorScheme), lineWidth: 0.7))
                    .glassEffect(glassBase, in: shape)
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.36 : 0.15), radius: 12, y: 4)
            } else {
                frostedFallback(content)
            }
        } else {
            // Liquid Glass OFF: clean opaque Claude/macOS panel with hairline border
            content
                .background(adaptiveSurfaceColor, in: shape)
                .overlay(shape.strokeBorder(VellumPalette.hairlineBorder(colorScheme), lineWidth: 0.8))
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.38 : 0.14), radius: 10, y: 4)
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
            .overlay(shape.strokeBorder(VellumPalette.hairlineBorder(colorScheme), lineWidth: 0.8))
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.40 : 0.16), radius: 12, y: 4)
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
