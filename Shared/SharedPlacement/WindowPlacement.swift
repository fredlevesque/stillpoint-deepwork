import AppKit

struct PlacementScreen: Equatable {
    let id: String
    let frame: CGRect
    let visibleFrame: CGRect

    static var current: [PlacementScreen] {
        NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() else { return nil }
            return PlacementScreen(id: CFUUIDCreateString(nil, uuid) as String,
                                   frame: screen.frame, visibleFrame: screen.visibleFrame)
        }
    }

    static func containing(_ rect: CGRect, in screens: [PlacementScreen]) -> PlacementScreen? {
        func area(_ screen: PlacementScreen) -> CGFloat {
            let intersection = screen.frame.intersection(rect)
            return intersection.isNull ? 0 : intersection.width * intersection.height
        }
        guard let largest = screens.max(by: { area($0) < area($1) }), area(largest) > 0 else { return screens.first }
        return largest
    }
}

struct WindowPlacement: Codable, Equatable {
    let frame: CGRect
    let screenID: String
    let visibleFrame: CGRect

    var isValid: Bool { Self.valid(frame) && Self.valid(visibleFrame) && !screenID.isEmpty }

    static func valid(_ frame: CGRect) -> Bool {
        [frame.origin.x, frame.origin.y, frame.width, frame.height].allSatisfy(\.isFinite)
            && frame.width > 0 && frame.height > 0
    }

    func restored(on screens: [PlacementScreen], size: CGSize? = nil,
                  minimumSize: CGSize = .zero, resizeToFit: Bool = true) -> CGRect? {
        guard isValid, let target = screens.first(where: { $0.id == screenID }) ?? screens.first else { return nil }
        let bounds = target.visibleFrame
        guard Self.valid(bounds) else { return nil }
        var restoredSize = size ?? frame.size
        guard Self.valid(CGRect(origin: .zero, size: restoredSize)) else { return nil }
        if resizeToFit {
            restoredSize.width = max(minimumSize.width, min(restoredSize.width, bounds.width))
            restoredSize.height = max(minimumSize.height, min(restoredSize.height, bounds.height))
        }
        // Keep offsets from the display's top-left, including when its global
        // origin changes because the user rearranges their monitors.
        let x = bounds.minX + frame.minX - visibleFrame.minX
        let top = bounds.maxY - (visibleFrame.maxY - frame.maxY)
        return CGRect(x: min(max(x, bounds.minX), max(bounds.minX, bounds.maxX - restoredSize.width)),
                      y: min(max(top, min(bounds.maxY, bounds.minY + restoredSize.height)), bounds.maxY) - restoredSize.height,
                      width: restoredSize.width, height: restoredSize.height)
    }
}

@MainActor
final class WindowPlacementStore {
    static let stillpoint = WindowPlacementStore(application: "Stillpoint")

    private struct Snapshot: Codable {
        var version = 1
        var windows: [String: WindowPlacement] = [:]
    }
    private var snapshot = Snapshot()
    private var writable = true
    let url: URL

    convenience init(application: String) {
        self.init(url: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(application).appendingPathComponent("WindowPlacements.json"))
    }

    init(url: URL) {
        self.url = url
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: url))
                guard snapshot.version == 1 else { writable = false; return }
                snapshot.windows = snapshot.windows.filter { $0.value.isValid }
            }
        } catch {
            writable = false
            NSLog("Could not read saved window placements: %@", error.localizedDescription)
        }
    }

    func placement(for key: String) -> WindowPlacement? { snapshot.windows[key] }

    func save(_ frame: CGRect, for key: String, screens: [PlacementScreen] = PlacementScreen.current) {
        guard WindowPlacement.valid(frame), let screen = PlacementScreen.containing(frame, in: screens) else { return }
        let placement = WindowPlacement(frame: frame, screenID: screen.id, visibleFrame: screen.visibleFrame)
        guard snapshot.windows[key] != placement else { return }
        snapshot.windows[key] = placement
        persist()
    }

    func remove(_ key: String) {
        guard snapshot.windows.removeValue(forKey: key) != nil else { return }
        persist()
    }

    private func persist() {
        guard writable else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(snapshot).write(to: url, options: .atomic)
        } catch { NSLog("Could not save window placement: %@", error.localizedDescription) }
    }
}

