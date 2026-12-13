import AppKit
import PDFKit
import VellumCore

/// Bridges macOS NSColorPanel (color wheel, RGB/HSB/Hex sliders & eyedropper) for on-the-fly custom
/// annotation color picking from the PDF right-click menu — 1:1 PDF Expert interaction.
@MainActor
final class AnnotationCustomColorPanelController: NSObject {
    static let shared = AnnotationCustomColorPanelController()
    private var onPick: ((AnnotationColor) -> Void)?

    func present(initialColor: NSColor, onPick: @escaping (AnnotationColor) -> Void) {
        self.onPick = onPick
        let panel = NSColorPanel.shared
        panel.showsAlpha = false
        panel.isContinuous = true
        panel.color = initialColor
        panel.setTarget(self)
        panel.setAction(#selector(colorDidChange(_:)))
        panel.orderFront(nil)
    }

    @objc private func colorDidChange(_ sender: NSColorPanel) {
        onPick?(AnnotationColor.from(nsColor: sender.color))
    }
}

/// Shared hover-tracking NSButton base eliminating duplicated NSTrackingArea boilerplate.
private class HoverTrackingButton: NSButton {
    private(set) var isHovered = false
    private var tracking: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        title = ""
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }
}

/// 1:1 PDF Expert horizontal color swatch + red-slash clear button row embedded directly inside
/// native macOS right-click NSMenu:
/// - Circular color dots in user's palette order
/// - Active color wrapped in a crisp blue rounded-square frame
/// - Rightmost circular button with light gray ring + red diagonal slash to remove annotation
@MainActor
final class AnnotationColorSwatchMenuView: NSView {
    private let onSelect: (AnnotationColor) -> Void
    private let onClear: (() -> Void)?

    init(
        swatches: [AnnotationColor],
        activeColor: AnnotationColor?,
        english: Bool,
        onSelect: @escaping (AnnotationColor) -> Void,
        onClear: (() -> Void)? = nil
    ) {
        self.onSelect = onSelect
        self.onClear = onClear
        let effective = swatches.isEmpty ? AnnotationColor.defaultPalette : swatches
        let slotSize: CGFloat = 30
        let spacing: CGFloat = 4
        let padX: CGFloat = 12
        let totalSlots = effective.count + (onClear == nil ? 0 : 1)
        let totalW = padX * 2 + CGFloat(totalSlots) * slotSize + CGFloat(max(0, totalSlots - 1)) * spacing
        super.init(frame: NSRect(x: 0, y: 0, width: max(196, totalW), height: 40))

        for (idx, swatch) in effective.enumerated() {
            let x = padX + CGFloat(idx) * (slotSize + spacing)
            let y = (bounds.height - slotSize) * 0.5
            let isMatch = activeColor.map { swatch.matchesVisually($0) } ?? false
            let btn = SwatchSlotButton(
                frame: NSRect(x: x, y: y, width: slotSize, height: slotSize),
                swatch: swatch,
                isActive: isMatch
            )
            btn.toolTip = "\(swatch.label(english: english)) (\(swatch.hexString))"
            btn.target = self
            btn.action = #selector(swatchClicked(_:))
            addSubview(btn)
        }

        if onClear != nil {
            let x = padX + CGFloat(effective.count) * (slotSize + spacing)
            let y = (bounds.height - slotSize) * 0.5
            let clearBtn = ClearAnnotationButton(frame: NSRect(x: x, y: y, width: slotSize, height: slotSize))
            clearBtn.toolTip = english ? "Remove Annotation" : "删除标注"
            clearBtn.target = self
            clearBtn.action = #selector(clearClicked(_:))
            addSubview(clearBtn)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    @objc private func swatchClicked(_ sender: SwatchSlotButton) {
        let chosen = sender.swatch
        enclosingMenuItem?.menu?.cancelTracking()
        onSelect(chosen)
    }

    @objc private func clearClicked(_ sender: NSButton) {
        enclosingMenuItem?.menu?.cancelTracking()
        onClear?()
    }

    private final class SwatchSlotButton: HoverTrackingButton {
        let swatch: AnnotationColor
        let isActive: Bool

        init(frame: NSRect, swatch: AnnotationColor, isActive: Bool) {
            self.swatch = swatch
            self.isActive = isActive
            super.init(frame: frame)
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            ctx.saveGState()

            let frameRect = bounds.insetBy(dx: 1.25, dy: 1.25)
            let framePath = CGPath(roundedRect: frameRect, cornerWidth: 6.0, cornerHeight: 6.0, transform: nil)
            if isActive {
                let selectionBlue = NSColor(srgbRed: 0.22, green: 0.56, blue: 0.96, alpha: 0.92)
                ctx.addPath(framePath)
                ctx.setFillColor(selectionBlue.withAlphaComponent(0.08).cgColor)
                ctx.fillPath()
                ctx.addPath(framePath)
                ctx.setStrokeColor(selectionBlue.cgColor)
                ctx.setLineWidth(1.4)
                ctx.strokePath()
            } else if isHovered {
                ctx.addPath(framePath)
                ctx.setFillColor(NSColor.labelColor.withAlphaComponent(0.08).cgColor)
                ctx.fillPath()
            }

            let dotSize: CGFloat = 20
            let dotRect = CGRect(
                x: (bounds.width - dotSize) * 0.5,
                y: (bounds.height - dotSize) * 0.5,
                width: dotSize,
                height: dotSize
            )
            ctx.setFillColor(swatch.nsColor(alpha: 1.0).cgColor)
            ctx.fillEllipse(in: dotRect)
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.14).cgColor)
            ctx.setLineWidth(0.75)
            ctx.strokeEllipse(in: dotRect)
            ctx.restoreGState()
        }
    }

