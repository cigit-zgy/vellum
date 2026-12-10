import AppKit
import SwiftUI

/// Design tokens that resolve straight to macOS system colours, the same semantics Preview uses.
/// Nothing here is a fixed RGB value, so the accent theme, Highlight color, light/dark
/// appearance and Increase Contrast settings all apply without any per-mode branches.
public enum VellumPalette {
    // MARK: Accent (System Settings → Appearance)

    /// System accent colour. Resolved through `NSColor` so a scene `.tint` cannot override it.
    public static let nsAccent = NSColor.controlAccentColor

    public static let accentColor = Color(nsColor: nsAccent)

    public static func accent(_ scheme: ColorScheme) -> Color {
        accentColor
    }

    /// Text drawn on top of the accent: white on dark themes, black on light ones such as yellow.
    public static let nsOnAccent = NSColor(name: "VellumOnAccent") { appearance in
        var rgb = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .white.usingColorSpace(.sRGB)!
        appearance.performAsCurrentDrawingAppearance {
            rgb = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? rgb
        }
        // WCAG relative luminance from sRGB components.
        func linear(_ c: CGFloat) -> CGFloat { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let luminance = 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
        return luminance > 0.4 ? NSColor.black : NSColor.white
    }

    public static let onAccentColor = Color(nsColor: nsOnAccent)

    // MARK: Surfaces

    /// PDF canvas behind pages: the system window background, which is what Preview paints there
    /// (`underPageBackgroundColor` resolves one step darker than Preview's canvas).
    public static let nsCanvas = NSColor.windowBackgroundColor

    public static func canvasBackground(_ scheme: ColorScheme) -> Color {
        Color(nsColor: nsCanvas)
    }

    /// Floating panels and popovers: the system window background.
    public static func floatingSurface(_ scheme: ColorScheme) -> Color {
        Color(nsColor: .windowBackgroundColor)
    }

    /// `color` resolved for light or dark, for layers that take a `CGColor`.
    public static func layerColor(_ color: NSColor, isDark: Bool) -> CGColor {
        guard let appearance = NSAppearance(named: isDark ? .darkAqua : .aqua) else { return color.cgColor }
        var resolved = color.cgColor
        appearance.performAsCurrentDrawingAppearance {
            resolved = color.cgColor
        }
        return resolved
    }

    /// Floating-panel fill, resolved for `isDark` right away.
    public static func floatingSurfaceLayerColor(isDark: Bool, alpha: CGFloat) -> CGColor {
        layerColor(NSColor.windowBackgroundColor.withAlphaComponent(alpha), isDark: isDark)
    }

    public static func controlSurface(_ scheme: ColorScheme) -> Color {
        Color(nsColor: .controlBackgroundColor)
    }

    /// System separator (a hairline that tracks the appearance).
    public static func hairlineBorder(_ scheme: ColorScheme) -> Color {
        Color(nsColor: .separatorColor)
    }

    /// Hover and unemphasised selection fill in the system's neutral selection grey.
    public static func selectionFill(_ scheme: ColorScheme) -> Color {
        Color(nsColor: .unemphasizedSelectedContentBackgroundColor)
    }

    /// Emphasised selection fill (lists in the key window); turns grey-looking when the window is not key.
    public static let nsEmphasizedSelection = NSColor.selectedContentBackgroundColor

    public static let emphasizedSelection = Color(nsColor: nsEmphasizedSelection)

    // MARK: Shape

    public enum Radius {
        public static let small: CGFloat = 6
        public static let medium: CGFloat = 10
        public static let large: CGFloat = 14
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

    private var clampedOpacity: Double {
        max(0.15, min(0.95, settings.glassTintOpacity))
    }

    public func body(content: Content) -> some View {
        if settings.enableLiquidGlass {
            if #available(macOS 26.0, *) {
                // Keep native Liquid Glass refraction visible instead of burying it under an opaque fill.
                let normalized = (clampedOpacity - 0.15) / 0.80 // 0...1
                let tintAlpha = normalized * 0.52
                let baseGlass: Glass = clampedOpacity < 0.40 ? .clear : .regular
                let tintedGlass: Glass = tintAlpha > 0.03
                    ? baseGlass.tint(VellumPalette.floatingSurface(colorScheme).opacity(tintAlpha))
                    : baseGlass
                let finalGlass: Glass = interactive ? tintedGlass.interactive() : tintedGlass
                content
                    .glassEffect(finalGlass, in: shape)
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.30 : 0.10), radius: 14, y: 5)
            } else {
                frostedFallback(content)
            }
        } else {
            content
                .background(VellumPalette.floatingSurface(colorScheme).opacity(0.96), in: shape)
                .overlay(shape.strokeBorder(VellumPalette.hairlineBorder(colorScheme), lineWidth: 0.7))
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.30 : 0.10), radius: 12, y: 4)
        }
    }

    @ViewBuilder
    private func frostedFallback(_ content: Content) -> some View {
        content
            .background {
                ZStack {
                    shape.fill(.regularMaterial)
                    shape.fill(VellumPalette.floatingSurface(colorScheme).opacity(clampedOpacity * 0.65))
                }
            }
            .overlay(shape.strokeBorder(VellumPalette.hairlineBorder(colorScheme), lineWidth: 0.7))
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.30 : 0.10), radius: 14, y: 5)
    }
}

/// Compact interactive Liquid Glass control surface for toolbar pills and tabs (matching macOS 26 Preview).
public struct VellumGlassControlModifier<S: InsettableShape>: ViewModifier {
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.colorScheme) private var colorScheme
    let shape: S
    let tint: Color?
    let interactive: Bool

    public func body(content: Content) -> some View {
        if settings.enableLiquidGlass {
            if #available(macOS 26.0, *) {
                let base: Glass = settings.glassTintOpacity < 0.35 ? .clear : .regular
                let colored: Glass = tint.map { base.tint($0) } ?? base
                content
                    .glassEffect(interactive ? colored.interactive() : colored, in: shape)
            } else {
                content
                    .background((tint ?? VellumPalette.selectionFill(colorScheme)), in: shape)
            }
        } else {
            content
                .background((tint ?? VellumPalette.selectionFill(colorScheme)), in: shape)
        }
    }
}

/// Unified full-width top bar surface spanning seamlessly across both the sidebar header and reader header.
/// Completely shields the top strip from scrolled content underneath (so the top-left never turns transparent
/// when scrolling thumbnails) while preserving Preview's subtle Liquid Glass vibrancy.
struct VellumTopBarSurface: View {
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let clamped = max(0.15, min(0.95, settings.glassTintOpacity))
        let normalized = (clamped - 0.15) / 0.80
        ZStack(alignment: .bottom) {
            if settings.enableLiquidGlass {
                ReaderMaterialSurface(material: .titlebar)
                VellumPalette.canvasBackground(colorScheme)
                    .opacity(0.28 + normalized * 0.42)
                if #available(macOS 26.0, *) {
                    // Subtle top-edge Liquid Glass luminosity sheen matching macOS 26 Preview chrome.
                    LinearGradient(
                        colors: [
                            Color.white.opacity(colorScheme == .dark ? 0.08 : 0.32),
                            Color.clear
                        ],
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
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}

/// Behind-window vibrancy in a system material. It is the only way a SwiftUI window
/// can show what is behind it, so the title strip and the sidebar stay translucent
/// wherever the system itself draws translucency.
struct ReaderMaterialSurface: NSViewRepresentable {
    let material: NSVisualEffectView.Material

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        if nsView.material != material {
            nsView.material = material
        }
    }
}
