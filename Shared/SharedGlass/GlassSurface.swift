import AppKit

/// Render the selected wallpaper through custom glass when its pixels are
/// available. A stable native material supplies the unsupported-source fallback.
final class GlassSurface: NSView {
    private enum Style {
        static let cornerRadius: CGFloat = 30
        // This mixes softened material with the live, sharp desktop. It is an
        // opacity, not a blur radius; AppKit owns the material's blur kernel.
        // A small material contribution avoids a gray veil over wallpaper
        // colors. Separate dimming preserves the panel's dark appearance.
        static let softenedBackdropOpacity: CGFloat = 0.24
        static let darkeningOpacity: CGFloat = 0.47
    }

    private let material = NSVisualEffectView()
    private let dimmer = NSView()
    private let wallpaper = WallpaperLens(frame: .zero)
    private var reduceTransparency = false
    private var increaseContrast = false
    private let rim = CAGradientLayer()
    private let rimMask = CALayer()
    private let bevel = CAGradientLayer()
    private let bevelMask = CALayer()
    private let innerShade = CAGradientLayer()
    private let innerShadeMask = CALayer()

    init(frame: NSRect, contentView: NSView) {
        super.init(frame: frame)
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.cornerRadius = Style.cornerRadius
        layer?.masksToBounds = true
        // Keep the borderless panel hittable between conversation controls.
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.01).cgColor

        material.material = .hudWindow
        material.blendingMode = .behindWindow
        material.state = .active
        material.alphaValue = Style.softenedBackdropOpacity
        dimmer.wantsLayer = true

        // Opacity and darkening belong only to the background. The conversation
        // remains at full opacity and keeps normal AppKit/SwiftUI hit testing.
        for view in [material, dimmer, wallpaper, contentView] {
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
            addSubview(view)
        }

        // Layered, fixed lighting suggests the thickness of glass: a broad
        // inner bevel, a dark return, and a fine specular edge. These are
        // decorative layers, so they cannot intercept conversation controls.
        configureEdge(bevel, mask: bevelMask, width: 2.5, depth: 1)
        configureEdge(innerShade, mask: innerShadeMask, width: 1, depth: 2)
        configureEdge(rim, mask: rimMask, width: 0.75, depth: 3)
        wallpaper.onAvailabilityChanged = { [weak self] _ in self?.updateBackgroundVisibility() }
        needsLayout = true
        setAccessibilityElement(false)

        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(updateTransparency),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        updateTransparency()
    }

    required init?(coder: NSCoder) { nil }

    private func configureEdge(_ edge: CAGradientLayer, mask: CALayer, width: CGFloat, depth: CGFloat) {
        edge.startPoint = CGPoint(x: 0, y: 1)
        edge.endPoint = CGPoint(x: 1, y: 0)
        edge.locations = [0, 0.45, 0.72, 1]
        edge.zPosition = depth
        mask.cornerCurve = .continuous
        mask.borderWidth = width
        mask.borderColor = NSColor.white.cgColor
        edge.mask = mask
        layer?.addSublayer(edge)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (edge, mask, inset) in [(bevel, bevelMask, CGFloat(0.5)),
                                    (innerShade, innerShadeMask, CGFloat(1)),
                                    (rim, rimMask, CGFloat.zero)] {
            edge.frame = bounds.insetBy(dx: inset, dy: inset)
            mask.frame = edge.bounds
            mask.cornerRadius = max(0, Style.cornerRadius - inset)
        }
        CATransaction.commit()
    }

    @objc private func updateTransparency() {
        applyAccessibilityAppearance(
            reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
            increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
    }

    func applyAccessibilityAppearance(reduceTransparency: Bool, increaseContrast: Bool) {
        self.reduceTransparency = reduceTransparency
        self.increaseContrast = increaseContrast
        wallpaper.setRenderingEnabled(!reduceTransparency)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dimmer.layer?.backgroundColor = NSColor.black.withAlphaComponent(
            reduceTransparency ? 1 : Style.darkeningOpacity).cgColor
        rim.colors = (increaseContrast ? [0.70, 0.40, 0.32, 0.55] : [0.36, 0.12, 0.05, 0.22]).map {
            NSColor.white.withAlphaComponent($0).cgColor
        }
        bevel.colors = (increaseContrast ? [0.16, 0.06, 0.02, 0.09] : [0.09, 0.025, 0, 0.045]).map {
            NSColor.white.withAlphaComponent($0).cgColor
        }
        innerShade.colors = [0, 0.05, 0.14, 0.20].map {
            NSColor.black.withAlphaComponent($0).cgColor
        }
        CATransaction.commit()
        updateBackgroundVisibility()
    }

    private func updateBackgroundVisibility() {
        let rendered = !reduceTransparency && wallpaper.hasRenderedWallpaper
        material.isHidden = reduceTransparency || rendered
        dimmer.isHidden = rendered
        // The shader supplies its own refractive lip and lighting. Avoid a
        // second tint or bevel over that output; keep a high-contrast outline
        // when the user requests one through Accessibility settings.
        for edge in [rim, bevel, innerShade] {
            edge.isHidden = rendered && !increaseContrast
        }
    }

    deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }
}
