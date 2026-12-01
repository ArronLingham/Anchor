// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit

/// Everything the quick toggles tab can do. Raw values are storage ids for
/// the user's order and the per-item visibility keys.
enum QuickToggleAction: String, PanelOrderItem, Identifiable {
    // Case order is the default panel order: the appearance switch leads
    // because it is the tab's headline action (issue request).
    case darkMode, keyboardLight, micMute, emptyTrash, ejectDisks, hiddenFiles, desktopIcons,
         lockScreen, displayOff, screenSaver

    var id: String { rawValue }

    var feature: AppFeature {
        self == .micMute ? .micMute : .quickToggles
    }
}

/// The first check is the cancellation boundary: work already started is
/// allowed to report its result and finish any dependent system changes.
enum QuickToggleQueuedWork {
    static func run<Ticket>(ticket: Ticket, accepts: (Ticket) -> Bool,
                    cancelled: () -> Void, work: () -> Void) {
        guard accepts(ticket) else { cancelled(); return }
        work()
    }
}

/// One-click system actions, all on demand: nothing runs, observes or polls
/// while the panel is closed. Each action reports a short-lived state so the
/// row can show progress and the outcome.
final class QuickTogglesService: ObservableObject {
    static let shared = QuickTogglesService()
    private static let availabilityGate = ClipboardPresentationGate()

    /// Feature availability and application exit are independent admission
    /// boundaries, so each request carries both captured generations.
    struct RequestTicket {
        fileprivate let availability: UUID
        fileprivate let exit: UUID
    }
    static func syncAvailability() {
        availabilityGate.update(available: AppFeature.quickToggles.isAvailable)
    }
    static func captureRequest() -> RequestTicket? {
        guard let availability = availabilityGate.capture(currentlyAvailable: AppFeature.quickToggles.isAvailable),
              let exit = FeatureRuntime.shared.systemActions.capture() else { return nil }
        return RequestTicket(availability: availability, exit: exit)
    }
    static func accepts(_ ticket: RequestTicket) -> Bool {
        availabilityGate.accepts(ticket.availability, currentlyAvailable: AppFeature.quickToggles.isAvailable)
            && FeatureRuntime.shared.systemActions.accepts(ticket.exit)
    }
    static func runIfCurrent(_ ticket: RequestTicket?, _ action: () -> Void) {
        guard let ticket, accepts(ticket) else { return }
        action()
    }

    enum RunState: Equatable {
        case running, failed
        /// The action needs an Automation consent the user declined; the row
        /// turns into a permission prompt until the grant shows up.
        case needsPermission
    }

    @Published private(set) var states: [QuickToggleAction: RunState] = [:]

    private let workQueue = DispatchQueue(label: "com.vorssaint.utils.quick-toggles", qos: .userInitiated)

    private init() {}

    func state(for action: QuickToggleAction) -> RunState? {
        states[action]
    }

    // MARK: - Current system state (read on demand, never observed)

    var hiddenFilesShown: Bool {
        finderFlag(QuickTogglesSupport.showAllFilesKey, default: false)
    }

    /// Current system appearance, read from the same WindowServer switch the
    /// toggle flips; nil when the symbol is unavailable.
    var systemAppearanceIsDark: Bool? {
        Self.appearanceTheme?.get()
    }

    var desktopIconsShown: Bool {
        finderFlag(QuickTogglesSupport.createDesktopKey, default: true)
    }

    func ejectableVolumeCount() -> Int {
        Self.ejectableVolumeURLs().count
    }

    // MARK: - Appearance (issue #205)

    /// Flips the system between light and dark mode through the WindowServer,
    /// the same switch System Settings flips: instant, system wide and with
    /// no Automation consent involved. The symbol is resolved lazily and
    /// guarded; without it the row reports the failure instead of crashing.
    func toggleDarkMode() {
        guard let ticket = Self.captureRequest(), beginRun(.darkMode) else { return }
        guard let theme = Self.appearanceTheme else {
            finishRun(.darkMode, state: .failed)
            return
        }
        let next = !theme.get()
        guard Self.accepts(ticket) else { finishRun(.darkMode, state: nil); return }
        guard FeatureRuntime.shared.systemActions.perform(ticket.exit, { theme.set(next) }) != nil else {
            finishRun(.darkMode, state: nil)
            return
        }
        finishRun(.darkMode, state: nil)
    }

    // MARK: - Trash

