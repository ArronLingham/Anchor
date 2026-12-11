import AppKit
import ApplicationServices
import Combine
import IOKit.ps

@MainActor
final class DesktopWorkspaceManager: ObservableObject {
    static let shared = DesktopWorkspaceManager()
    static let storageKey = "Anchor.desktopWorkspace.v1"
    private let recentAppsStorageKey = "Anchor.desktopDock.recentApps.v1"
    private let preferences: UserDefaults
    private static let modesEnabledKey = "Anchor.workspaceModes.enabled"
    private static let docksEnabledKey = "Anchor.desktopDocks.enabled"

    @Published var docksEnabled: Bool {
        didSet {
            guard oldValue != docksEnabled else { return }
            preferences.set(docksEnabled, forKey: Self.docksEnabledKey)
            dockSession = UUID()
            if forceShowAllDocks { forceShowAllDocks = false }
            reconcileDocks()
        }
    }
    private(set) var dockSession = UUID()

    @Published var modesEnabled: Bool {
        didSet {
            guard oldValue != modesEnabled else { return }
            preferences.set(modesEnabled, forKey: Self.modesEnabledKey)
            modeSession = UUID()
            cancelEnvironmentCheck()
            syncScreenObservation(hasVisibleDocks: !visibleDocks.isEmpty)
            syncModeObservation()
            if modesEnabled {
                automation.resume()
                manualHold = false
                status = "Choose a mode, or save your current layout."
                scheduleEnvironmentCheck()
            } else {
                cancelModeApply()
                automation = WorkspaceAutomationState()
                manualHold = false
                status = "Workspace Modes are disabled. Changes already made remain in place."
            }
        }
    }

    @Published var configuration: DesktopWorkspaceConfiguration {
        didSet {
            do {
                let data = try JSONEncoder().encode(configuration)
                preferences.set(data, forKey: Self.storageKey)
                if oldValue.docks != configuration.docks { reconcileDocks() }
                if started && (oldValue.automationEnabled != configuration.automationEnabled || oldValue.modes.map(\.rule) != configuration.modes.map(\.rule) || oldValue.modes.map(\.id) != configuration.modes.map(\.id)) {
                    scheduleEnvironmentCheck()
                }
            } catch { status = "Could not save workspace: \(error.localizedDescription)" }
        }
    }
    @Published private(set) var activeModeID: UUID? { didSet { reconcileDocks() } }
    @Published private(set) var forceShowAllDocks = false
    @Published private(set) var applying = false
    @Published var status = "Choose a mode, or save your current layout."
    @Published private(set) var issues: [String] = []
    @Published private(set) var manualHold = false
    @Published private(set) var environment = WorkspaceEnvironment(externalDisplayIDs: [], onAC: false, charging: false)
    @Published private(set) var runningBundleIDs: Set<String> = []
    private var automation = WorkspaceAutomationState()
    private var screenObserver: NSObjectProtocol?
    private var screenObservationID: UUID?
    private var wakeObserver: NSObjectProtocol?
    private var runningAppObservers: [NSObjectProtocol] = []
    private var recentsObserver: NSObjectProtocol?
    private var modeSession = UUID()
    private var powerSource: CFRunLoopSource?
    private var powerObservation: ModePowerObservation?
    private var environmentWork: DispatchWorkItem?
    private var environmentCheckID: UUID?
    private var applyTask: Task<Void, Never>?
    private var shortcutProcess: Process?
    private var dockController: DesktopDockController?
    private var started = false

    private final class ModePowerObservation {
        weak var manager: DesktopWorkspaceManager?
        let session: UUID

        init(manager: DesktopWorkspaceManager, session: UUID) {
            self.manager = manager
            self.session = session
        }
    }

    init(preferences: UserDefaults = .standard) {
        self.preferences = preferences
        modesEnabled = (preferences.object(forKey: Self.modesEnabledKey) as? Bool) ?? true
        docksEnabled = (preferences.object(forKey: Self.docksEnabledKey) as? Bool) ?? true
        if let data = preferences.data(forKey: Self.storageKey) {
            do { configuration = try JSONDecoder().decode(DesktopWorkspaceConfiguration.self, from: data) }
            catch {
                configuration = DesktopWorkspaceConfiguration()
                status = "Saved workspaces could not be read. Your original data is preserved until you edit a workspace."
            }
        } else { configuration = DesktopWorkspaceConfiguration() }
    }

