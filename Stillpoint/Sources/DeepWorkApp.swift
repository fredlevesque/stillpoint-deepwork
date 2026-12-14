import SwiftUI
import WebKit
import Combine
import AppKit
@preconcurrency import UserNotifications

// WebKit draws the content over the same AppKit surface as the Messages panel.
@MainActor
private enum StillpointAppearance {
    static let symbols: [String: String] = {
        var result: [String: String] = [:]
        for name in ["calendar", "checklist", "list.bullet", "sun.horizon"] {
            let configuration = NSImage.SymbolConfiguration(pointSize: 24, weight: .bold)
            guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                    .withSymbolConfiguration(configuration),
                  let tiff = symbol.tiffRepresentation,
                  let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { continue }
            result["--symbol-" + name.replacingOccurrences(of: ".", with: "-")] =
                "url(data:image/png;base64," + png.base64EncodedString() + ")"
        }
        return result
    }()

    static func script() -> String {
        var values = symbols
        let colors: [String: NSColor] = [
            "--ink": .labelColor, "--muted": .secondaryLabelColor, "--line": .separatorColor,
            "--accent": .controlAccentColor, "--fill": .secondarySystemFill,
            "--field-fill": .tertiarySystemFill, "--panel": .windowBackgroundColor
        ]
        let appearance = NSAppearance(named: .darkAqua)!
        appearance.performAsCurrentDrawingAppearance {
            for (name, color) in colors {
                guard let rgb = color.usingColorSpace(.sRGB) else { continue }
                let components = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent]
                    .map { String(Int(($0 * 255).rounded())) }
                values[name] = "rgba(" + components.joined(separator: ",") + ",\(rgb.alphaComponent))"
            }
        }
        let json = String(decoding: try! JSONEncoder().encode(values), as: UTF8.self)
        return """
        (() => {
          const apply = () => {
            const root = document.documentElement;
            root.classList.add('native-app');
            for (const [name, value] of Object.entries(\(json))) root.style.setProperty(name, value);
          };
          if (document.documentElement) apply();
          else document.addEventListener('DOMContentLoaded', apply, {once: true});
        })()
        """
    }
}

private enum WorkspaceTab: String, CaseIterable, Identifiable {
    case today = "home"
    case objectives
    case schedule
    case ritual

    var id: String { rawValue }
    var title: String {
        switch self {
        case .today: "Today"
        case .schedule: "Schedule"
        case .objectives: "Goals & Tasks"
        case .ritual: "Shutdown"
        }
    }
    var symbol: String {
        switch self {
        case .today: "circle.grid.2x2"
        case .schedule: "calendar"
        case .objectives: "checklist"
        case .ritual: "sun.horizon"
        }
    }
}

private struct ScheduleDestination: Equatable {
    let date: String
    let eventID: String
}

private struct ScheduledEvent {
    let id: String
    let title: String
    let date: String
    let start: String
    let end: String
    let notes: String
    let repeatsDaily: Bool

    init?(dictionary: [String: Any]) {
        guard let id = dictionary["id"] as? String,
              let title = dictionary["title"] as? String,
              let date = dictionary["date"] as? String,
              let start = dictionary["start"] as? String,
              let end = dictionary["end"] as? String else { return nil }
        self.id = id
        self.title = title
        self.date = date
        self.start = start
        self.end = end
        notes = dictionary["notes"] as? String ?? ""
        repeatsDaily = dictionary["repeatDaily"] as? Bool ?? false
    }
}

@MainActor
private final class ScheduleNotificationManager: NSObject, @preconcurrency UNUserNotificationCenterDelegate {
    static let shared = ScheduleNotificationManager()

    private let center = UNUserNotificationCenter.current()
    private let identifierPrefix = "local.stillpoint.schedule."
    private var events: [ScheduledEvent] = []
    private var hasRequestedAuthorization = false
    private let timerNotificationID = "local.stillpoint.timer.countdown"
    private var timerGeneration = 0
    private var queuedDestination: (String, String)?
    private(set) var latestStatus = "checking"
    var statusObserver: ((String) -> Void)?
    var onOpenSchedule: ((String, String) -> Void)? {
        didSet {
            guard let queuedDestination, let onOpenSchedule else { return }
            self.queuedDestination = nil
            onOpenSchedule(queuedDestination.0, queuedDestination.1)
        }
    }