    /// Asks first (emptying is permanent), then tells the Finder to empty
    /// the Trash. Runs on the main thread up to the confirmation; the Apple
    /// Event goes to the work queue.
    func emptyTrash() {
        guard let ticket = Self.captureRequest(), states[.emptyTrash] != .running else { return }
        let strings = FeatureStrings.quickToggles(L10n.shared.language)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = strings.emptyTrashConfirmTitle
        alert.informativeText = strings.emptyTrashConfirmMessage
        alert.addButton(withTitle: strings.emptyTrashConfirmButton)
        alert.addButton(withTitle: L10n.shared.s.uninstallerCancel)
        let island = NotchService.shared.presentationWindow
        let fromIsland = island?.isVisible == true
            && (NSApp.currentEvent?.window === island || NSApp.keyWindow === island)
        guard NotchIslandAlert.run(alert, above: fromIsland ? island : nil) == .alertFirstButtonReturn else { return }
        runAppleScript(.emptyTrash, target: .finder,
                       source: QuickTogglesSupport.emptyTrashSource, ticket: ticket)
    }

    /// The variant for surfaces that already asked in their own words (the
    /// command bar confirms inline); emptying is still permanent.
    func emptyTrashConfirmed() {
        guard let ticket = Self.captureRequest() else { return }
        runAppleScript(.emptyTrash,
                       target: .finder,
                       source: QuickTogglesSupport.emptyTrashSource, ticket: ticket)
    }

    // MARK: - Finder flags

    /// Writes the Finder preference and restarts the Finder to apply it;
    /// launchd brings it right back with the new value in effect.
    func toggleHiddenFiles() {
        guard let ticket = Self.captureRequest() else { return }
        toggleFinderFlag(.hiddenFiles,
                         key: QuickTogglesSupport.showAllFilesKey,
                         to: !hiddenFilesShown, ticket: ticket)
    }

    func toggleDesktopIcons() {
        guard let ticket = Self.captureRequest() else { return }
        toggleFinderFlag(.desktopIcons,
                         key: QuickTogglesSupport.createDesktopKey,
                         to: !desktopIconsShown, ticket: ticket)
    }

    // MARK: - Disks

    /// Safely ejects every external volume, the on-demand cousin of the disk
    /// monitor's "Eject all". Enumerated fresh on each click, so the action
    /// never keeps a disk list alive.
    func ejectAllDisks() {
        guard let ticket = Self.captureRequest(), beginRun(.ejectDisks) else { return }
        enqueue(.ejectDisks, ticket: ticket) { stillCurrent in
            let volumes = Self.ejectableVolumeURLs()
            guard !volumes.isEmpty else {
                self.finishRun(.ejectDisks, state: nil)
                return
            }
            guard stillCurrent() else { self.finishRun(.ejectDisks, state: nil); return }
            var failures = 0
            for url in volumes {
                // Each eject is an independent system operation. Let one
                // already started finish, but do not start the next after Off.
                guard stillCurrent() else {
                    self.finishRun(.ejectDisks, state: failures == 0 ? nil : .failed)
                    return
                }
                do {
                    guard try FeatureRuntime.shared.systemActions.perform(ticket.exit, {
                        try NSWorkspace.shared.unmountAndEjectDevice(at: url)
                    }) != nil else {
                        self.finishRun(.ejectDisks, state: failures == 0 ? nil : .failed)
                        return
                    }
                } catch {
                    // A drive that carries more than one volume leaves whole on
                    // the first eject, so the ones still on the list are gone
                    // before their turn comes and refuse an eject of their own.
                    // Only a volume that is still mounted really failed.
                    if Self.isMounted(url) { failures += 1 }
                }
            }
            self.finishRun(.ejectDisks, state: failures == 0 ? nil : .failed)
        }
    }

    // MARK: - Screen

    /// The same immediate lock as the system's own shortcut. The symbol is
    /// resolved lazily and guarded; when it is unavailable the screen saver
    /// path stands in (with a password required, it locks too).
    func lockScreen() {
        guard let ticket = Self.captureRequest(), Self.accepts(ticket) else { return }
        if let lock = Self.lockScreenFunction {
            guard Self.accepts(ticket) else { return }
            _ = FeatureRuntime.shared.systemActions.perform(ticket.exit) { lock() }
        } else {
            startScreenSaver(ticket: ticket)
        }
    }

    func turnDisplayOff() {
        guard let ticket = Self.captureRequest(), beginRun(.displayOff) else { return }
        enqueue(.displayOff, ticket: ticket) { _ in
            guard let result = FeatureRuntime.shared.systemActions.perform(ticket.exit, {
                Shell.run("/usr/bin/pmset", ["displaysleepnow"])
            }) else {
                self.finishRun(.displayOff, state: nil)
                return
            }
            self.finishRun(.displayOff, state: result.status == 0 ? nil : .failed)
        }
    }

    func startScreenSaver() {
        guard let ticket = Self.captureRequest() else { return }
        startScreenSaver(ticket: ticket)
    }

