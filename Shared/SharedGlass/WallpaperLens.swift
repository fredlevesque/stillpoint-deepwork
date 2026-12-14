import AppKit
import Combine
import Metal
import VideoToolbox

struct WallpaperGlassStyle: Equatable {
    var blurRadius: Float = 2
    var transmission: Float = 0.35
    // Darken common luminance while retaining wallpaper chroma, as in the
    // reference widgets. These controls act on image pixels, not view opacity.
    var saturation: Float = 2.4
    var refraction: Float = 26
    // Physical widths in points: a wider curved lip and a soft specular rim
    // make the glass read as a thicker surface at either display scale.
    var edgeWidth: Float = 9
    var rimWidth: Float = 0.75
}

// Field order and units match LensGeometry in WallpaperLens.metal.
struct LensGeometry: Equatable {
    var size: SIMD2<Float>
    var origin: SIMD2<Float>
    var displaySize: SIMD2<Float>
    var scale: Float
    var radius: Float
    var blurRadius: Float
    var transmission: Float
    var saturation: Float
    var refraction: Float
    var edgeWidth: Float = 9
    var rimWidth: Float = 0.75
}

protocol WallpaperRendering {
    func render(_ input: CVPixelBuffer, geometry: LensGeometry, completion: @escaping (CGImage?) -> Void)
}

final class LensPipeline: WallpaperRendering {
    static let shared = LensPipeline()
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let cache: CVMetalTextureCache
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    init?(shaderURL: URL? = Bundle.main.url(forResource: "WallpaperLens", withExtension: "metal")) {
        guard let gpu = MTLCreateSystemDefaultDevice(), let queue = gpu.makeCommandQueue(),
              let url = shaderURL,
              let source = try? String(contentsOf: url, encoding: .utf8),
              let library = try? gpu.makeLibrary(source: source, options: nil) else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "lensVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "wallpaperLens")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        var cache: CVMetalTextureCache?
        guard let state = try? gpu.makeRenderPipelineState(descriptor: descriptor),
              CVMetalTextureCacheCreate(nil, nil, gpu, nil, &cache) == kCVReturnSuccess,
              let cache else { return nil }
        self.queue = queue
        self.pipeline = state
        self.cache = cache
    }

    private func texture(for buffer: CVPixelBuffer, usage: MTLTextureUsage) -> CVMetalTexture? {
        var texture: CVMetalTexture?
        let attributes = [kCVMetalTextureUsage: usage.rawValue] as CFDictionary
        CVMetalTextureCacheCreateTextureFromImage(nil, cache, buffer, attributes, .bgra8Unorm,
            CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer), 0, &texture)
        return texture
    }

    // Desktop-level windows can omit CAMetalLayer drawables from their visible
    // and hit-test surfaces. Present the shader result in the AppKit backing store.
    func render(_ input: CVPixelBuffer, geometry: LensGeometry, completion: @escaping (CGImage?) -> Void) {
        let size = geometry.size * geometry.scale
        guard size.x.isFinite, size.y.isFinite, size.x > 0, size.y > 0,
              size.x <= 16384, size.y <= 16384 else { completion(nil); return }
        var output: CVPixelBuffer?
        let attributes: [CFString: Any] = [kCVPixelBufferMetalCompatibilityKey: true,
                                           kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]]
        guard CVPixelBufferCreate(nil, Int(ceil(size.x)), Int(ceil(size.y)), kCVPixelFormatType_32BGRA,
                                  attributes as CFDictionary, &output) == kCVReturnSuccess,
              let output, let source = texture(for: input, usage: .shaderRead),
              let target = texture(for: output, usage: .renderTarget),
              let sourceTexture = CVMetalTextureGetTexture(source), let targetTexture = CVMetalTextureGetTexture(target),
              let command = queue.makeCommandBuffer() else { completion(nil); return }

        CVBufferSetAttachment(output, kCVImageBufferCGColorSpaceKey, colorSpace, .shouldPropagate)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = targetTexture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { completion(nil); return }
        var parameters = geometry
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(sourceTexture, index: 0)
        encoder.setFragmentBytes(&parameters, length: MemoryLayout<LensGeometry>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        command.addCompletedHandler { finished in
            var image: CGImage?
            if finished.status == .completed {
                VTCreateCGImageFromCVPixelBuffer(output, options: nil, imageOut: &image)
            }
            withExtendedLifetime((source, target, input)) {}
            completion(image)
        }
        command.commit()
    }
}

final class WallpaperLens: NSView {
    static let cornerRadius: CGFloat = 30

    var style = WallpaperGlassStyle() {
        didSet { if style != oldValue { requestRender() } }
    }
    var onAvailabilityChanged: ((Bool) -> Void)?
    private(set) var isRenderingEnabled = true
    var hasRenderedWallpaper: Bool { image != nil }
    private var feed: WallpaperFeed?
    private var subscription: AnyCancellable?
    private var windowObservers = Set<AnyCancellable>()
    private var pixels: CVPixelBuffer?
    private var image: CGImage? {
        didSet {
            if (image != nil) != (oldValue != nil) { onAvailabilityChanged?(image != nil) }
        }
    }
    private var lastGeometry: LensGeometry?
    private var rendering = false
    private var pending = false
    private let renderer: (any WallpaperRendering)?
    private let feedForDisplay: (CGDirectDisplayID) -> WallpaperFeed
    private var retry: Task<Void, Never>?
    private var retryDelay: TimeInterval = 1

