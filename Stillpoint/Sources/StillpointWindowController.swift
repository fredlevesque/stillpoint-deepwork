import AppKit

/// Keeps the workspace and its web content alive while Stillpoint lives in the menu bar.
@MainActor
final class StillpointWindowController: NSWindowController, NSWindowDelegate {
    private var placement: WindowPlacementTracker?

    init(contentView: NSView, placementStore: WindowPlacementStore? = nil) {
        let placementStore = placementStore ?? .stillpoint
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.title = "Stillpoint"
        window.contentMinSize = NSSize(width: 780, height: 620)
        window.isReleasedWhenClosed = false
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.center()
        if placementStore.placement(for: "workspace") == nil {
            _ = window.setFrameUsingName("StillpointWorkspace")
        }
        window.contentView = contentView
        super.init(window: window)
        window.delegate = self
        placement = WindowPlacementTracker(window: window, key: "workspace", store: placementStore)
    }

    required init?(coder: NSCoder) { nil }

    override func showWindow(_ sender: Any?) {
        guard let window else { return }
        NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps: true)
        window.deminiaturize(sender)
        window.makeKeyAndOrderFront(sender)
    }

    @objc func hideWindow(_ sender: Any?) {
        placement?.flush()
        window?.orderOut(sender)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        hideWindow(nil)
        return false
    }
}