    private final class ClearAnnotationButton: HoverTrackingButton {
        override func draw(_ dirtyRect: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            ctx.saveGState()

            if isHovered {
                let frameRect = bounds.insetBy(dx: 1.25, dy: 1.25)
                let framePath = CGPath(roundedRect: frameRect, cornerWidth: 6.0, cornerHeight: 6.0, transform: nil)
                ctx.addPath(framePath)
                ctx.setFillColor(NSColor.systemRed.withAlphaComponent(0.12).cgColor)
                ctx.fillPath()
            }

            let dotSize: CGFloat = 20
            let circleRect = CGRect(
                x: (bounds.width - dotSize) * 0.5,
                y: (bounds.height - dotSize) * 0.5,
                width: dotSize,
                height: dotSize
            )
            ctx.setFillColor(NSColor.windowBackgroundColor.withAlphaComponent(0.65).cgColor)
            ctx.fillEllipse(in: circleRect)
            ctx.setStrokeColor(NSColor.secondaryLabelColor.withAlphaComponent(0.45).cgColor)
            ctx.setLineWidth(1.0)
            ctx.strokeEllipse(in: circleRect)

            let r = dotSize * 0.5 - 4.4
            ctx.setStrokeColor(NSColor.systemRed.cgColor)
            ctx.setLineWidth(1.45)
            ctx.setLineCap(.round)
            ctx.move(to: CGPoint(x: bounds.midX - r * 0.78, y: bounds.midY - r * 0.78))
            ctx.addLine(to: CGPoint(x: bounds.midX + r * 0.78, y: bounds.midY + r * 0.78))
            ctx.strokePath()
            ctx.restoreGState()
        }
    }
}

/// Closure-backed NSMenuItem eliminating transient mutable context targets and @objc trampolines.
@MainActor
private final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, state: NSControl.StateValue = .off, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(trigger), keyEquivalent: "")
        self.target = self
        self.state = state
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    @objc private func trigger() {
        handler()
    }
}

/// Declarative builder for 1:1 PDF Expert right-click menus on existing annotations and text selections.
@MainActor
enum PDFAnnotationMenuBuilder {
    static func menuForAnnotation(
        _ annotation: PDFAnnotation,
        on page: PDFPage,
        kind: AnnotationKind,
        anchor: CGPoint,
        state: ReaderState?
    ) -> NSMenu {
        let settings = AppSettings.shared
        let english = settings.isEnglish
        let menu = NSMenu()
        menu.autoenablesItems = false

        let quoted = AnnotationEngine.extractQuotedText(for: annotation, on: page)
        let note = (annotation.contents ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        let noteTitle = note.isEmpty
            ? (english ? "Note" : "笔记")
            : (english ? "Edit Note" : "编辑笔记")
        menu.addItem(ClosureMenuItem(title: noteTitle) { [weak state] in
            state?.openAnnotationNoteEditor(annotation, on: page, anchorPoint: anchor)
        })

        if !quoted.isEmpty || !note.isEmpty {
            menu.addItem(ClosureMenuItem(title: english ? "Copy" : "复制") { [weak state] in
                state?.copyAnnotationText(annotation, on: page)
            })
        }

        if kind.isTextMarkup {
            menu.addItem(.separator())
            for styleKind in [AnnotationKind.highlight, .underline, .strikeOut] {
                menu.addItem(ClosureMenuItem(
                    title: styleKind.label(english: english),
                    state: styleKind == kind ? .on : .off
                ) { [weak state] in
                    state?.updateAnnotationKind(annotation, on: page, to: styleKind)
                })
            }
        }

        menu.addItem(.separator())

        let palette = settings.annotationPalette
        let currentColor = AnnotationColor.match(annotation.color, in: palette)
        let swatchItem = NSMenuItem()
        swatchItem.view = AnnotationColorSwatchMenuView(
            swatches: palette,
            activeColor: currentColor,
            english: english,
            onSelect: { [weak state] chosen in
                state?.updateAnnotationColor(annotation, on: page, to: chosen)
            },
            onClear: { [weak state] in
                state?.deleteAnnotation(annotation, on: page)
            }
        )
        menu.addItem(swatchItem)

        menu.addItem(.separator())

        menu.addItem(ClosureMenuItem(title: english ? "Custom Color…" : "自定义颜色…") { [weak state] in
            AnnotationCustomColorPanelController.shared.present(initialColor: annotation.color) { [weak state] picked in
                state?.updateAnnotationColor(annotation, on: page, to: picked)
            }
        })

        return menu
    }

    static func prependSelectionItems(
        to baseMenu: NSMenu,
        selection: PDFSelection,
        anchor: CGPoint,
        state: ReaderState?
    ) -> NSMenu {
        let settings = AppSettings.shared
        let english = settings.isEnglish
        var idx = 0

        let swatchItem = NSMenuItem()
        swatchItem.view = AnnotationColorSwatchMenuView(
            swatches: settings.annotationPalette,
            activeColor: nil,
            english: english,
            onSelect: { [weak state] chosen in
                state?.applyTextAnnotation(selection: selection, kind: .highlight, color: chosen, anchorPoint: anchor)
            }
        )
        baseMenu.insertItem(swatchItem, at: idx)
        idx += 1

        for kind in [AnnotationKind.underline, .strikeOut] {
            let item = ClosureMenuItem(title: kind.label(english: english)) { [weak state] in
                state?.applyTextAnnotation(
                    selection: selection,
                    kind: kind,
                    color: AppSettings.shared.defaultAnnotationColor,
                    anchorPoint: anchor
                )
            }
            baseMenu.insertItem(item, at: idx)
            idx += 1
        }

        baseMenu.insertItem(.separator(), at: idx)
        return baseMenu
    }
}
