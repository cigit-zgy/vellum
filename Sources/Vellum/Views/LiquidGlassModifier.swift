import SwiftUI

/// Applies genuine macOS 26+ Apple Liquid Glass when enabled and available,
/// with a refined frosted-material fallback for Classic mode or macOS 14–15.
public struct VellumGlassModifier<S: InsettableShape>: ViewModifier {
    @ObservedObject private var settings = AppSettings.shared
    let shape: S
    let interactive: Bool

    public func body(content: Content) -> some View {
        switch settings.glassStyle {
        case .liquidRegular:
            if #available(macOS 26.0, *) {
                content
                    .glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
            } else {
                classicFallback(content)
            }
        case .liquidClear:
            if #available(macOS 26.0, *) {
                content
                    .glassEffect(interactive ? .clear.interactive() : .clear, in: shape)
            } else {
                classicFallback(content)
            }
        case .classicMaterial:
            classicFallback(content)
        }
    }

    @ViewBuilder
    private func classicFallback(_ content: Content) -> some View {
        content
            .background(.ultraThinMaterial, in: shape)
            .overlay(shape.strokeBorder(.white.opacity(0.18), lineWidth: 0.7))
            .shadow(color: .black.opacity(0.22), radius: 14, y: 6)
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

/// Groups neighboring Liquid Glass controls in a native macOS 26+ GlassEffectContainer.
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
