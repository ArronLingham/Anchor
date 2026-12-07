import AnchorUtilities
import AppKit
import Defaults
import KeyboardShortcuts

@MainActor
final class BuiltInDisplayBlackoutController {
    static let shared = BuiltInDisplayBlackoutController()

    private struct Levels: Codable {
        var displayUUID: String
        var display: Double?
        var keyboard: Float?
        var lunar: Int?
        var external: [String]?
        var placement: [ExternalMonitorController.BlackoutPlacement]?
        var restoring: Bool?
    }

    private let recoveryKey = "BuiltInDisplayBlackout.recoveryLevels"
    private let workspace = UtilityWorkspace.shared
    private let monitors = ExternalMonitorController.shared
    private var screenObserver: NSObjectProtocol?
    private(set) var isChanging = false

    private init() {}

    var hasRecovery: Bool { UserDefaults.standard.data(forKey: recoveryKey) != nil }

    var requiresRecoveryBeforeQuit: Bool {
        if isChanging { return true }
        guard let levels = savedLevels else { return false }
        return levels.restoring != true || (workspace.builtInDisplayBrightness() ?? 0) == 0
    }

    func updateShortcutMonitoring() {
        KeyboardShortcuts.isEnabled = Defaults[.enableShortcuts] || hasRecovery
    }

    private var savedLevels: Levels? {
        guard let data = UserDefaults.standard.data(forKey: recoveryKey) else { return nil }
        return try? JSONDecoder().decode(Levels.self, from: data)
    }