    private override init() {
        super.init()
        center.delegate = self
    }

    func updateEvents(_ dictionaries: [[String: Any]]) {
        events = dictionaries.compactMap(ScheduledEvent.init(dictionary:))
        guard !events.isEmpty else {
            removeScheduledNotifications()
            refreshStatus()
            return
        }
        center.getNotificationSettings { [weak self] settings in
            guard let self else { return }
            if settings.authorizationStatus == .notDetermined {
                Task { @MainActor in
                    guard !self.hasRequestedAuthorization else { return }
                    self.hasRequestedAuthorization = true
                    do {
                        let granted = try await self.center.requestAuthorization(options: [.alert])
                        let refreshed = await self.center.notificationSettings()
                        self.publishStatus(refreshed)
                        if granted { self.replaceScheduledNotifications() }
                    } catch {
                        self.publishStatus("denied")
                    }
                }
                return
            }
            Task { @MainActor in
                self.publishStatus(settings)
                if settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional {
                    self.replaceScheduledNotifications()
                } else {
                    self.removeScheduledNotifications()
                }
            }
        }
    }

    func refreshStatus() {
        center.getNotificationSettings { [weak self] settings in
            guard let self else { return }
            Task { @MainActor in self.publishStatus(settings) }
        }
    }

    private func publishStatus(_ settings: UNNotificationSettings) {
        if settings.authorizationStatus == .denied || settings.alertSetting == .disabled {
            latestStatus = "denied"
        } else if settings.alertStyle == .alert {
            latestStatus = "persistent"
        } else {
            latestStatus = "temporary"
        }
        statusObserver?(latestStatus)
    }

    private func publishStatus(_ status: String) {
        latestStatus = status
        statusObserver?(latestStatus)
    }

    private func replaceScheduledNotifications() {
        let prefix = identifierPrefix
        center.getPendingNotificationRequests { [weak self] requests in
            let pendingIDs = requests.map(\.identifier).filter { $0.hasPrefix(prefix) }
            Task { @MainActor in
                guard let self else { return }
                self.center.removePendingNotificationRequests(withIdentifiers: pendingIDs)
                self.events.forEach(self.schedule)
            }
        }
    }

    private func removeScheduledNotifications() {
        let prefix = identifierPrefix
        center.getPendingNotificationRequests { [weak self] requests in
            let ids = requests.map(\.identifier).filter { $0.hasPrefix(prefix) }
            Task { @MainActor in
                self?.center.removePendingNotificationRequests(withIdentifiers: ids)
            }
        }
    }