    override convenience init(frame: NSRect) {
        self.init(frame: frame, renderer: LensPipeline.shared, feedForDisplay: WallpaperFeed.forDisplay)
    }

    init(frame: NSRect, renderer: (any WallpaperRendering)?,
         feedForDisplay: @escaping (CGDirectDisplayID) -> WallpaperFeed) {
        self.renderer = renderer
        self.feedForDisplay = feedForDisplay
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.cornerRadius = WallpaperLens.cornerRadius
        layer?.masksToBounds = true
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        windowObservers.removeAll()
        if let window {
            for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification,
                         NSWindow.didChangeScreenNotification, NSWindow.didChangeBackingPropertiesNotification,
                         NSWindow.didChangeOcclusionStateNotification] {
                NotificationCenter.default.publisher(for: name, object: window)
                    .sink { [weak self, weak window] _ in
                        guard let self else { return }
                        if name == NSWindow.didChangeOcclusionStateNotification,
                           window?.occlusionState.contains(.visible) == true {
                            self.feed?.refreshForVisibility()
                        }
                        self.updatePosition()
                    }.store(in: &windowObservers)
            }
        }
        updatePosition()
    }

    override func layout() {
        super.layout()
        updatePosition()
    }

    func setRenderingEnabled(_ enabled: Bool) {
        guard enabled != isRenderingEnabled else { return }
        isRenderingEnabled = enabled
        updatePosition()
    }

    @objc private func updatePosition() {
        guard isRenderingEnabled,
              renderer != nil, let screen = window?.screen,
              let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else {
            releaseFeed()
            return
        }
        let next = feedForDisplay(id)
        if next !== feed {
            releaseFeed()
            feed = next
            subscription = next.$pixels.sink { [weak self] frame in
                guard let self else { return }
                self.pixels = frame
                self.requestRender()
            }
        } else if geometry != lastGeometry {
            requestRender()
        }
    }

    private func releaseFeed() {
        retry?.cancel()
        retry = nil
        retryDelay = 1
        subscription = nil
        feed = nil
        pixels = nil
        image = nil
        lastGeometry = nil
        pending = false
        needsDisplay = true
    }

    private var geometry: LensGeometry? {
        guard bounds.width > 0, bounds.height > 0, let window, let screen = window.screen else { return nil }
        let rect = window.convertToScreen(convert(bounds, to: nil))
        // A single source cannot represent two displays' different wallpapers.
        // Use the live material while a panel straddles a display boundary.
        guard let viewport = WallpaperViewport(rect: rect, display: screen.frame, scale: window.backingScaleFactor) else { return nil }
        return LensGeometry(size: .init(Float(viewport.size.width), Float(viewport.size.height)),
            origin: .init(Float(viewport.origin.x), Float(viewport.origin.y)),
            displaySize: .init(Float(viewport.displaySize.width), Float(viewport.displaySize.height)),
            scale: Float(viewport.scale), radius: Float(WallpaperLens.cornerRadius),
            blurRadius: max(0, min(style.blurRadius, 20)),
            transmission: max(0, min(style.transmission, 1)),
            saturation: max(0, min(style.saturation, 4)),
            refraction: max(0, min(style.refraction, 40)),
            edgeWidth: max(1, min(style.edgeWidth, 20)),
            rimWidth: max(0.25, min(style.rimWidth, 3)))
    }

    private func requestRender(resetRetry: Bool = true) {
        if resetRetry {
            retry?.cancel()
            retry = nil
            retryDelay = 1
        }
        guard isRenderingEnabled, let pixels, let geometry, let engine = renderer else {
            image = nil
            lastGeometry = nil
            needsDisplay = true
            return
        }
        // Coalesce wallpaper frames and drag/resize notifications. A static
        // wallpaper costs no redraws while the widget is stationary.
        if rendering { pending = true; return }
        rendering = true
        lastGeometry = geometry
        engine.render(pixels, geometry: geometry) { [weak self, weak source = feed] result in
            DispatchQueue.main.async {
                guard let self else { return }
                self.rendering = false
                if self.feed === source, self.pixels === pixels, self.geometry == geometry {
                    self.image = result
                    if result == nil {
                        // A failed frame isn't a completed geometry. Retry even
                        // if the wallpaper and window remain completely still.
                        self.lastGeometry = nil
                        let delay = self.retryDelay
                        self.retryDelay = min(30, delay * 2)
                        self.retry = Task { [weak self] in
                            do { try await Task.sleep(for: .seconds(delay)) }
                            catch { return }
                            self?.retry = nil
                            self?.requestRender(resetRetry: false)
                        }
                    } else {
                        self.retryDelay = 1
                    }
                    self.needsDisplay = true
                }
                if self.pending {
                    self.pending = false
                    self.requestRender()
                }
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let cg = NSGraphicsContext.current?.cgContext else { return }
        if let image {
            cg.draw(image, in: bounds)
        }
    }

    deinit { retry?.cancel() }
}
