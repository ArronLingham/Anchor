import Foundation
import CoreGraphics

// Standalone fixtures use a private preference suite and an in-memory radio.
enum UtilityPreferences {
    static let standard = UserDefaults(suiteName: "anchor.unused-fixture-defaults")!
}
enum AppFeature {
    case bluetoothSleep, finderRename
    var isAvailable: Bool { false }
}
enum DefaultsKey {
    static let finderRenameEnabled = "rename-enabled"
    static let finderRenameShortcut = "rename-shortcut"
    static let bluetoothSleepEnabled = "enabled"
    static let bluetoothSleepRestoreOnWake = "restore"
    static let bluetoothSleepRestorePending = "pending"
}
final class UtilityWorkspace {
    static let shared = UtilityWorkspace()
    func prepareOwnership() {}
}
struct GlobalShortcut: Equatable {
    let keyCode: Int64
    static let finderRenameDefault = Self(keyCode: 36)
    static func saved(for key: String, fallback: Self) -> Self { fallback }
    func matches(keyCode: Int64, modifiers: GlobalShortcutModifiers) -> Bool { self.keyCode == keyCode }
}
struct GlobalShortcutModifiers {
    init(cgFlags: CGEventFlags) {}
}
final class SessionActivity {
    static let shared = SessionActivity()
    let isActive = false
    func onChange(_ callback: @escaping (Bool) -> Void) {}
}
enum SessionActivitySupport {
    static func tapShouldRun(featureWanted: Bool, accessibilityGranted: Bool, sessionIsActive: Bool) -> Bool {
        featureWanted && accessibilityGranted && sessionIsActive
    }
}
enum SystemShortcutTakeover {
    private(set) static var released: [String] = []
    static func claim(_ key: String, shortcut: GlobalShortcut) { preconditionFailure("No system claim in a fixture") }
    static func release(_ key: String) { released.append(key) }
}

@main
enum FinderRenameBluetoothLifecycleTests {
    static func main() {
        testBluetooth()
        testRenameAdmission()
        print("Finder Rename and Bluetooth Sleep disable lifecycle checks passed")
    }

    private static func testBluetooth() {
        let name = "anchor.bluetooth-fixture." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: DefaultsKey.bluetoothSleepRestoreOnWake)
        var enabled = true
        var powered = true
        var rejectsPowerOn = false
        var writes: [Bool] = []
        var stops = 0
        var sleepCallbacks: [() -> Void] = []
        var wakeCallbacks: [() -> Void] = []
        let service = BluetoothSleepService(defaults: defaults, isEnabled: { enabled }, observe: { sleep, wake in
            sleepCallbacks.append(sleep)
            wakeCallbacks.append(wake)
            return { stops += 1 }
        }, isPoweredOn: { powered }, setPowered: { on in
            writes.append(on)
            if !on || !rejectsPowerOn { powered = on }
        })

        service.syncWithPreferences()
        sleepCallbacks[0]()
        precondition(!powered && defaults.bool(forKey: DefaultsKey.bluetoothSleepRestorePending))
        sleepCallbacks[0]()
        service.syncWithPreferences()
        precondition(writes == [false], "Duplicate sleep and enabled sync preserve the sleep interval")
        precondition(defaults.bool(forKey: DefaultsKey.bluetoothSleepRestorePending))

        enabled = false
        service.syncWithPreferences()
        precondition(stops == 1 && powered && writes == [false, true])
        sleepCallbacks[0]()
        wakeCallbacks[0]()
        precondition(writes == [false, true])

        enabled = true
        service.syncWithPreferences()
        sleepCallbacks[0]()
        precondition(powered && sleepCallbacks.count == 2)
        sleepCallbacks[1]()
        wakeCallbacks[0]()
        precondition(!powered, "A retired wake must not settle a newer sleep session")
        rejectsPowerOn = true
        wakeCallbacks[1]()
        precondition(!powered && defaults.bool(forKey: DefaultsKey.bluetoothSleepRestorePending))
        rejectsPowerOn = false
        wakeCallbacks[1]()
        precondition(powered && !defaults.bool(forKey: DefaultsKey.bluetoothSleepRestorePending))

        powered = false
        sleepCallbacks[1]()
        wakeCallbacks[1]()
        precondition(!powered && writes == [false, true, false, true, true],
                     "A radio already off before sleep must remain off")
    }

    private static func testRenameAdmission() {
        FinderRenameService.shared.syncWithPreferences()
        FinderRenameService.shared.suspend()
        precondition(SystemShortcutTakeover.released == [
            DefaultsKey.finderRenameShortcut, DefaultsKey.finderRenameShortcut,
        ], "Off and suspend both release the saved shortcut claim")

        let admission = FinderRenameAdmission()
        let rename = GlobalShortcut(keyCode: 36)
        let rebound = GlobalShortcut(keyCode: 7)
        precondition(admission.capture() == nil)
        admission.update(rename)
        let first = admission.capture()!
        precondition(first.shortcut == rename && admission.accepts(first.generation))
        admission.update(rename)
        precondition(admission.accepts(first.generation), "Repeated sync must not revoke unchanged input")
        admission.update(nil)
        precondition(admission.capture() == nil && !admission.accepts(first.generation))
        admission.update(rename)
        let second = admission.capture()!
        precondition(admission.accepts(second.generation) && !admission.accepts(first.generation))
        admission.update(rebound)
        precondition(!admission.accepts(second.generation) && admission.capture()?.shortcut == rebound)
    }
}
