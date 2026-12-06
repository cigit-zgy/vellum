import SwiftUI

/// T3 Code (Claude × Dracula) inspired surface & accent palette, adapting cleanly to Light and Dark modes.
public enum VellumPalette {
    public static func accent(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.851, green: 0.467, blue: 0.341) // #D97757 Claude terracotta
            : Color(red: 0.761, green: 0.380, blue: 0.247) // #C2613F deeper terracotta for light mode
    }

    public static func sidebarBackground(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.122, green: 0.118, blue: 0.114) // #1F1E1D
            : Color(red: 0.961, green: 0.957, blue: 0.945) // warm light sidebar
    }

    public static func canvasBackground(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.149, green: 0.149, blue: 0.141) // #262624
            : Color(red: 0.984, green: 0.980, blue: 0.973) // warm ivory canvas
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

/// High-legibility frosted glass modifier:
/// Combines real macOS Gaussian blur (`.regularMaterial`) with a ~90% opaque T3 Code Claude-inspired adaptive veil
/// so floating bubbles, search bars, and full-screen pills remain razor-sharp and effortlessly readable
/// over dense academic PDF text, while preserving subtle Liquid Glass specular rim aesthetics.
public struct VellumGlassModifier<S: InsettableShape>: ViewModifier {
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.colorScheme) private var colorScheme
    let shape: S
    let interactive: Bool

    private var veilOpacity: Double {
        switch settings.glassStyle {
        case .liquidRegular: return 0.90
        case .liquidClear: return 0.78
        case .classicMaterial: return 0.92
        }
    }

    private var adaptiveVeilColor: Color {
        if colorScheme == .dark {
            // T3 Code Claude raised surface (#2E2E2C) at ~90% opacity over Gaussian blur
            return Color(red: 0.180, green: 0.180, blue: 0.173).opacity(veilOpacity)
        } else {
            return Color(red: 0.978, green: 0.975, blue: 0.967).opacity(veilOpacity)
        }
    }

    private var rimHighlightColor: Color {
        VellumPalette.hairlineBorder(colorScheme)
    }

    public func body(content: Content) -> some View {
        let blurredBase = content
            .background {
                ZStack {
                    shape.fill(.regularMaterial)
                    shape.fill(adaptiveVeilColor)
                }
            }
            .overlay(
                shape.strokeBorder(rimHighlightColor, lineWidth: 0.8)
            )
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.44 : 0.18), radius: 14, y: 5)

        switch settings.glassStyle {
        case .liquidRegular, .liquidClear:
            if #available(macOS 26.0, *) {
                blurredBase
                    .glassEffect(
                        (interactive ? Glass.clear.interactive() : Glass.clear),
                        in: shape
                    )
            } else {
                blurredBase
            }
        case .classicMaterial:
            blurredBase
        }
    }
}

public extension View {
    func vellumGlass<S: InsettableShape>(in shape: S, interactive: Bool = false) -> some View {
        modifier(VellumGlassModifier(shape: shape, interactive: interactive))
    }

    func vellumGlassCapsule(interactive: Bool = false) -> some View {
        modifier(VellumGlassModifier(shape: Capsule(), interactive: interactive))
    }

    func vellumGlassRounded(_ radius: CGFloat = 14, interactive: Bool = false) -> some View {
        modifier(VellumGlassModifier(shape: RoundedRectangle(cornerRadius: radius, style: .continuous), interactive: interactive))
    }
}

public struct VellumGlassGroup<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    public init(spacing: CGFloat = 10, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    public var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}
