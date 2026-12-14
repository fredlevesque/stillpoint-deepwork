import AppKit
import Combine
import CoreVideo
import ImageIO

/// A snapshot of the selected wallpaper, including placement and file identity.
/// No particular picture path is stored in app preferences.
struct DesktopWallpaper: Equatable {
    enum Source: Equatable {
        case image(URL, modified: Date?, bytes: Int?)
        case color(CGColor)
    }

    let source: Source
    let size: CGSize
    let layout: WallpaperLayout
    let fill: CGColor

    @MainActor
    static func current(for screen: NSScreen) -> DesktopWallpaper? {
        let workspace = NSWorkspace.shared
        let options = workspace.desktopImageOptions(for: screen) ?? [:]
        let fill = (options[.fillColor] as? NSColor)?.usingColorSpace(.sRGB)?.cgColor
            ?? CGColor(gray: 0, alpha: 1)
        let size = screen.convertRectToBacking(NSRect(origin: .zero, size: screen.frame.size)).size
        guard let url = workspace.desktopImageURL(for: screen), url.isFileURL,
              url.deletingPathExtension().lastPathComponent != "DefaultDesktop" else { return nil }
        return resolved(image: url, size: size, fill: fill,
                        selection: WallpaperPlacement.current(for: screen, image: url))
    }

    /// Missing or conflicting metadata uses the native material. Public image
    /// options can describe a provider's placeholder instead of its rendition.
    static func resolved(image url: URL, size: CGSize, fill: CGColor,
                         selection: WallpaperPlacement.Selection?) -> DesktopWallpaper? {
        guard url.isFileURL, let selection else { return nil }
        var file = WallpaperFileResolver.cachedURL(for: url)
        file.removeAllCachedResourceValues()
        let values = try? file.resourceValues(forKeys: [
            .contentModificationDateKey, .isRegularFileKey, .fileSizeKey])
        if values?.isRegularFile == false { return nil }

        return DesktopWallpaper(source: .image(url, modified: values?.contentModificationDate, bytes: values?.fileSize),
                                size: size, layout: selection.layout, fill: fill)
    }

    func rasterize() -> CVPixelBuffer? {
        guard size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0, size.width <= 16384, size.height <= 16384,
              !Task.isCancelled else { return nil }
        let width = Int(size.width.rounded()), height = Int(size.height.rounded())
        var image: CGImage?
        var drawSize = size
        if case .image(let url, _, _) = source {
            guard let file = WallpaperFileResolver.resolve(url),
                  let input = CGImageSourceCreateWithURL(file as CFURL, nil),
                  // A primary HEIF image is not necessarily the currently
                  // displayed dynamic frame. Use the fallback for ambiguity.
                  CGImageSourceGetCount(input) == 1 else { return nil }
            let index = CGImageSourceGetPrimaryImageIndex(input)
            guard let properties = CGImageSourceCopyPropertiesAtIndex(input, index, nil) as? [CFString: Any],
                  let w = properties[kCGImagePropertyPixelWidth] as? CGFloat,
                  let h = properties[kCGImagePropertyPixelHeight] as? CGFloat,
                  w > 0, h > 0 else { return nil }
            let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
            let original = orientation >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
            drawSize = imageSize(original)
            let decode: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: max(1, Int(ceil(min(max(w, h), max(drawSize.width, drawSize.height)))))]
            guard let decoded = CGImageSourceCreateThumbnailAtIndex(input, index, decode as CFDictionary),
                  !Task.isCancelled else { return nil }
            image = decoded
        }

        var buffer: CVPixelBuffer?
        let attributes: [CFString: Any] = [
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]]
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                                  attributes as CFDictionary, &buffer) == kCVReturnSuccess,
              let buffer, CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let format = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
                  bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                  space: space, bitmapInfo: format) else { return nil }
        if case .color(let color) = source { context.setFillColor(color) }
        else { context.setFillColor(fill) }
        context.fill(CGRect(origin: .zero, size: size))
        if let image {
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: (size.width - drawSize.width) / 2,
                                          y: (size.height - drawSize.height) / 2,
                                          width: drawSize.width, height: drawSize.height))
        }
        return Task.isCancelled ? nil : buffer
    }

    func imageSize(_ original: CGSize) -> CGSize {
        layout.imageRect(original, in: size).size
    }
}

/// NSWorkspace may retain an old pathname after a picture is moved. Bookmarks
/// preserve identity once a source is known. On the first encounter only, accept
/// a unique same-named file up to two folders below the old parent directory.
/// Search and bookmark I/O happen on the decoder's utility task, not the UI loop.
enum WallpaperFileResolver {
    private struct Entry { let url: URL; let bookmark: Data? }
    private static let lock = NSLock()
    private static var entries = [URL: Entry]()
    private static let bookmarkKey = "wallpaperSourceBookmarks"
    // Command-line tests have no bundle identifier and do not write preferences.
    private static var bookmarks: [String: Data] = Bundle.main.bundleIdentifier == nil ? [:]
        : (UserDefaults.standard.dictionary(forKey: bookmarkKey) as? [String: Data] ?? [:])

    static func cachedURL(for url: URL) -> URL {
        // The user may put a new picture at the selected pathname after the
        // old file moved. The current pathname takes precedence over an alias.
        if FileManager.default.fileExists(atPath: url.path) { return url }
        lock.lock(); defer { lock.unlock() }
        return entries[url]?.url ?? url
    }