    private func startScreenSaver(ticket: RequestTicket) {
        guard Self.accepts(ticket) else { return }
        let url = URL(fileURLWithPath: "/System/Library/CoreServices/ScreenSaverEngine.app")
        _ = FeatureRuntime.shared.systemActions.perform(ticket.exit) {
            NSWorkspace.shared.openApplication(at: url,
                                               configuration: NSWorkspace.OpenConfiguration())
        }
    }

    // MARK: - Permission refresh

    /// Clears a stale "needs permission" mark once the grant shows up in
    /// System Settings, so the row goes back to being clickable. Called when
    /// the list appears; checked off the main thread (the AE check blocks).
    func refreshPermissionStates() {
        let marked = states.filter { $0.value == .needsPermission }.map(\.key)
        guard !marked.isEmpty, let ticket = Self.captureRequest() else { return }
        workQueue.async {
            for action in marked {
                guard Self.accepts(ticket) else { return }
                guard let target = Self.automationTarget(for: action) else { continue }
                if Permissions.automationStatus(for: target) == .granted {
                    DispatchQueue.main.async {
                        guard Self.accepts(ticket) else { return }
                        if self.states[action] == .needsPermission {
                            self.states[action] = nil
                        }
                    }
                }
            }
        }
    }

    // MARK: - Internals

    private func enqueue(_ action: QuickToggleAction, ticket: RequestTicket,
                         work: @escaping (@escaping () -> Bool) -> Void) {
        workQueue.async {
            QuickToggleQueuedWork.run(ticket: ticket, accepts: Self.accepts,
                cancelled: { self.finishRun(action, state: nil) },
                work: { work { Self.accepts(ticket) } })
        }
    }

    private static func automationTarget(for action: QuickToggleAction) -> Permissions.AutomationTarget? {
        switch action {
        case .emptyTrash: return .finder
        default: return nil
        }
    }

    private func runAppleScript(_ action: QuickToggleAction,
                                target: Permissions.AutomationTarget,
                                source: String, ticket: RequestTicket) {
        guard Self.accepts(ticket), beginRun(action) else { return }
        enqueue(action, ticket: ticket) { stillCurrent in
            // Denied consent never re-prompts by itself: surface the grant
            // button instead of a silent failure. Undetermined runs straight
            // into the script, which is what triggers the system prompt.
            let permission = Permissions.automationStatus(for: target)
            guard stillCurrent() else { self.finishRun(action, state: nil); return }
            if permission == .denied {
                self.finishRun(action, state: .needsPermission, resets: false)
                return
            }
            guard let result = FeatureRuntime.shared.systemActions.perform(ticket.exit, {
                AppleScriptRunner.runDetailed(source)
            }) else {
                self.finishRun(action, state: nil)
                return
            }
            if result.ok {
                self.finishRun(action, state: nil)
            } else if QuickTogglesSupport.isPermissionError(result.errorNumber) {
                self.finishRun(action, state: .needsPermission, resets: false)
            } else {
                self.finishRun(action, state: .failed)
            }
        }
    }

    private func toggleFinderFlag(_ action: QuickToggleAction, key: String, to value: Bool, ticket: RequestTicket) {
        guard Self.accepts(ticket), beginRun(action) else { return }
        enqueue(action, ticket: ticket) { _ in
            guard let succeeded = FeatureRuntime.shared.systemActions.perform(ticket.exit, {
                CFPreferencesSetAppValue(key as CFString,
                                         value as CFBoolean,
                                         QuickTogglesSupport.finderDomain as CFString)
                CFPreferencesAppSynchronize(QuickTogglesSupport.finderDomain as CFString)
                return self.restartFinder()
            }) else {
                self.finishRun(action, state: nil)
                return
            }
            self.finishRun(action, state: succeeded ? nil : .failed)
        }
    }

    /// The Finder only reads these preferences at launch, so it has to
    /// restart. When the Finder Automation grant is already in (the Trash
    /// and cut and paste share it), the restart is polite: a regular quit
    /// followed by our own relaunch, which keeps launchd out of it and
    /// avoids its "running in background" churn. Without the grant, or when
    /// the Finder will not quit (an operation in progress), the classic
    /// killall does it; never prompts either way. Work-queue only: the exit
    /// poll blocks.
    private func restartFinder() -> Bool {
        if Permissions.automationStatus(for: .finder) == .granted,
           AppleScriptRunner.runDetailed(QuickTogglesSupport.quitFinderSource).ok,
           waitForFinderExit() {
            let url = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            NSWorkspace.shared.openApplication(at: url, configuration: configuration)
            return true
        }
        return Shell.run("/usr/bin/killall", ["Finder"]).status == 0
    }

    /// A quit Finder stays quit (nothing relaunches it), so the poll only
    /// confirms the exit before the relaunch; a Finder that is still around
    /// after the timeout is busy and falls back to killall.
    private func waitForFinderExit() -> Bool {
        for _ in 0..<30 {
            if Shell.run("/usr/bin/pgrep", ["-x", "Finder"]).status != 0 {
                return true
            }
            usleep(100_000)
        }
        return false
    }

