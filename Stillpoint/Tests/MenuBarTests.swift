
// Appended to DeepWorkApp.swift by test-menu-bar.sh, in a separate test bundle.
private enum MenuBarTestFailure: Error { case assertion(String) }

extension ScheduleNotificationManager {
    fileprivate func suppressAuthorizationPromptForTests() { hasRequestedAuthorization = true }
}

extension StillpointAppDelegate {
    private func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw MenuBarTestFailure.assertion(message) }
    }

    private func waitFor(_ condition: () -> Bool, _ message: String) async throws {
        for _ in 0..<150 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw MenuBarTestFailure.assertion(message)
    }

    fileprivate func runMenuBarTests() async throws {
        try await waitFor({ self.workspace?.window != nil }, "Workspace was not initialized")
        guard let workspace, let window = workspace.window, let content = window.contentView,
              let menu = statusItem?.menu else {
            throw MenuBarTestFailure.assertion("Missing workspace or menu bar item")
        }
        try check(Bundle.main.object(forInfoDictionaryKey: "LSUIElement") as? Bool == true, "Missing LSUIElement")
        try check(NSApp.activationPolicy() == .accessory, "App appears as a regular Dock app")
        try check(!window.isVisible, "Workspace appeared on launch")
        try check(statusItem?.isVisible == true, "Menu bar item is hidden")
        try await waitFor({ self.state.webView != nil }, "Hidden workspace did not initialize WebKit")
        let webView = state.webView!
        try await waitFor({ !webView.isLoading && webView.url != nil }, "Hidden WebKit page did not load")
        let loaded = try await webView.evaluateJavaScript("typeof window.stillpointOpenSchedule === 'function'") as? Bool
        try check(loaded == true, "Hidden workspace did not load notification routing")
        try check(!window.isVisible, "Background loading revealed the workspace")
        print("PASS: hidden launch, menu bar item, accessory policy, and background WebKit loading")

        try await waitFor({ FileManager.default.fileExists(atPath: self.state.deepWorkScheduleURL.path) },
                          "Hidden launch did not publish its schedule")
        _ = try await webView.evaluateJavaScript("""
          window.webkit.messageHandlers.scheduleEvents.postMessage([
            {id:'focus-bridge',title:'  Deep WORK 2  ',date:'2000-01-01',start:'09:00',end:'10:00',notes:'Do not share this'},
            {id:'meeting-bridge',title:'Meeting',date:'2000-01-01',start:'11:00',end:'12:00'}
          ]);
          null;
          """)
        try await waitFor({
            let schedule = try? DeepWorkScheduleBridge.read(from: self.state.deepWorkScheduleURL)
            return schedule?.events.count == 1 && schedule?.events.first?.id == "focus-bridge"
        }, "WebKit schedule edits did not reach the Deep Work bridge")
        let shared = try String(contentsOf: state.deepWorkScheduleURL, encoding: .utf8)
        try check(!shared.contains("Do not share"), "Bridge exported event notes")
        _ = try await webView.evaluateJavaScript("window.webkit.messageHandlers.scheduleEvents.postMessage([]); null")
        try await waitFor({ (try? DeepWorkScheduleBridge.read(from: self.state.deepWorkScheduleURL).events.isEmpty) == true },
                          "WebKit event deletion did not clear the shared schedule")
        print("PASS: hidden startup, schedule edits and deletion publish a private Deep Work snapshot")

        func perform(_ title: String) throws {
            guard let item = menu.items.first(where: { $0.title == title }), let action = item.action else {
                throw MenuBarTestFailure.assertion("Missing menu action: \(title)")
            }
            try check(NSApp.sendAction(action, to: item.target, from: item), "Menu action failed: \(title)")
        }

        try perform("Open Stillpoint")
        try await waitFor({ window.isKeyWindow }, "Open did not focus the workspace")
        try check(window.isVisible, "Open did not show the workspace")
        _ = try await webView.evaluateJavaScript("""
          const field = document.createElement('input'); field.id = 'menu-bar-test-input';
          field.style = 'position:fixed;top:50px;left:50px;z-index:9999';
          document.body.appendChild(field); field.focus();
          window.__menuBarTestState = 'unsaved workspace';
          localStorage.setItem('stillpoint-menu-bar-test', 'saved workspace');
          """)
        window.makeFirstResponder(webView)
        let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1,
            windowNumber: window.windowNumber, context: nil, characters: "x", charactersIgnoringModifiers: "x",
            isARepeat: false, keyCode: 7)!
        window.sendEvent(key)
        try await Task.sleep(for: .milliseconds(200))
        let typed = try await webView.evaluateJavaScript("document.getElementById('menu-bar-test-input').value") as? String
        try check(typed == "x", "Typing did not reach the workspace")
        let selectAll = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 1,
            windowNumber: window.windowNumber, context: nil, characters: "a", charactersIgnoringModifiers: "a",
            isARepeat: false, keyCode: 0)!
        try check(NSApp.mainMenu?.performKeyEquivalent(with: selectAll) == true, "Select All shortcut is missing")
        let selected = try await webView.evaluateJavaScript("(() => {const f = document.getElementById('menu-bar-test-input'); return f.selectionEnd - f.selectionStart;})()") as? Int
        try check(selected == 1, "Select All did not reach WebKit")
        print("PASS: Open brings the workspace forward; typing and editing shortcuts work")

        for _ in 0..<3 {
            try perform("Hide Stillpoint")
            try check(!window.isVisible, "Hide left the workspace visible")
            try perform("Open Stillpoint")
            try check(window.isVisible, "Reopen did not show the workspace")
            try check(workspace.window === window && window.contentView === content && state.webView === webView,
                      "Reopen recreated the workspace")
            try check(NSApp.activationPolicy() == .accessory, "Opening restored the Dock icon")
        }
        let preserved = try await webView.evaluateJavaScript("window.__menuBarTestState === 'unsaved workspace' && localStorage.getItem('stillpoint-menu-bar-test') === 'saved workspace' && document.getElementById('menu-bar-test-input').value === 'x'") as? Bool
        try check(preserved == true, "Hiding discarded workspace state")
        let close = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 1,
            windowNumber: window.windowNumber, context: nil, characters: "w", charactersIgnoringModifiers: "w",
            isARepeat: false, keyCode: 13)!
        try check(NSApp.mainMenu?.performKeyEquivalent(with: close) == true, "Command-W shortcut is missing")
        try check(!window.isVisible, "Command-W did not hide the workspace")
        try perform("Open Stillpoint")
        window.performClose(nil)
        try check(!window.isVisible && workspace.window === window, "Closing did not retain a hidden workspace")
        try check(!applicationShouldTerminateAfterLastWindowClosed(NSApp), "Closing would quit Stillpoint")
        _ = applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
        try check(window.isVisible, "Launching the running app did not reopen it")
        window.miniaturize(nil)
        try await Task.sleep(for: .milliseconds(300))
        try perform("Open Stillpoint")
        try await waitFor({ !window.isMiniaturized && window.isVisible }, "Open did not restore a minimized window")
        print("PASS: repeated Open/Hide, retained state, Command-W, close, relaunch, and minimized-window recovery")

        try perform("Hide Stillpoint")
        ScheduleNotificationManager.shared.onOpenSchedule?("2026-12-10", "menu-bar-test-event")
        do {
            try await waitFor({ window.isVisible && self.state.selectedTab == .schedule && self.state.pendingNotification == nil },
                              "Notification route did not reopen and navigate the workspace")
        } catch {
            print("Notification diagnostics: visible=\(window.isVisible), tab=\(state.selectedTab), pending=\(String(describing: state.pendingNotification))")
            let diagnostics = try? await webView.evaluateJavaScript("document.querySelector('.nav button.active')?.dataset.view")
            print("Web navigation:", diagnostics ?? "unavailable")
            throw error
        }
        let scheduleVisible = try await webView.evaluateJavaScript("document.getElementById('schedule-page').style.display === 'block'") as? Bool
        try check(scheduleVisible == true, "Notification route did not display the schedule")
        try check(NSApp.activationPolicy() == .accessory, "Notification route restored the Dock icon")
        print("PASS: notification routing reveals the schedule without a Dock icon")

        try perform("Quit Stillpoint")
        throw MenuBarTestFailure.assertion("Quit did not terminate the app")
    }
}

@main
private enum MenuBarTestMain {
    @MainActor static func main() {
        setbuf(stdout, nil)
        let app = NSApplication.shared
        let previous = NSWorkspace.shared.frontmostApplication
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let delegate = StillpointAppDelegate(deepWorkScheduleURL: directory.appendingPathComponent("DeepWorkSchedule.json"),
                                            placementStore: WindowPlacementStore(url: directory.appendingPathComponent("WindowPlacements.json")))
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        _ = ScheduleNotificationManager.shared
        ScheduleNotificationManager.shared.suppressAuthorizationPromptForTests()
        let observer = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
            object: app, queue: .main) { _ in
                previous?.activate(options: [])
                try? FileManager.default.removeItem(at: directory)
                print("PASS: Quit terminates Stillpoint")
                print("All Stillpoint menu bar integration checks passed")
            }
        Task { @MainActor in
            do {
                try await delegate.runMenuBarTests()
            } catch {
                previous?.activate(options: [])
                print("FAIL:", error)
                exit(1)
            }
        }
        withExtendedLifetime((delegate, observer)) { app.run() }
    }
}