    static func resolve(_ original: URL) -> URL? {
        func isFile(_ url: URL) -> Bool {
            var fresh = url
            fresh.removeAllCachedResourceValues()
            return (try? fresh.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
        }
        func remember(_ url: URL) -> URL {
            let bookmark = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            lock.lock()
            entries[original] = Entry(url: url, bookmark: bookmark)
            if let bookmark, Bundle.main.bundleIdentifier != nil {
                if bookmarks.count >= 16, bookmarks[original.absoluteString] == nil,
                   let retired = bookmarks.keys.sorted().first { bookmarks.removeValue(forKey: retired) }
                bookmarks[original.absoluteString] = bookmark
                UserDefaults.standard.set(bookmarks, forKey: bookmarkKey)
            }
            lock.unlock()
            return url
        }
        lock.lock()
        let entry = entries[original]
        let bookmark = entry?.bookmark ?? bookmarks[original.absoluteString]
        lock.unlock()
        if isFile(original) {
            if entry?.url == original { return original }
            return remember(original)
        }
        if let entry {
            if isFile(entry.url) { return entry.url }
        }
        if let bookmark {
            var stale = false
            if let moved = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                                    relativeTo: nil, bookmarkDataIsStale: &stale), isFile(moved) {
                return remember(moved)
            }
        }
        // Never crawl system wallpaper libraries or an entire mounted volume.
        guard original.path.hasPrefix(URL.homeDirectory.path + "/"), !Task.isCancelled else { return nil }
        let parent = original.deletingLastPathComponent()
        var failed = false
        guard let files = FileManager.default.enumerator(at: parent,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in failed = true; return true })
        else { return nil }
        let baseDepth = parent.pathComponents.count
        var matches = [URL]()
        var inspected = 0
        for case let file as URL in files {
            if Task.isCancelled { return nil }
            inspected += 1
            if inspected > 5000 { return nil }
            let depth = file.pathComponents.count - baseDepth
            if depth > 3 { files.skipDescendants(); continue }
            if depth == 3, (try? file.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                files.skipDescendants()
            }
            if file.lastPathComponent == original.lastPathComponent, isFile(file) {
                matches.append(file)
                if matches.count > 1 { return nil }
            }
        }
        guard !failed, let file = matches.first else { return nil }
        return remember(file)
    }
}

// The buffer is unlocked before publication and all later consumers are readers.
private struct WallpaperFrame: @unchecked Sendable {
    let pixels: CVPixelBuffer?
}

@MainActor
final class WallpaperFeed {
    private static let feeds = NSMapTable<NSNumber, WallpaperFeed>.strongToWeakObjects()
    static func forDisplay(_ id: CGDirectDisplayID) -> WallpaperFeed {
        let key = NSNumber(value: id)
        if let feed = feeds.object(forKey: key) { return feed }
        let feed = WallpaperFeed(display: id)
        feeds.setObject(feed, forKey: key)
        return feed
    }

    @Published private(set) var pixels: CVPixelBuffer?
    private let displayID: CGDirectDisplayID
    private let resolve: @MainActor (CGDirectDisplayID) -> DesktopWallpaper?
    private var picture: DesktopWallpaper?
    private var load: Task<Void, Never>?
    private var retryAfter = Date.distantPast
    private var retry: Task<Void, Never>?
    private var retryDelay: TimeInterval = 1
    private var observers = Set<AnyCancellable>()

    init(display: CGDirectDisplayID, resolve: @escaping @MainActor (CGDirectDisplayID) -> DesktopWallpaper? = { id in
        NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == id
        }.flatMap(DesktopWallpaper.current(for:))
    }) {
        displayID = display
        self.resolve = resolve
        // Cheap identity checks only. A stationary picture is decoded once;
        // polling catches changes for which macOS posts no public notification.
        Timer.publish(every: 3, tolerance: 0.5, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.refresh() }.store(in: &observers)
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didWakeNotification,
                     NSWorkspace.screensDidWakeNotification] {
            NSWorkspace.shared.notificationCenter.publisher(for: name)
                .sink { [weak self] _ in self?.refresh(invalidate: true) }.store(in: &observers)
        }
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in self?.refresh() }.store(in: &observers)
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.refreshForVisibility() }.store(in: &observers)
        refresh()
    }

    func refreshForVisibility() {
        // Bypass a failed-source cooldown on reopening, but let an existing
        // decode finish when several visibility notifications arrive together.
        refresh(invalidate: pixels == nil && load == nil)
    }

    func refresh(invalidate: Bool = false, now: Date = Date()) {
        let next = resolve(displayID)
        if !invalidate, next == picture, (pixels != nil || load != nil || next == nil) { return }
        if !invalidate, next == picture, now < retryAfter { return }
        retry?.cancel()
        retry = nil
        load?.cancel()
        load = nil
        if invalidate || next != picture { retryDelay = 1 }
        picture = next
        retryAfter = .distantPast
        // Remove a previous selection immediately; never display a stale image
        // while switching to an unsupported wallpaper or another Space.
        pixels = nil
        guard let next else { return }
        load = Task { [weak self] in
            let worker = Task.detached(priority: .utility) { WallpaperFrame(pixels: next.rasterize()) }
            let frame = await withTaskCancellationHandler(operation: { await worker.value },
                                                         onCancel: { worker.cancel() })
            guard !Task.isCancelled else { return }
            guard let self else { return }
            self.load = nil
            self.pixels = frame.pixels
            if frame.pixels != nil {
                self.retryAfter = .distantPast
                self.retryDelay = 1
                return
            }
            // Recover promptly if an asset is temporarily unavailable during a
            // switch. Persistent failures back off to at most one decode / 30s.
            let delay = self.retryDelay
            self.retryDelay = min(30, delay * 2)
            self.retryAfter = Date().addingTimeInterval(delay)
            self.retry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(delay)) }
                catch { return }
                self?.refresh()
            }
        }
    }

    deinit { load?.cancel(); retry?.cancel() }
}