    /// Marks the action as running; a second click while it runs is ignored.
    private func beginRun(_ action: QuickToggleAction) -> Bool {
        guard states[action] != .running else { return false }
        setState(action, .running)
        return true
    }

    /// Success clears the state right away (the row itself is the feedback,
    /// no caption flash); a failure shows briefly, a permission mark stays.
    private func finishRun(_ action: QuickToggleAction, state: RunState?, resets: Bool = true) {
        setState(action, state)
        guard state != nil, resets else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) { [weak self] in
            guard let self, self.states[action] == state else { return }
            self.states[action] = nil
        }
    }

    /// Applies synchronously on the main thread so beginRun's double-click
    /// guard reads the value it just wrote.
    private func setState(_ action: QuickToggleAction, _ state: RunState?) {
        if Thread.isMainThread {
            states[action] = state
        } else {
            DispatchQueue.main.async {
                self.states[action] = state
            }
        }
    }

    private func finderFlag(_ key: String, default defaultValue: Bool) -> Bool {
        let value = CFPreferencesCopyAppValue(key as CFString,
                                              QuickTogglesSupport.finderDomain as CFString)
        return QuickTogglesSupport.finderFlag(value, default: defaultValue)
    }

    private static func ejectableVolumeURLs() -> [URL] {
        let keys: Set<URLResourceKey> = [
            .volumeIsInternalKey, .volumeIsRemovableKey,
            .volumeIsEjectableKey, .volumeIsLocalKey,
            .volumeIsRootFileSystemKey,
            .volumeNameKey,
            .volumeLocalizedNameKey,
            .volumeUUIDStringKey,
        ]
        guard let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: Array(keys),
            options: [.skipHiddenVolumes]) else { return [] }
        let excludedList = UtilityPreferences.standard.stringArray(forKey: DefaultsKey.diskEjectExcludedVolumes) ?? []
        let excludedSet = Set(excludedList.map { $0.lowercased() })
        return urls.filter { url in
            guard let values = try? url.resourceValues(forKeys: keys) else { return false }
            // A volume with no bus of its own, a mounted image for one, states
            // no internal flag at all, so only a stated internal bus counts as
            // internal. The local flag stays strict: a volume that will not say
            // it is local is left alone. The volume the Mac started from falls
            // back to its mount point, so a missing flag cannot expose it.
            let name = values.volumeLocalizedName ?? values.volumeName ?? url.lastPathComponent
            return QuickTogglesSupport.shouldOfferEject(isInternal: values.volumeIsInternal ?? false,
                                                        isRemovable: values.volumeIsRemovable ?? false,
                                                        isEjectable: values.volumeIsEjectable ?? false,
                                                        isLocal: values.volumeIsLocal ?? false,
                                                        isRootFileSystem: values.volumeIsRootFileSystem
                                                            ?? (url.path == "/"),
                                                        volumeName: name,
                                                        volumeUUID: values.volumeUUIDString,
                                                        mountPath: url.path,
                                                        excludedVolumes: excludedSet)
        }
    }

    /// Whether a volume is still on the mount table, asked only after an eject
    /// reported a problem. A list we cannot read answers yes, so a real failure
    /// is never swallowed.
    private static func isMounted(_ url: URL) -> Bool {
        guard let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil,
                                                               options: []) else { return true }
        return urls.contains { $0.path == url.path }
    }

    /// SACLockScreenImmediate from the login framework, resolved once and
    /// guarded: a missing symbol just means the screen saver fallback.
    private static let lockScreenFunction: (@convention(c) () -> Int32)? = {
        let path = "/System/Library/PrivateFrameworks/login.framework/login"
        guard let handle = dlopen(path, RTLD_LAZY),
              let symbol = dlsym(handle, "SACLockScreenImmediate") else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) () -> Int32).self)
    }()

    private typealias AppearanceGet = @convention(c) () -> Bool
    private typealias AppearanceSet = @convention(c) (Bool) -> Void

    /// The WindowServer's appearance switch (SkyLight), resolved once and
    /// guarded like the lock above. Stable across many macOS releases; if it
    /// ever leaves, toggleDarkMode degrades to a visible failure.
    private static let appearanceTheme: (get: AppearanceGet, set: AppearanceSet)? = {
        let path = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
        guard let handle = dlopen(path, RTLD_LAZY),
              let getSymbol = dlsym(handle, "SLSGetAppearanceThemeLegacy"),
              let setSymbol = dlsym(handle, "SLSSetAppearanceThemeLegacy") else { return nil }
        return (unsafeBitCast(getSymbol, to: AppearanceGet.self),
                unsafeBitCast(setSymbol, to: AppearanceSet.self))
    }()
}