    private func schedule(_ event: ScheduledEvent) {
        let calendar = Calendar.current
        let dateParts = event.date.split(separator: "-").compactMap { Int($0) }
        let timeParts = event.start.split(separator: ":").compactMap { Int($0) }
        guard dateParts.count == 3, timeParts.count == 2 else { return }

        var components = DateComponents()
        components.calendar = calendar
        components.timeZone = .current
        components.hour = timeParts[0]
        components.minute = timeParts[1]
        var dayComponents = DateComponents()
        dayComponents.year = dateParts[0]
        dayComponents.month = dateParts[1]
        dayComponents.day = dateParts[2]
        guard let eventDay = calendar.date(from: dayComponents) else { return }
        let shouldRepeat = event.repeatsDaily && calendar.startOfDay(for: eventDay) <= calendar.startOfDay(for: Date())

        if shouldRepeat {
            components.year = nil
            components.month = nil
            components.day = nil
        } else {
            components.year = dateParts[0]
            components.month = dateParts[1]
            components.day = dateParts[2]
        }
        guard let fireDate = calendar.date(from: components), shouldRepeat || fireDate > Date() else { return }

        let content = UNMutableNotificationContent()
        content.title = "Time for: \(event.title)"
        content.body = "\(displayTime(event.start))–\(displayTime(event.end))" + (event.notes.isEmpty ? "" : " · \(event.notes)")
        content.userInfo = ["eventID": event.id, "date": event.date, "repeatsDaily": shouldRepeat]
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: shouldRepeat)
        center.add(UNNotificationRequest(identifier: identifierPrefix + event.id, content: content, trigger: trigger))
    }

    func updateTimerAlarm(_ payload: [String: Any], status: @escaping (String) -> Void) {
        timerGeneration += 1
        let generation = timerGeneration
        guard let alarmID = payload["id"] as? String, !alarmID.isEmpty else { return }
        let notificationID = timerNotificationID + "." + alarmID
        center.removePendingNotificationRequests(withIdentifiers: [notificationID])
        guard let deadline = payload["deadline"] as? Double, let title = payload["title"] as? String else { return }
        Task { @MainActor in
            do {
                let granted = try await center.requestAuthorization(options: [.alert, .sound])
                let settings = await center.notificationSettings()
                guard timerGeneration == generation else { return }
                guard granted && settings.alertSetting == .enabled else { status("denied"); return }
                let interval = deadline / 1000 - Date().timeIntervalSince1970
                guard interval > 0 else { status("expired"); return }
                let content = UNMutableNotificationContent()
                content.title = "Timer finished"
                content.body = title
                content.sound = .default
                let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, interval), repeats: false)
                try await center.add(UNNotificationRequest(identifier: notificationID, content: content, trigger: trigger))
                if timerGeneration != generation { center.removePendingNotificationRequests(withIdentifiers: [notificationID]); return }
                status(settings.soundSetting == .enabled ? "ready" : "sound-disabled")
            } catch {
                if timerGeneration == generation { status("error") }
            }
        }
    }

    private func localDateKey(_ date: Date) -> String {
        let components = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", components.year ?? 0, components.month ?? 0, components.day ?? 0)
    }

    private func displayTime(_ value: String) -> String {
        let parts = value.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2 else { return value }
        let hour = parts[0] % 12 == 0 ? 12 : parts[0] % 12
        let minute = parts[1] == 0 ? "" : ":\(String(format: "%02d", parts[1]))"
        let suffix = parts[0] < 12 ? "AM" : "PM"
        return "\(hour)\(minute) \(suffix)"
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler(notification.request.identifier.hasPrefix(timerNotificationID + ".") ? [.banner, .list, .sound] : [.banner, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        if let eventID = info["eventID"] as? String {
            let repeatsDaily = info["repeatsDaily"] as? Bool ?? false
            let date = repeatsDaily ? localDateKey(response.notification.date) : (info["date"] as? String ?? "")
            if let onOpenSchedule {
                onOpenSchedule(date, eventID)
            } else {
                queuedDestination = (date, eventID)
            }
        }
        completionHandler()
    }
}

@main
enum DeepWorkApp {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = StillpointAppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        if let iconURL = Bundle.main.url(forResource: "Stillpoint", withExtension: "icns"),
           let icon = NSImage(contentsOf: iconURL) {
            app.applicationIconImage = icon
        }
        _ = ScheduleNotificationManager.shared
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}

@MainActor
private final class StillpointAppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private let state: DeepWorkState
    private let placementStore: WindowPlacementStore
    private var workspace: StillpointWindowController?

    init(deepWorkScheduleURL: URL = DeepWorkScheduleBridge.defaultURL,
         placementStore: WindowPlacementStore? = nil) {
        state = DeepWorkState(deepWorkScheduleURL: deepWorkScheduleURL)
        self.placementStore = placementStore ?? .stillpoint
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Construct the workspace without ordering it onscreen. WebKit still loads
        // saved events and schedules notifications before the first Open action.
        let content = NSHostingView(rootView: DeepWorkWindow(state: state)
            .frame(minWidth: 780, minHeight: 620))
        workspace = StillpointWindowController(contentView: content, placementStore: placementStore)
        installMainMenu()

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "circle.grid.2x2", accessibilityDescription: "Stillpoint")
        item.button?.image?.isTemplate = true
        item.button?.toolTip = "Stillpoint"

        let menu = NSMenu()
        let open = NSMenuItem(title: "Open Stillpoint", action: #selector(openStillpoint), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        let hide = NSMenuItem(title: "Hide Stillpoint", action: #selector(hideStillpoint), keyEquivalent: "")
        hide.target = self
        menu.addItem(hide)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Stillpoint", action: #selector(quitStillpoint), keyEquivalent: "")
        quit.target = self
        menu.addItem(quit)
        item.menu = menu
        statusItem = item

        ScheduleNotificationManager.shared.onOpenSchedule = { [weak self] date, eventID in
            guard let self else { return }
            self.state.selectedTab = .schedule
            self.state.pendingNotification = ScheduleDestination(date: date, eventID: eventID)
            self.openStillpoint()
        }
    }

    // Accessory apps still need a main menu for standard keyboard shortcuts,
    // including WebKit's editing commands, even though it isn't shown onscreen.
    private func installMainMenu() {
        let menu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "Stillpoint")
        let hide = appMenu.addItem(withTitle: "Hide Stillpoint", action: #selector(hideStillpoint), keyEquivalent: "h")
        hide.target = self
        let close = appMenu.addItem(withTitle: "Close Window", action: #selector(hideStillpoint), keyEquivalent: "w")
        close.target = self
        appMenu.addItem(.separator())
        let quit = appMenu.addItem(withTitle: "Quit Stillpoint", action: #selector(quitStillpoint), keyEquivalent: "q")
        quit.target = self
        appItem.submenu = appMenu
        menu.addItem(appItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        menu.addItem(editItem)
        NSApp.mainMenu = menu
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openStillpoint()
        return false
    }

    @objc private func openStillpoint() {
        workspace?.showWindow(nil)
    }

    @objc private func hideStillpoint() {
        workspace?.hideWindow(nil)
    }

    @objc private func quitStillpoint() {
        NSApp.terminate(nil)
    }
}

private struct DeepWorkWindow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var state: DeepWorkState

    var body: some View {
        ZStack(alignment: .bottom) {
            DeepWorkWebView(state: state)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()

            FloatingNavigation(selection: state.selectedTab, onSelect: select)
                .padding(.bottom, 14)
        }
        .preferredColorScheme(.dark)
        .toolbarBackground(.hidden, for: .windowToolbar)
    }

    private func select(_ tab: WorkspaceTab) {
        if reduceMotion {
            state.selectedTab = tab
        } else {
            withAnimation(.snappy(duration: 0.22)) { state.selectedTab = tab }
        }
        let script = "document.querySelector('.nav button[data-view=\(tab.rawValue)]')?.click();"
        state.webView?.evaluateJavaScript(script)
    }
}

private final class DeepWorkState: ObservableObject {
    let deepWorkScheduleURL: URL
    @Published var selectedTab: WorkspaceTab = .today
    @Published var webView: WKWebView?
    @Published var pendingNotification: ScheduleDestination?

    init(deepWorkScheduleURL: URL = DeepWorkScheduleBridge.defaultURL) {
        self.deepWorkScheduleURL = deepWorkScheduleURL
    }
}

private struct FloatingNavigation: View {
    let selection: WorkspaceTab
    let onSelect: (WorkspaceTab) -> Void

    var body: some View {
        HStack(spacing: 4) {
            ForEach(WorkspaceTab.allCases) { tab in
                Button { onSelect(tab) } label: {
                    Label(tab.title, systemImage: tab.symbol)
                        .font(.system(size: 12, weight: selection == tab ? .semibold : .medium))
                        .foregroundStyle(selection == tab ? Color.primary : Color.secondary)
                        .padding(.horizontal, 11)
                        .frame(height: 30)
                        .background {
                            if selection == tab {
                                Capsule().fill(Color(nsColor: .secondarySystemFill))
                                    .overlay(Capsule().strokeBorder(Color.accentColor, lineWidth: 2))
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == tab ? .isSelected : [])
            }
        }
        .accessibilityLabel("Main navigation")
    }
}


private struct DeepWorkWebView: NSViewRepresentable {
    @ObservedObject var state: DeepWorkState

    func makeCoordinator() -> Coordinator {
        Coordinator(state: state)
    }

    func makeNSView(context: Context) -> StillpointWindowContentView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.userContentController.addUserScript(WKUserScript(
            source: StillpointAppearance.script(),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        configuration.userContentController.add(context.coordinator, name: "navSelection")
        configuration.userContentController.add(context.coordinator, name: "scheduleEvents")
        configuration.userContentController.add(context.coordinator, name: "timerAlarm")
        let pageView = WKWebView(frame: .zero, configuration: configuration)
        context.coordinator.webView = pageView
        pageView.navigationDelegate = context.coordinator
        if let page = Bundle.main.url(forResource: "index", withExtension: "html"),
           let html = try? String(contentsOf: page, encoding: .utf8) {
            pageView.loadHTMLString(html, baseURL: URL(string: "http://localhost")!)
        }
        let container = StillpointWindowContentView(webView: pageView) { [weak pageView] in
            pageView?.evaluateJavaScript(StillpointAppearance.script())
        }
        DispatchQueue.main.async { state.webView = pageView }
        return container
    }

    func updateNSView(_ nsView: StillpointWindowContentView, context: Context) {
        context.coordinator.deliverPendingNotification(in: nsView.webView)
    }

    static func dismantleNSView(_ nsView: StillpointWindowContentView, coordinator: Coordinator) {
        nsView.webView.configuration.userContentController.removeScriptMessageHandler(forName: "navSelection")
        nsView.webView.configuration.userContentController.removeScriptMessageHandler(forName: "scheduleEvents")
        nsView.webView.configuration.userContentController.removeScriptMessageHandler(forName: "timerAlarm")
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        private weak var state: DeepWorkState?
        weak var webView: WKWebView?
        private var pageIsReady = false

        init(state: DeepWorkState) {
            self.state = state
            super.init()
            ScheduleNotificationManager.shared.statusObserver = { [weak self] status in
                self?.showNotificationStatus(status)
            }
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "timerAlarm", let payload = message.body as? [String: Any] {
                Task { @MainActor [weak self] in
                    ScheduleNotificationManager.shared.updateTimerAlarm(payload) { [weak self] status in
                        self?.webView?.evaluateJavaScript("window.stillpointTimerAlarmStatus?.('\(status)')")
                    }
                }
                return
            }
            if message.name == "scheduleEvents", let events = message.body as? [[String: Any]] {
                guard let scheduleURL = state?.deepWorkScheduleURL else { return }
                Task { @MainActor in
                    do { try DeepWorkScheduleBridge.publish(events, to: scheduleURL) }
                    catch { NSLog("Stillpoint could not share its Deep Work schedule: %@", error.localizedDescription) }
                    ScheduleNotificationManager.shared.updateEvents(events)
                }
                return
            }
            guard message.name == "navSelection",
                  let value = message.body as? String,
                  let tab = WorkspaceTab(rawValue: value) else { return }
            DispatchQueue.main.async { self.state?.selectedTab = tab }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            webView.evaluateJavaScript(StillpointAppearance.script())
            pageIsReady = true
            showNotificationStatus(ScheduleNotificationManager.shared.latestStatus)
            ScheduleNotificationManager.shared.refreshStatus()
            deliverPendingNotification(in: webView)
        }

        func deliverPendingNotification(in webView: WKWebView) {
            guard pageIsReady, let destination = state?.pendingNotification,
                  let dateData = try? JSONEncoder().encode(destination.date),
                  let eventData = try? JSONEncoder().encode(destination.eventID),
                  let dateLiteral = String(data: dateData, encoding: .utf8),
                  let eventLiteral = String(data: eventData, encoding: .utf8) else { return }
            webView.evaluateJavaScript("window.stillpointOpenSchedule?.(\(dateLiteral),\(eventLiteral))") { _, error in
                guard error == nil else { return }
                DispatchQueue.main.async {
                    if self.state?.pendingNotification == destination {
                        self.state?.pendingNotification = nil
                    }
                }
            }
        }

        private func showNotificationStatus(_ status: String) {
            guard pageIsReady, let webView,
                  let data = try? JSONEncoder().encode(status),
                  let literal = String(data: data, encoding: .utf8) else { return }
            webView.evaluateJavaScript("window.stillpointNotificationStatus?.(\(literal))")
        }
    }
}
