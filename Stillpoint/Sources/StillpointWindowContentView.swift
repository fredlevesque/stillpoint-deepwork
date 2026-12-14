import AppKit
import WebKit

/// Stillpoint's window adapter owns window behavior and palette updates. The
/// shared surface owns every background layer and the transparent web content.
final class StillpointWindowContentView: NSView {
    let webView: WKWebView
    let glassSurface: GlassSurface
    private let refreshPaletteHandler: () -> Void
    private var windowConfigurationPending = false

    init(webView: WKWebView, refreshPalette: @escaping () -> Void) {
        self.webView = webView
        refreshPaletteHandler = refreshPalette
        Self.prepareWebContent(webView)
        glassSurface = GlassSurface(frame: .zero, contentView: webView)
        super.init(frame: .zero)
        glassSurface.frame = bounds
        glassSurface.autoresizingMask = [.width, .height]
        addSubview(glassSurface)
        NotificationCenter.default.addObserver(self, selector: #selector(StillpointWindowContentView.refreshPalette),
            name: NSColor.systemColorsDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { nil }

    private static func prepareWebContent(_ webView: WKWebView) {
        // Transparent HTML also needs a transparent WebKit page backing.
        if webView.responds(to: NSSelectorFromString("_setDrawsBackground:")) {
            webView.setValue(false, forKey: "drawsBackground")
        }
        webView.underPageBackgroundColor = .clear
        webView.wantsLayer = true
        webView.layer?.backgroundColor = NSColor.clear.cgColor
        webView.layer?.isOpaque = false
        webView.enclosingScrollView?.drawsBackground = false
    }

    @objc private func refreshPalette() { refreshPaletteHandler() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshPalette()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, !windowConfigurationPending else { return }
        windowConfigurationPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.windowConfigurationPending = false
            self.configureWindow()
        }
    }

    private func configureWindow() {
        guard let window else { return }
        if !window.styleMask.contains(.fullSizeContentView) { window.styleMask.insert(.fullSizeContentView) }
        if window.title != "Stillpoint" { window.title = "Stillpoint" }
        if window.titleVisibility != .hidden { window.titleVisibility = .hidden }
        if !window.titlebarAppearsTransparent { window.titlebarAppearsTransparent = true }
        if !window.isMovableByWindowBackground { window.isMovableByWindowBackground = true }
        if window.hasShadow { window.hasShadow = false }
        if window.isOpaque { window.isOpaque = false }
        if !window.backgroundColor.isEqual(NSColor.clear) { window.backgroundColor = .clear }
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            if window.standardWindowButton(button)?.isHidden == false { window.standardWindowButton(button)?.isHidden = true }
        }
    }

    deinit { NotificationCenter.default.removeObserver(self) }
}
