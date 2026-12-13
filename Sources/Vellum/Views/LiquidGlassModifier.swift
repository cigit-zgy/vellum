import AppKit
import SwiftUI
import VellumCore

/// Design tokens that resolve straight to macOS system colours, the same semantics Preview uses.
public enum VellumPalette {
    public static let nsAccent = NSColor.controlAccentColor
    public static let accentColor = Color(nsColor: nsAccent)

    /// Text drawn on top of the accent: white on dark themes, black on light ones such as yellow.
    public static let nsOnAccent = NSColor(name: "VellumOnAccent") { appearance in
        var rgb = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .white.usingColorSpace(.sRGB)!
        appearance.performAsCurrentDrawingAppearance {
            rgb = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? rgb
        }
        func linear(_ c: CGFloat) -> CGFloat { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let luminance = 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
        return luminance > 0.4 ? NSColor.black : NSColor.white
    }

    public static let onAccentColor = Color(nsColor: nsOnAccent)
    public static let nsCanvas = NSColor.windowBackgroundColor
    public static let nsEmphasizedSelection = NSColor.selectedContentBackgroundColor
    public static let emphasizedSelection = Color(nsColor: nsEmphasizedSelection)

    public static func canvasBackground(_ scheme: ColorScheme) -> Color { Color(nsColor: nsCanvas) }
    public static func floatingSurface(_ scheme: ColorScheme) -> Color { Color(nsColor: .windowBackgroundColor) }
    public static func hairlineBorder(_ scheme: ColorScheme) -> Color { Color(nsColor: .separatorColor) }
    public static func selectionFill(_ scheme: ColorScheme) -> Color { Color(nsColor: .unemphasizedSelectedContentBackgroundColor) }

    public static func layerColor(_ color: NSColor, isDark: Bool) -> CGColor {
        guard let appearance = NSAppearance(named: isDark ? .darkAqua : .aqua) else { return color.cgColor }
        var resolved = color.cgColor
        appearance.performAsCurrentDrawingAppearance { resolved = color.cgColor }
        return resolved
    }

    public static func floatingSurfaceLayerColor(isDark: Bool, alpha: CGFloat) -> CGColor {
        layerColor(NSColor.windowBackgroundColor.withAlphaComponent(alpha), isDark: isDark)
    }

    public enum Radius {
        public static let small: CGFloat = 6
        public static let medium: CGFloat = 10
        public static let large: CGFloat = 14
    }
}

/// Configurable native macOS Liquid Glass / Frosted Glass surface modifier.
public struct VellumGlassModifier<S: InsettableShape>: ViewModifier {
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.colorScheme) private var colorScheme
    let shape: S
    let interactive: Bool

    private var clampedOpacity: Double { max(0.15, min(0.95, settings.glassTintOpacity)) }

    public func body(content: Content) -> some View {
        let shadowColor = Color.black.opacity(colorScheme == .dark ? 0.30 : 0.10)
        if settings.enableLiquidGlass {
            if #available(macOS 26.0, *) {
                let normalized = (clampedOpacity - 0.15) / 0.80
                let tintAlpha = normalized * 0.52
                let baseGlass: Glass = clampedOpacity < 0.40 ? .clear : .regular
                let tintedGlass: Glass = tintAlpha > 0.03
                    ? baseGlass.tint(VellumPalette.floatingSurface(colorScheme).opacity(tintAlpha))
                    : baseGlass
                content
                    .glassEffect(interactive ? tintedGlass.interactive() : tintedGlass, in: shape)
                    .shadow(color: shadowColor, radius: 14, y: 5)
            } else {
                content
                    .background {
                        ZStack {
                            shape.fill(.regularMaterial)
                            shape.fill(VellumPalette.floatingSurface(colorScheme).opacity(clampedOpacity * 0.65))
                        }
                    }
                    .overlay(shape.strokeBorder(VellumPalette.hairlineBorder(colorScheme), lineWidth: 0.7))
                    .shadow(color: shadowColor, radius: 14, y: 5)
            }
        } else {
            content
                .background(VellumPalette.floatingSurface(colorScheme).opacity(0.96), in: shape)
                .overlay(shape.strokeBorder(VellumPalette.hairlineBorder(colorScheme), lineWidth: 0.7))
                .shadow(color: shadowColor, radius: 12, y: 4)
        }
    }
}

/// Compact interactive Liquid Glass control surface for toolbar pills and tabs.
public struct VellumGlassControlModifier<S: InsettableShape>: ViewModifier {
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.colorScheme) private var colorScheme
    let shape: S
    let tint: Color?
    let interactive: Bool

    public func body(content: Content) -> some View {
        if settings.enableLiquidGlass, #available(macOS 26.0, *) {
            let base: Glass = settings.glassTintOpacity < 0.35 ? .clear : .regular
            let colored: Glass = tint.map { base.tint($0) } ?? base
            content.glassEffect(interactive ? colored.interactive() : colored, in: shape)
        } else {
            content.background((tint ?? VellumPalette.selectionFill(colorScheme)), in: shape)
        }
    }
}

/// Unified full-width top bar surface spanning seamlessly across both the sidebar and reader headers.
struct VellumTopBarSurface: View {
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let clamped = max(0.15, min(0.95, settings.glassTintOpacity))
        let normalized = (clamped - 0.15) / 0.80
        ZStack(alignment: .bottom) {
            if settings.enableLiquidGlass {
                ReaderMaterialSurface(material: .titlebar)
                VellumPalette.canvasBackground(colorScheme).opacity(0.28 + normalized * 0.42)
                if #available(macOS 26.0, *) {
                    LinearGradient(
                        colors: [Color.white.opacity(colorScheme == .dark ? 0.08 : 0.32), .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .allowsHitTesting(false)
                }
            } else {
                VellumPalette.canvasBackground(colorScheme)
            }

            Rectangle()
                .fill(VellumPalette.hairlineBorder(colorScheme).opacity(0.55))
                .frame(height: 0.5)
        }
        .allowsHitTesting(false)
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

    func vellumGlassControl<S: InsettableShape>(in shape: S, tint: Color? = nil, interactive: Bool = true) -> some View {
        modifier(VellumGlassControlModifier(shape: shape, tint: tint, interactive: interactive))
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
            GlassEffectContainer(spacing: spacing) { content() }
        } else {
            content()
        }
    }
}

/// Behind-window vibrancy in a system material (titlebar / sidebar).
struct ReaderMaterialSurface: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    var isHidden: Bool = false

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        view.isHidden = isHidden
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        if nsView.material != material { nsView.material = material }
        if nsView.isHidden != isHidden { nsView.isHidden = isHidden }
    }
}
