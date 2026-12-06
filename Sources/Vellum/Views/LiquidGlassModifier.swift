import SwiftUI

/// High-legibility frosted glass modifier:
/// Combines real macOS Gaussian blur (`.regularMaterial`) with a ~90% opaque Claude-inspired adaptive veil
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
            // Claude warm charcoal (#242321) at ~90% opacity over Gaussian blur
            return Color(red: 0.141, green: 0.137, blue: 0.129).opacity(veilOpacity)
        } else {
            return Color(red: 0.975, green: 0.972, blue: 0.965).opacity(veilOpacity)
        }
    }

    private var rimHighlightColor: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.16)
            : Color.black.opacity(0.11)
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