    func start() {
        guard !started else { return }
        started = true
        reconcileDocks()
        syncModeObservation()
        scheduleEnvironmentCheck()
    }

    private var visibleDocks: [DesktopDock] {
        guard docksEnabled else { return [] }
        return configuration.docks.filter { dock in
            forceShowAllDocks || (dock.enabled && (dock.workspaceModeIDs.isEmpty
                || activeModeID.map(dock.workspaceModeIDs.contains) == true))
        }
    }

    private func reconcileDocks() {
        guard started else { return }
        let visible = visibleDocks
        syncScreenObservation(hasVisibleDocks: !visible.isEmpty)
        syncDockObservation(hasVisibleDocks: !visible.isEmpty, wantsRecents: visible.contains(where: \.showsRecentApps))
        if visible.isEmpty {
            dockController?.closeAll()
            dockController = nil
            return
        }
        if dockController == nil { dockController = DesktopDockController(manager: self) }
        dockController?.reconcile(visible: visible)
    }

    private func syncScreenObservation(hasVisibleDocks: Bool) {
        if started && (modesEnabled || hasVisibleDocks) {
            guard screenObserver == nil else { return }
            let id = UUID()
            screenObservationID = id
            screenObserver = observe(.default, NSApplication.didChangeScreenParametersNotification) { [weak self] in
                guard let self, self.screenObservationID == id else { return }
                self.reconcileDocks()
                self.scheduleEnvironmentCheck()
            }
        } else if let screenObserver {
            screenObservationID = nil
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
    }

    private func syncModeObservation() {
        let center = NSWorkspace.shared.notificationCenter
        guard started, modesEnabled else {
            if let wakeObserver { center.removeObserver(wakeObserver) }
            wakeObserver = nil
            if let powerSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), powerSource, .commonModes) }
            powerSource = nil
            powerObservation = nil
            return
        }
        guard wakeObserver == nil else { return }
        let session = modeSession
        wakeObserver = observe(center, NSWorkspace.didWakeNotification) { [weak self] in
            self?.scheduleModeObservation(session: session)
        }
        let observation = ModePowerObservation(manager: self, session: session)
        if let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let observation = Unmanaged<ModePowerObservation>.fromOpaque(context).takeUnretainedValue()
            // This source is installed only on the main run loop.
            MainActor.assumeIsolated {
                observation.manager?.scheduleModeObservation(session: observation.session)
            }
        }, Unmanaged.passUnretained(observation).toOpaque())?.takeRetainedValue() {
            powerObservation = observation
            powerSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
    }

    private func scheduleModeObservation(session: UUID) {
        guard session == modeSession else { return }
        scheduleEnvironmentCheck()
    }

    private func syncDockObservation(hasVisibleDocks: Bool, wantsRecents: Bool) {
        let center = NSWorkspace.shared.notificationCenter
        if hasVisibleDocks {
            if runningAppObservers.isEmpty {
                let session = dockSession
                runningBundleIDs = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
                runningAppObservers = [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification]
                    .map { name in
                        observe(center, name) { [weak self] in
                            guard let self, self.acceptsDockSession(session) else { return }
                            self.refreshRunningApps()
                        }
                    }
            }
        } else {
            for observer in runningAppObservers { center.removeObserver(observer) }
            runningAppObservers.removeAll()
            if !runningBundleIDs.isEmpty { runningBundleIDs.removeAll() }
        }
        if wantsRecents {
            if recentsObserver == nil {
                let session = dockSession
                recentsObserver = observe(center, NSWorkspace.didActivateApplicationNotification) { [weak self] in
                    guard let self, self.acceptsDockSession(session) else { return }
                    self.recordRecentApp()
                }
            }
        } else if let recentsObserver {
            center.removeObserver(recentsObserver)
            self.recentsObserver = nil
        }
    }

    private func recordRecentApp() {
        guard started, visibleDocks.contains(where: \.showsRecentApps),
              let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              let bundleID = app.bundleIdentifier else { return }
        var recent = preferences.stringArray(forKey: recentAppsStorageKey) ?? []
        recent.removeAll { $0 == bundleID }
        recent.insert(bundleID, at: 0)
        preferences.set(Array(recent.prefix(20)), forKey: recentAppsStorageKey)
        reconcileDocks()
    }

    func stop() {
        started = false
        dockSession = UUID()
        modeSession = UUID()
        if forceShowAllDocks { forceShowAllDocks = false }
        cancelModeApply()
        cancelEnvironmentCheck()
        syncScreenObservation(hasVisibleDocks: false)
        syncModeObservation()
        syncDockObservation(hasVisibleDocks: false, wantsRecents: false)
        dockController?.closeAll()
        dockController = nil
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, action: @escaping @MainActor () -> Void) -> NSObjectProtocol {
        center.addObserver(forName: name, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { action() }
        }
    }

    private func refreshRunningApps() {
        let visible = visibleDocks
        guard started, !visible.isEmpty else { return }
        runningBundleIDs = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        if visible.contains(where: \.showsRecentApps) { dockController?.reconcile(visible: visible) }
    }

    func recentApps(for dockID: UUID) -> [WorkspaceApp] {
        guard let dock = configuration.docks.first(where: { $0.id == dockID }) else { return [] }
        let pinned = Set(dock.apps.map(\.bundleID))
        var seen = pinned
        var result = (preferences.stringArray(forKey: recentAppsStorageKey) ?? []).compactMap { bundleID -> WorkspaceApp? in
            guard !seen.contains(bundleID),
                  let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
                  let app = WorkspaceApp(url: url) else { return nil }
            seen.insert(bundleID)
            return app
        }
        let runningApps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            .compactMap { app -> (WorkspaceApp, Date)? in
                guard let workspaceApp = WorkspaceApp(app) else { return nil }
                return (workspaceApp, app.launchDate ?? .distantPast)
            }
            .filter { !seen.contains($0.0.bundleID) }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
        result.append(contentsOf: runningApps)
        return result
    }

    func dockEntries(for id: UUID, includeRecent: Bool) -> [WorkspaceApp] {
        guard let dock = configuration.docks.first(where: { $0.id == id }) else { return [] }
        guard includeRecent else { return dock.apps }
        return dock.apps + recentApps(for: id)
    }

    func toggleShowAllDocks() {
        guard started, docksEnabled else { return }
        forceShowAllDocks.toggle()
        reconcileDocks()
    }

    func acceptsDockSession(_ session: UUID) -> Bool {
        started && docksEnabled && dockSession == session
    }

    func scheduleEnvironmentCheck() {
        guard started, modesEnabled else { return }
        cancelEnvironmentCheck()
        let id = UUID()
        environmentCheckID = id
        let work = DispatchWorkItem { [weak self] in self?.runEnvironmentCheck(id: id) }
        environmentWork = work
        // USB-C power and display changes arrive separately. Wait for the setup to settle.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    private func cancelEnvironmentCheck() {
        environmentCheckID = nil
        environmentWork?.cancel()
        environmentWork = nil
    }

    private func runEnvironmentCheck(id: UUID) {
        guard environmentCheckID == id else { return }
        environmentCheckID = nil
        environmentWork = nil
        evaluateEnvironment()
    }

    private func evaluateEnvironment() {
        guard started, modesEnabled else { return }
        let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let sourceType = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
        let sources = IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef]
        let charging = sources.contains { source in
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any] else { return false }
            return description[kIOPSIsChargingKey] as? Bool ?? false
        }
        let displays = NSScreen.screens.filter {
            guard let number = $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
            return CGDisplayIsBuiltin(number.uint32Value) == 0
        }
        environment = WorkspaceEnvironment(externalDisplayIDs: Set(displays.map { LauncherWidgetProfile.screenID($0) }),
                                           onAC: sourceType == kIOPSACPowerValue, charging: charging)
        guard !applying else { return }
        let next = automation.decide(configuration: configuration, environment: environment)
        manualHold = automation.manualHold
        if let next { apply(next, manually: false) }
    }

    func resumeAutomation() {
        guard modesEnabled else { return }
        automation.resume()
        manualHold = false
        scheduleEnvironmentCheck()
    }

    func apply(_ id: UUID, manually: Bool = true) {
        guard modesEnabled, !applying, let mode = configuration.modes.first(where: { $0.id == id }) else { return }
        if manually { automation.holdManually(); manualHold = true }
        applying = true
        issues = []
        status = "Applying \(mode.name)…"
        applyTask = Task { @MainActor in
            defer {
                applyTask = nil
                applying = false
                scheduleEnvironmentCheck()
            }
            guard !Task.isCancelled else { return }
            var problems: [String] = []
            let required = mode.apps + mode.windows.map(\.app)
            let wanted = Set(required.map(\.bundleID))
            for app in mode.quitApps where !wanted.contains(app.bundleID) && app.bundleID != Bundle.main.bundleIdentifier && app.bundleID != "com.apple.finder" {
                for running in NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID) {
                    if !running.terminate() { problems.append("\(app.name): declined the quit request.") }
                }
            }
            var launched = Set<String>()
            for app in required where launched.insert(app.bundleID).inserted {
                guard !Task.isCancelled else { return }
                let running = NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID)
                if !running.isEmpty {
                    for instance in running { _ = instance.unhide() }
                    continue
                }
                guard let url = app.applicationURL else { problems.append("\(app.name): app is no longer installed."); continue }
                let options = NSWorkspace.OpenConfiguration()
                options.activates = false
                do { _ = try await NSWorkspace.shared.openApplication(at: url, configuration: options) }
                catch { problems.append("\(app.name): could not open (\(error.localizedDescription)).") }
            }
            guard !Task.isCancelled else { return }
            if let volume = mode.volume {
                SystemVolumeController.shared.setVolume(Float(volume))
                if abs(Double(SystemVolumeController.shared.currentVolume) - volume) > 0.08 {
                    problems.append("The current audio device did not accept the saved volume.")
                }
            }
            if let brightness = mode.brightness {
                let builtIn = NSScreen.screens.first {
                    let id = ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
                    return CGDisplayIsBuiltin(id) != 0
                }
                if let builtIn { SystemBrightnessController.shared.setBrightnessImmediate(Float(brightness), for: builtIn) }
                else { problems.append("Built-in display brightness is unavailable in this setup.") }
            }
            if let ids = mode.visibleDockIDs {
                for index in configuration.docks.indices { configuration.docks[index].enabled = ids.contains(configuration.docks[index].id) }
            }
            if !mode.windows.isEmpty {
                if !WorkspaceWindows.permitted { problems.append("Allow Anchor in System Settings → Privacy & Security → Accessibility to arrange windows.") }
                else {
                    var remaining = mode.windows
                    var used: [String: [AXUIElement]] = [:]
                    for _ in 0..<12 {
                        guard !Task.isCancelled else { return }
                        let result = WorkspaceWindows.restore(remaining, used: &used)
                        remaining = result.pending
                        problems += result.issues
                        if remaining.isEmpty { break }
                        try? await Task.sleep(for: .milliseconds(650))
                    }
                    problems += remaining.map { "\($0.app.name): no matching open window. Open its document, then apply again." }
                }
            }
            guard !Task.isCancelled else { return }
            let shortcut = mode.shortcutName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !shortcut.isEmpty {
                status = "Running Shortcut for \(mode.name)…"
                if let error = await runShortcut(shortcut) { problems.append(error) }
            }
            if !mode.quitApps.isEmpty { try? await Task.sleep(for: .milliseconds(400)) }
            guard !Task.isCancelled else { return }
            // A save dialog can keep an app alive even after terminate() accepts the request.
            for app in mode.quitApps where !wanted.contains(app.bundleID) && app.bundleID != Bundle.main.bundleIdentifier && app.bundleID != "com.apple.finder" {
                if !NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID).isEmpty {
                    problems.append("\(app.name) is still open; it may need you to save work.")
                }
            }
            guard !Task.isCancelled else { return }
            activeModeID = mode.id
            issues = Array(Set(problems)).sorted()
            status = issues.isEmpty ? "\(mode.name) applied." : "\(mode.name) applied with \(issues.count) item(s) to review."
        }
    }

    func cancelApply() {
        cancelModeApply()
        status = "Stopped applying. Changes already made remain in place."
    }

    private func cancelModeApply() {
        applyTask?.cancel()
        // AppKit termination can finish before the cancelled task runs again.
        stopShortcutProcess()
    }

    private func stopShortcutProcess() {
        guard let process = shortcutProcess else { return }
        shortcutProcess = nil
        if process.isRunning { process.terminate() }
    }

    private func runShortcut(_ name: String) async -> String? {
        guard !Task.isCancelled else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
        process.arguments = ["run", name]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() }
        catch { return "Could not run Shortcut ‘\(name)’." }
        shortcutProcess = process
        defer { if shortcutProcess === process { shortcutProcess = nil } }
        // No shell interpolation. Bound the wait and keep Anchor responsive while it runs.
        for _ in 0..<240 {
            if Task.isCancelled {
                if shortcutProcess === process { stopShortcutProcess() }
                return "Shortcut canceled."
            }
            if !process.isRunning {
                return process.terminationStatus == 0 ? nil : "Shortcut ‘\(name)’ did not complete successfully."
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        if shortcutProcess === process { stopShortcutProcess() }
        return "Shortcut ‘\(name)’ exceeded two minutes. Check it in Shortcuts."
    }

    func captureLayout(for id: UUID) {
        guard modesEnabled, !applying else { return }
        guard WorkspaceWindows.permitted else {
            WorkspaceWindows.requestAccess()
            status = "Grant Accessibility access, then capture the layout again."
            return
        }
        guard let index = configuration.modes.firstIndex(where: { $0.id == id }) else { return }
        let windows = WorkspaceWindows.capture()
        let apps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            .compactMap(WorkspaceApp.init)
        guard !apps.isEmpty || !windows.isEmpty else { status = "No apps or standard windows found. Existing layout was kept."; return }
        configuration.modes[index].windows = windows
        configuration.modes[index].apps = Array(Dictionary(grouping: apps + windows.map(\.app), by: \.bundleID).values.compactMap(\.first))
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        status = "Saved \(configuration.modes[index].apps.count) apps and \(windows.count) windows for \(configuration.modes[index].name)."
    }

    func chooseApps(_ completion: ([WorkspaceApp]) -> Void) {
        let panel = NSOpenPanel()
        panel.title = "Choose apps"
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.treatsFilePackagesAsDirectories = false
        guard panel.runModal() == .OK else { return }
        completion(panel.urls.compactMap { WorkspaceApp(url: $0) })
    }

    func launch(_ app: WorkspaceApp) {
        guard let url = app.applicationURL else { status = "\(app.name) is no longer installed."; return }
        NSWorkspace.shared.openApplication(at: url, configuration: .init()) { _, error in
            if let error { Task { @MainActor in self.status = error.localizedDescription } }
        }
    }

    func addDockApp(_ app: WorkspaceApp, to id: UUID) {
        guard let index = configuration.docks.firstIndex(where: { $0.id == id }),
              !configuration.docks[index].apps.contains(where: { $0.bundleID == app.bundleID }) else { return }
        configuration.docks[index].apps.append(app)
    }

    func recordDockPosition(_ id: UUID, frame: CGRect) {
        guard let index = configuration.docks.firstIndex(where: { $0.id == id }),
              let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) }) else { return }
        let bounds = screen.visibleFrame.insetBy(dx: 8, dy: 8)
        configuration.docks[index].displayID = LauncherWidgetProfile.screenID(screen)
        configuration.docks[index].x = max(0, min(1, (frame.minX - bounds.minX) / max(1, bounds.width - frame.width)))
        configuration.docks[index].y = max(0, min(1, (frame.minY - bounds.minY) / max(1, bounds.height - frame.height)))
    }
}
