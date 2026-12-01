import AnchorUtilities
import AppKit

/// Keeps recovery levels across a relaunch and targets only the Mac's own panel.
@MainActor
final class BuiltInDisplayBlackoutController {
    static let shared = BuiltInDisplayBlackoutController()

    private struct Levels: Codable {
        var displayUUID: String
        var display: Double
        var keyboard: Float?
        var lunar: Int?
    }

    private let recoveryKey = "BuiltInDisplayBlackout.recoveryLevels"
    private let workspace = UtilityWorkspace.shared
    private(set) var isChanging = false

    private init() {}

    func toggle() {
        guard !isChanging, workspace.captureSystemAction() != nil else { return }
        isChanging = true
        Task {
            defer { isChanging = false }
            if let data = UserDefaults.standard.data(forKey: recoveryKey),
               let levels = try? JSONDecoder().decode(Levels.self, from: data) {
                await restore(levels)
            } else {
                await blackOut()
            }
        }
    }

    private func blackOut() async {
        guard let uuid = displayUUID() else {
            showError("Anchor couldn’t find the built-in display.")
            return
        }

        let lunar = await LunarBuiltInBrightness.read()
        let keyboard = workspace.prepareBuiltInKeyboardBacklightForBlackout()
        guard keyboard != nil || !workspace.hasBuiltInKeyboardBacklight else {
            showError("Anchor couldn’t read the keyboard backlight level.")
            return
        }

        guard let latestDisplay = workspace.builtInDisplayBrightness(),
              (0...1).contains(latestDisplay), displayUUID() == uuid,
              let data = try? JSONEncoder().encode(
                  Levels(displayUUID: uuid, display: latestDisplay, keyboard: keyboard, lunar: lunar)
              )
        else {
            showError("Anchor couldn’t save the brightness levels for recovery.")
            return
        }
        UserDefaults.standard.set(data, forKey: recoveryKey)

        if keyboard != nil, !workspace.setBuiltInKeyboardBacklightForBlackout(0) {
            if restoreKeyboard(keyboard) { UserDefaults.standard.removeObject(forKey: recoveryKey) }
            showError("Anchor couldn’t turn off the keyboard backlight.")
            return
        }
        if lunar != nil { await LunarBuiltInBrightness.set(0) }
        if applyDisplayLevel(0, uuid: uuid) { return }

        if let lunar { await LunarBuiltInBrightness.set(lunar) }
        let keyboardRestored = restoreKeyboard(keyboard)
        let displayRestored = applyDisplayLevel(latestDisplay, uuid: uuid)
        if keyboardRestored && displayRestored {
            UserDefaults.standard.removeObject(forKey: recoveryKey)
        }
        showError("Anchor couldn’t set the built-in screen to zero brightness.")
    }

    private func restore(_ levels: Levels) async {
        guard displayUUID() == levels.displayUUID else {
            showError("Open the MacBook lid and try restoring the display again.")
            return
        }
        if let lunar = levels.lunar { await LunarBuiltInBrightness.set(lunar) }
        let displayRestored = applyDisplayLevel(levels.display, uuid: levels.displayUUID)
        let keyboardRestored = restoreKeyboard(levels.keyboard)
        guard displayRestored && keyboardRestored else {
            showError("Anchor couldn’t restore both brightness levels. Try the shortcut again.")
            return
        }
        UserDefaults.standard.removeObject(forKey: recoveryKey)
    }

    private func restoreKeyboard(_ level: Float?) -> Bool {
        guard let level else { return true }
        return workspace.setBuiltInKeyboardBacklightForBlackout(level)
    }

    private func applyDisplayLevel(_ level: Double, uuid: String) -> Bool {
        guard displayUUID() == uuid else { return false }
        if workspace.builtInDisplayBrightness() == level { return true }
        return workspace.setBuiltInDisplayBrightness(level)
    }

    private func displayUUID() -> String? {
        guard let id = workspace.builtInDisplayBlackoutTarget(),
              let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String?
    }

    private func showError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "Built-in Display Blackout"
        alert.informativeText = message
        alert.runModal()
    }
}