    func startRecovery() {
        guard screenObserver == nil else { return }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.savedLevels?.restoring == true else { return }
                self.restoreForSafety()
            }
        }
        guard var levels = savedLevels else { return }
        // Older versions left a recovery record after the user brightened
        // the panel manually. Preserve those visible levels on first launch.
        if levels.external == nil, levels.restoring == nil,
           let current = workspace.builtInDisplayBrightness(), current > 0.025 {
            levels.display = nil
            levels.lunar = nil
            if let keyboard = workspace.prepareBuiltInKeyboardBacklightForBlackout(), keyboard > 0 {
                levels.keyboard = nil
            }
        }
        run { await self.restore(levels, reportFailure: false) }
    }

    func restoreForSafety() {
        guard !isChanging, let levels = savedLevels else { return }
        run { await self.restore(levels, reportFailure: false) }
    }

    func toggle() {
        guard !isChanging else { return }
        if let levels = savedLevels {
            run { await self.restore(levels) }
        } else {
            guard !hasRecovery else {
                showError("Anchor couldn’t read the saved recovery levels. Use the brightness-up key and reconnect your monitor cable.")
                return
            }
            guard workspace.captureSystemAction() != nil else { return }
            guard Defaults[.enableShortcuts], KeyboardShortcuts.getShortcut(for: .toggleBuiltInDisplayBlackout) != nil else {
                showError("Assign and enable the Blackout shortcut before turning all displays off.")
                return
            }
            run { await self.blackOut() }
        }
    }

    private func run(_ operation: @escaping @MainActor () async -> Void) {
        isChanging = true
        Task {
            defer { isChanging = false }
            await operation()
        }
    }

    private func save(_ levels: Levels) -> Bool {
        guard let data = try? JSONEncoder().encode(levels) else { return false }
        UserDefaults.standard.set(data, forKey: recoveryKey)
        return true
    }

    private func blackOut() async {
        let lunar = await LunarBuiltInBrightness.read()
        guard let uuid = displayUUID(), let external = monitors.blackoutTargets(),
              let display = workspace.builtInDisplayBrightness(), (0...1).contains(display) else {
            showError("Anchor couldn’t confirm the built-in display and external monitor connections. Open the MacBook lid and try again.")
            return
        }
        let keyboard = workspace.prepareBuiltInKeyboardBacklightForBlackout()
        guard keyboard != nil || !workspace.hasBuiltInKeyboardBacklight else {
            showError("Anchor couldn’t read the keyboard backlight level.")
            return
        }
        let levels = Levels(displayUUID: uuid, display: display, keyboard: keyboard,
                            lunar: lunar, external: external, placement: monitors.blackoutPlacement())
        guard save(levels), UserDefaults.standard.synchronize() else {
            UserDefaults.standard.removeObject(forKey: recoveryKey)
            showError("Anchor couldn’t save the recovery levels.")
            return
        }

        // Keep the built-in panel visible until every external output is
        // disconnected and the keyboard is dark. A partial failure rolls back.
        let stillConnected = await monitors.setBlackoutConnection(external, enabled: false)
        if stillConnected.isEmpty, restoreKeyboard(keyboard == nil ? nil : 0) {
            if lunar != nil { await LunarBuiltInBrightness.set(0) }
            // Lunar may impose its own minimum. Confirm the hardware level directly.
            if monitors.blackoutTargets() == [], applyDisplayLevel(0, uuid: uuid) { return }
        }
        await restore(levels, reportFailure: false)
        showError(hasRecovery
            ? "Blackout was interrupted. Try the shortcut again to finish restoring your displays."
            : "Anchor couldn’t complete Blackout and restored the previous display state.")
    }

    private func restore(_ saved: Levels, reportFailure: Bool = true) async {
        var levels = saved
        levels.restoring = true
        _ = save(levels)
        if let display = levels.display, display > 0, applyDisplayLevel(display, uuid: levels.displayUUID) {
            levels.display = nil
        }
        if restoreKeyboard(levels.keyboard) { levels.keyboard = nil }
        // Restore an illuminated local screen before waiting on an absent monitor or integration.
        if levels.display == 0 {
            _ = applyDisplayLevel(0.15, uuid: levels.displayUUID)
        }
        if let lunar = levels.lunar {
            let restored = await LunarBuiltInBrightness.set(lunar)
            if restored || !LunarBuiltInBrightness.isRunning { levels.lunar = nil }
            // Lunar can change the same backlight. The saved hardware level wins.
            if let display = saved.display {
                if display == 0 {
                    _ = applyDisplayLevel(0.15, uuid: levels.displayUUID)
                } else {
                    levels.display = applyDisplayLevel(display, uuid: levels.displayUUID) ? nil : display
                }
            }
        }
        if let external = levels.external {
            levels.external = await monitors.setBlackoutConnection(external, enabled: true)
            if levels.external?.isEmpty == true, let placement = levels.placement {
                monitors.restoreBlackoutPlacement(placement)
                levels.placement = nil
            }
        }
        if levels.display == 0, levels.external?.isEmpty != false {
            let safeLevel = saved.external?.isEmpty == false ? 0.0 : 0.15
            if applyDisplayLevel(safeLevel, uuid: levels.displayUUID) { levels.display = nil }
        }

        if levels.display == nil, levels.keyboard == nil, levels.lunar == nil, levels.external?.isEmpty != false {
            UserDefaults.standard.removeObject(forKey: recoveryKey)
            updateShortcutMonitoring()
        } else {
            _ = save(levels)
            if reportFailure {
                showError("Some devices couldn’t be restored yet. Open the lid or reconnect the monitor cable, then try the Blackout shortcut again.")
            }
        }
    }

    private func restoreKeyboard(_ level: Float?) -> Bool {
        guard let level else { return true }
        return workspace.setBuiltInKeyboardBacklightForBlackout(level)
    }

    private func applyDisplayLevel(_ level: Double, uuid: String) -> Bool {
        guard displayUUID() == uuid else { return false }
        if workspace.builtInDisplayBrightness() == level { return true }
        guard workspace.setBuiltInDisplayBrightness(level),
              let actual = workspace.builtInDisplayBrightness() else { return false }
        return level == 0 ? actual == 0 : abs(actual - level) < 0.025
    }

    private func displayUUID() -> String? {
        guard let id = workspace.builtInDisplayBlackoutTarget(),
              let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }

    private func showError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "Blackout Mode"
        alert.informativeText = message
        alert.runModal()
    }
}
