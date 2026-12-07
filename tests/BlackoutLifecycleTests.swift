import AppKit

enum BlackoutTestDefaults {
    static let store = UserDefaults(suiteName: "Anchor.BlackoutTest.\(UUID())")!
}

enum Defaults {
    enum Key { case enableShortcuts }
    static subscript(_ key: Key) -> Bool { true }
}

enum KeyboardShortcuts {
    enum Name { case toggleBuiltInDisplayBlackout }
    static var isEnabled = true
    static func getShortcut(for name: Name) -> Int? { 1 }
}

final class NSAlert {
    var messageText = ""
    var informativeText = ""
    func runModal() {}
}

@MainActor
final class UtilityWorkspace {
    static let shared = UtilityWorkspace()
    var brightness = 0.5
    var keyboard: Float = 0.25
    var rejectsZero = false
    let hasBuiltInKeyboardBacklight = true

    func builtInDisplayBlackoutTarget() -> CGDirectDisplayID? { CGMainDisplayID() }
    func captureSystemAction() -> UUID? { UUID() }
    func builtInDisplayBrightness() -> Double? { brightness }
    func setBuiltInDisplayBrightness(_ level: Double) -> Bool {
        guard level != 0 || !rejectsZero else { return false }
        brightness = level
        return true
    }
    func prepareBuiltInKeyboardBacklightForBlackout() -> Float? { keyboard }
    func setBuiltInKeyboardBacklightForBlackout(_ level: Float) -> Bool {
        keyboard = level
        return true
    }
}

@MainActor
final class ExternalMonitorController {
    struct BlackoutPlacement: Codable {}

    static let shared = ExternalMonitorController()
    var connected: Set<String> = ["first", "second"]
    var unavailable: Set<String> = []
    var disconnectBlocked: Set<String> = []
    var placementRestores = 0

    func blackoutTargets() -> [String]? { connected.sorted() }
    func blackoutPlacement() -> [BlackoutPlacement]? { [BlackoutPlacement()] }
    func restoreBlackoutPlacement(_ placement: [BlackoutPlacement]) { placementRestores += 1 }
    func setBlackoutConnection(_ identities: [String], enabled: Bool) async -> [String] {
        if enabled { connected.formUnion(Set(identities).subtracting(unavailable)) }
        else { connected.subtract(Set(identities).subtracting(disconnectBlocked)) }
        return identities.filter { connected.contains($0) != enabled }
    }
}

@MainActor
enum LunarBuiltInBrightness {
    static let isRunning = true
    static func read() async -> Int? { 50 }
    @discardableResult static func set(_ level: Int) async -> Bool { level > 0 }
}

@main
@MainActor
struct BlackoutLifecycleTests {
    static func settle(_ controller: BuiltInDisplayBlackoutController) async {
        for _ in 0..<100 where controller.isChanging {
            try? await Task.sleep(for: .milliseconds(10))
        }
        precondition(!controller.isChanging, "Blackout operation did not finish")
    }

    static func main() async {
        let controller = BuiltInDisplayBlackoutController.shared
        let workspace = UtilityWorkspace.shared
        let monitors = ExternalMonitorController.shared

        controller.toggle()
        controller.toggle()
        await settle(controller)
        precondition(controller.hasRecovery && workspace.brightness == 0 && workspace.keyboard == 0)
        precondition(controller.requiresRecoveryBeforeQuit)
        precondition(monitors.connected.isEmpty, "Blackout must disconnect both previously connected monitors")

        monitors.unavailable = ["second"]
        controller.startRecovery()
        await settle(controller)
        precondition(workspace.brightness == 0.5 && workspace.keyboard == 0.25)
        precondition(controller.hasRecovery && monitors.connected == ["first"])
        precondition(monitors.placementRestores == 0)
        precondition(!controller.requiresRecoveryBeforeQuit)

        monitors.unavailable = []
        controller.toggle()
        await settle(controller)
        precondition(!controller.hasRecovery && monitors.connected == ["first", "second"])
        precondition(monitors.placementRestores == 1)

        monitors.disconnectBlocked = ["second"]
        controller.toggle()
        await settle(controller)
        precondition(!controller.hasRecovery && monitors.connected == ["first", "second"])
        precondition(workspace.brightness == 0.5 && workspace.keyboard == 0.25)

        monitors.disconnectBlocked = []
        workspace.rejectsZero = true
        controller.toggle()
        await settle(controller)
        precondition(!controller.hasRecovery && monitors.connected == ["first", "second"])
        precondition(workspace.brightness == 0.5 && workspace.keyboard == 0.25)

        workspace.rejectsZero = false
        monitors.connected = []
        controller.toggle()
        await settle(controller)
        precondition(controller.hasRecovery && workspace.brightness == 0 && workspace.keyboard == 0)
        controller.toggle()
        await settle(controller)
        precondition(!controller.hasRecovery && monitors.connected.isEmpty)
        precondition(workspace.brightness == 0.5 && workspace.keyboard == 0.25)

        let uuid = CGDisplayCreateUUIDFromDisplayID(CGMainDisplayID())!.takeRetainedValue()
        let legacy: [String: Any] = ["displayUUID": CFUUIDCreateString(nil, uuid) as String,
                                     "display": 0.01, "keyboard": 0.1, "lunar": 0]
        BlackoutTestDefaults.store.set(try! JSONSerialization.data(withJSONObject: legacy),
                                       forKey: "BuiltInDisplayBlackout.recoveryLevels")
        let newSession = BuiltInDisplayBlackoutController()
        newSession.startRecovery()
        await settle(newSession)
        precondition(!newSession.hasRecovery && workspace.brightness == 0.5 && workspace.keyboard == 0.25)
        print("Blackout round trip, startup recovery, partial failures, and repeated toggles passed")
    }
}
