import AppKit
import WebKit
import ScreenCaptureKit

private enum Failure: Error { case assertion(String) }
private final class GlassTestWindow: NSWindow { override var canBecomeKey: Bool { true } }

private final class RecoveringRenderer: WallpaperRendering {
    let engine: LensPipeline
    var failuresRemaining = 0
    private(set) var attempts = 0
    private(set) var lastPixels: CVPixelBuffer?

    init(_ engine: LensPipeline) { self.engine = engine }

    func render(_ input: CVPixelBuffer, geometry: LensGeometry, completion: @escaping (CGImage?) -> Void) {
        attempts += 1
        lastPixels = input
        if failuresRemaining > 0 {
            failuresRemaining -= 1
            completion(nil)
        } else {
            engine.render(input, geometry: geometry, completion: completion)
        }
    }
}

@MainActor
private final class GlassReview: NSObject, WKNavigationDelegate {
    private let window: NSWindow
    private let other: NSWindow
    private let webView: WKWebView
    private let adapter: StillpointWindowContentView
    private var loaded = false

    init(html: String) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.addUserScript(WKUserScript(source: """
          const applyNative = () => {
            document.documentElement.classList.add('native-app');
            document.documentElement.style.setProperty('--ink', '#fff');
          };
          if (document.documentElement) applyNative();
          else document.addEventListener('DOMContentLoaded', applyNative, {once:true});
          """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        webView = WKWebView(frame: .zero, configuration: configuration)
        adapter = StillpointWindowContentView(webView: webView, refreshPalette: {})
        let screen = NSScreen.screens[0]
        let frame = NSRect(x: screen.frame.minX+100, y: screen.frame.minY+150, width: 780, height: 620)
        window = GlassTestWindow(contentRect: frame, styleMask: [.borderless, .resizable], backing: .buffered, defer: false)
        other = NSWindow(contentRect: NSRect(x: frame.maxX+30, y: frame.minY, width: 180, height: 70),
                         styleMask: .titled, backing: .buffered, defer: false)
        super.init()
        webView.navigationDelegate = self
        window.isReleasedWhenClosed = false
        other.isReleasedWhenClosed = false
        window.contentView = adapter
        window.setFrame(frame, display: true)
        window.orderFrontRegardless()
        webView.loadHTMLString(html, baseURL: URL(string: "http://localhost")!)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded = true }

    private func check(_ value: @autoclosure () -> Bool, _ message: String) throws {
        if !value() { throw Failure.assertion(message) }
    }

    private func wait(_ condition: () -> Bool, _ message: String) async throws {
        for _ in 0..<160 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw Failure.assertion(message)
    }

    private func capture() async throws -> CGImage {
        let share = try await SCShareableContent.currentProcess
        guard let own = share.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) })
        else { throw Failure.assertion("Test window is unavailable") }
        let settings = SCStreamConfiguration()
        settings.width = Int(window.frame.width * window.backingScaleFactor)
        settings.height = Int(window.frame.height * window.backingScaleFactor)
        settings.ignoreShadowsSingleWindow = true
        settings.shouldBeOpaque = false
        settings.showsCursor = false
        return try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: own),
                                                         configuration: settings)
    }

    private func pixels(_ image: CGImage) -> Data {
        var result = Data(count: image.width * image.height * 4)
        result.withUnsafeMutableBytes { bytes in
            let context = CGContext(data: bytes.baseAddress, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return result
    }

    private func checkWallpaperRecovery() async throws {
        guard let engine = LensPipeline.shared else { throw Failure.assertion("No Metal pipeline") }
        let colorA = DesktopWallpaper(source: .color(CGColor(srgbRed: 0.8, green: 0.1, blue: 0.2, alpha: 1)),
            size: CGSize(width: 128, height: 128), layout: .center, fill: CGColor(gray: 0, alpha: 1))
        let colorB = DesktopWallpaper(source: .color(CGColor(srgbRed: 0.1, green: 0.7, blue: 0.2, alpha: 1)),
            size: colorA.size, layout: .center, fill: colorA.fill)
        var selection: DesktopWallpaper? = colorA
        let feed = WallpaperFeed(display: 0, resolve: { _ in selection })
        let renderer = RecoveringRenderer(engine)
        let lens = WallpaperLens(frame: NSRect(x: 0, y: 0, width: 160, height: 160), renderer: renderer,
                                 feedForDisplay: { _ in feed })
        let origin = NSScreen.screens[0].frame.origin
        let testWindow = GlassTestWindow(contentRect: NSRect(x: origin.x+60, y: origin.y+60, width: 160, height: 160),
            styleMask: [.borderless, .resizable], backing: .buffered, defer: false)
        testWindow.isReleasedWhenClosed = false
        testWindow.contentView = lens
        testWindow.orderFrontRegardless()
        defer { testWindow.orderOut(nil) }
        try await wait({ lens.hasRenderedWallpaper }, "Recovery fixture did not render")
        let frame = testWindow.frame

        renderer.failuresRemaining = 1
        feed.refresh(invalidate: true)
        try await wait({ renderer.failuresRemaining == 0 }, "Injected render failure did not occur")
        let failedAttempt = renderer.attempts
        try await wait({ lens.hasRenderedWallpaper && renderer.attempts > failedAttempt },
                       "A failed GPU frame did not recover while the window was stationary")
        try check(testWindow.frame == frame, "Recovery needed a window movement")

        selection = colorB; feed.refresh()
        try await wait({ lens.hasRenderedWallpaper && renderer.lastPixels === feed.pixels }, "Wallpaper B did not render")
        selection = colorA; feed.refresh()
        try await wait({ lens.hasRenderedWallpaper && renderer.lastPixels === feed.pixels }, "Returning to wallpaper A did not render")
        for _ in 0..<20 {
            selection = colorB; feed.refresh()
            selection = colorA; feed.refresh()
        }
        try await wait({ lens.hasRenderedWallpaper && renderer.lastPixels === feed.pixels }, "Rapid wallpaper switches left stale glass")

        renderer.failuresRemaining = 1
        feed.refresh(invalidate: true)
        try await wait({ renderer.failuresRemaining == 0 }, "Retry cancellation fixture did not fail")
        selection = nil; feed.refresh()
        let canceledAttempt = renderer.attempts
        try await Task.sleep(for: .milliseconds(1200))
        try check(!lens.hasRenderedWallpaper && renderer.attempts == canceledAttempt,
                  "Unsupported selection retained glass or an obsolete GPU retry")

        testWindow.orderOut(nil)
        selection = colorA; feed.refresh()
        testWindow.orderFrontRegardless()
        try await wait({ lens.hasRenderedWallpaper }, "Showing the window did not restore glass")
        print("Wallpaper round trips, rapid switching, stationary GPU recovery, retry cancellation, and reopening passed")
    }

    func run() async throws {
        defer { window.orderOut(nil); other.orderOut(nil) }
        guard let lens = adapter.glassSurface.subviews.compactMap({ $0 as? WallpaperLens }).first else {
            throw Failure.assertion("No shared wallpaper renderer")
        }
        try await wait({ self.loaded && lens.hasRenderedWallpaper }, "Stillpoint wallpaper or WebKit content did not load")
        try check(webView.superview === adapter.glassSurface, "WebKit is outside the shared glass surface")
        try check(lens.style == WallpaperGlassStyle(), "Stillpoint overrides the widget's glass preset")
        let transparent = try await webView.evaluateJavaScript("""
          [document.documentElement, document.body, document.querySelector('.app'), document.querySelector('main')]
            .every(e => { const s = getComputedStyle(e); return s.backgroundColor === 'rgba(0, 0, 0, 0)' && s.backdropFilter === 'none'; })
          """) as? Bool
        try check(transparent == true, "HTML adds a background or blur over shared glass")
        print("Transparent WebKit content uses the exact widget glass preset")

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(webView)
        let input = try await webView.evaluateJavaScript("""
          document.querySelector('.nav button[data-view=objectives]').click();
          const field = document.createElement('input'); field.id='glass-input';
          field.style='position:fixed;top:50px;left:50px;z-index:9999';
          document.body.appendChild(field); field.focus();
          document.activeElement === field
          """) as? Bool
        try check(input == true, "WebKit field cannot focus")
        try await Task.sleep(for: .milliseconds(150))
        let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1,
            windowNumber: window.windowNumber, context: nil, characters: "x", charactersIgnoringModifiers: "x",
            isARepeat: false, keyCode: 7)!
        window.sendEvent(key)
        try await Task.sleep(for: .milliseconds(150))
        let typed = try await webView.evaluateJavaScript("document.getElementById('glass-input').value") as? String
        try check(typed == "x", "Native keyboard input did not reach WebKit")
        let hit = adapter.hitTest(NSPoint(x: 80, y: adapter.bounds.height-70))
        try check(hit === webView || hit?.isDescendant(of: webView) == true, "Background intercepted WebKit controls")
        _ = try await webView.evaluateJavaScript("document.getElementById('glass-input').remove()")
        print("Native typing, WebKit focus, navigation, and hit testing passed")

        for size in [NSSize(width: 960, height: 700), NSSize(width: 780, height: 620)] {
            window.setContentSize(size)
            adapter.layoutSubtreeIfNeeded()
            try check(adapter.glassSurface.frame == adapter.bounds && webView.frame == adapter.glassSurface.bounds,
                      "Window resize did not resize glass and web content together")
        }
        adapter.glassSurface.applyAccessibilityAppearance(reduceTransparency: true, increaseContrast: true)
        try check(!lens.isRenderingEnabled && !webView.isHiddenOrHasHiddenAncestor,
                  "Reduce Transparency hid content or retained wallpaper rendering")
        adapter.glassSurface.applyAccessibilityAppearance(reduceTransparency: false, increaseContrast: false)
        try await wait({ lens.hasRenderedWallpaper }, "Glass did not restore after Reduce Transparency")
        print("Resizing and accessibility preserve foreground content")

        if NSScreen.screens.count > 1 {
            let first = NSScreen.screens[0], second = NSScreen.screens[1]
            window.setFrameOrigin(NSPoint(x: second.frame.minX+100, y: second.frame.minY+150))
            try await Task.sleep(for: .milliseconds(600))
            try await wait({ lens.hasRenderedWallpaper }, "Glass did not follow the second display")
            window.setFrameOrigin(NSPoint(x: first.frame.maxX-200, y: first.frame.minY+150))
            try await Task.sleep(for: .milliseconds(250))
            try check(!lens.hasRenderedWallpaper, "Cross-display panel did not use fallback")
            window.setFrameOrigin(NSPoint(x: first.frame.minX+100, y: first.frame.minY+150))
            try await wait({ lens.hasRenderedWallpaper }, "Glass did not return to the first display")
            print("Display changes and cross-display fallback passed")
        }

        // Hide foreground paint to compare the full background and edge rather
        // than different app content. The real HTML canvas remains present.
        _ = try await webView.evaluateJavaScript("document.body.style.visibility='hidden'")
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(500))
        let stillpoint = try await capture()
        other.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(500))
        let inactive = try await capture()
        try check(pixels(stillpoint) == pixels(inactive), "Stillpoint glass changes with keyboard focus")

        let frame = window.frame
        let widget = GlassSurface(frame: adapter.bounds, contentView: NSView(frame: adapter.bounds))
        window.contentView = widget
        window.setFrame(frame, display: true)
        let widgetLens = widget.subviews.compactMap { $0 as? WallpaperLens }.first!
        try await wait({ widgetLens.hasRenderedWallpaper }, "Widget reference did not render")
        try await Task.sleep(for: .milliseconds(500))
        let reference = try await capture()
        try check(stillpoint.width == reference.width && stillpoint.height == reference.height,
                  "Compared different surface sizes")
        try check(pixels(stillpoint) == pixels(reference), "Stillpoint background differs from widget at identical coordinates")
        print("Stillpoint and widget backgrounds are pixel-identical; focused and inactive captures match")
        try await checkWallpaperRecovery()
    }
}

@main private struct IntegrationMain {
    @MainActor static func main() throws {
        setbuf(stdout, nil)
        let app = NSApplication.shared
        let previous = NSWorkspace.shared.frontmostApplication
        app.setActivationPolicy(.accessory)
        let html = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
        let review = GlassReview(html: html)
        Task { @MainActor in
            do {
                try await review.run()
                previous?.activate(options: [])
                print("All Stillpoint glass integration checks passed")
                app.terminate(nil)
            } catch {
                previous?.activate(options: [])
                print("FAIL:", error)
                exit(1)
            }
        }
        app.run()
    }
}