// Observes standard windows without taking over their existing delegates.
@MainActor
final class WindowPlacementTracker: NSObject {
    private weak var window: NSWindow?
    private let key: String
    private let store: WindowPlacementStore
    private let screenProvider: () -> [PlacementScreen]
    private var screens: [PlacementScreen]
    private var appliedFrame: CGRect = .zero
    private var applying = false
    private var pendingSave: DispatchWorkItem?
    private var transitioningFullscreen = false

    init(window: NSWindow, key: String, store: WindowPlacementStore,
         screenProvider: @escaping () -> [PlacementScreen] = { PlacementScreen.current }) {
        self.window = window
        self.key = key
        self.store = store
        self.screenProvider = screenProvider
        screens = screenProvider()
        super.init()
        restore()
        if store.placement(for: key) == nil { saveUserPlacement() }
        let center = NotificationCenter.default
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            center.addObserver(self, selector: #selector(changed), name: name, object: window)
        }
        for name in [NSWindow.didEndLiveResizeNotification, NSWindow.willCloseNotification, NSWindow.willMiniaturizeNotification,
                     NSApplication.willTerminateNotification] {
            center.addObserver(self, selector: #selector(flushNotification), name: name,
                               object: name == NSApplication.willTerminateNotification ? nil : window)
        }
        for name in [NSWindow.willEnterFullScreenNotification, NSWindow.willExitFullScreenNotification] {
            center.addObserver(self, selector: #selector(willTransitionFullscreen), name: name, object: window)
        }
        for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            center.addObserver(self, selector: #selector(didTransitionFullscreen), name: name, object: window)
        }
        center.addObserver(self, selector: #selector(screenChanged),
                           name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    deinit {
        pendingSave?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    func restore() {
        pendingSave?.cancel()
        guard let window else { return }
        screens = screenProvider()
        guard !window.styleMask.contains(.fullScreen), !transitioningFullscreen else { return }
        if let frame = store.placement(for: key)?.restored(on: screens, minimumSize: window.minSize) {
            applying = true
            window.setFrame(frame, display: window.isVisible)
            applying = false
        }
        appliedFrame = window.frame
    }

    func flush() {
        pendingSave?.cancel()
        guard let window, !applying, !transitioningFullscreen,
              !window.styleMask.contains(.fullScreen), !window.isMiniaturized else { return }
        guard screens == screenProvider() else { restore(); return }
        // A fallback caused by a missing display must never replace the user's
        // preferred layout on hide, close, quit, or the next launch.
        guard window.frame != appliedFrame else { return }
        saveUserPlacement()
    }

    private func saveUserPlacement() {
        guard let window else { return }
        store.save(window.frame, for: key, screens: screens)
        appliedFrame = window.frame
    }

    @objc private func changed(_ notification: Notification) {
        guard !applying, !transitioningFullscreen, let window,
              !window.styleMask.contains(.fullScreen), !window.isMiniaturized else { return }
        pendingSave?.cancel()
        let task = DispatchWorkItem { [weak self] in self?.flush() }
        pendingSave = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: task)
    }

    @objc private func screenChanged(_ notification: Notification) { restore() }
    @objc private func flushNotification(_ notification: Notification) { flush() }
    @objc private func willTransitionFullscreen(_ notification: Notification) {
        flush()
        transitioningFullscreen = true
    }
    @objc private func didTransitionFullscreen(_ notification: Notification) {
        transitioningFullscreen = false
        if let window, !window.styleMask.contains(.fullScreen) { restore() }
    }
}
