import Foundation

enum AppFeature {
    case quitWindowProtection
    var isAvailable: Bool { true }
}
struct SessionActivity {
    static let shared = Self()
    let isActive = true
}

final class QuitProtectionFixture {
    struct Event {
        enum Field { case keyboardEventKeycode }
        let keyCode: Int64
        func getIntegerValueField(_ field: Field) -> Int64 { keyCode }
    }
    struct Pending {
        let id = UUID()
        let shortcut: QuitProtectionShortcut
        let event: Event
        let mode: QuitProtectionMode
        let targetProcessIdentifier: Int? = 1
        let switcherSessionGeneration: UInt64 = 0
    }

    var isRunning = true
    var armed: Set<QuitProtectionShortcut> = [.quit, .close]
    var pending: Pending?
    var presses = QuitProtectionPresses()
    var swallowShortcut: QuitProtectionShortcut?
    var confirmations: [QuitProtectionShortcut] = []
    var didStartDrain = false

    func configuration(for shortcut: QuitProtectionShortcut) -> (enabled: Bool, mode: QuitProtectionMode) {
        (armed.contains(shortcut), .hold)
    }
    func deferToSwitcherIfNeeded() -> Bool { false }
    func cancelPending() { pending = nil }
    func watchForLostReleases() { didStartDrain = presses.hasRetiredKeys }
    func confirm(shortcut: QuitProtectionShortcut, event: Event, targetProcessIdentifier: Int?,
                 switcherSessionGeneration: UInt64) {
        confirmations.append(shortcut)
    }
}

@main
enum QuitProtectionDisableTests {
    static func main() {
        let fixture = QuitProtectionFixture()
        let quit = QuitProtectionFixture.Pending(shortcut: .quit, event: .init(keyCode: 12), mode: .hold)
        fixture.pending = quit
        fixture.presses.swallowedDown(12)
        fixture.armed.remove(.quit)
        fixture.completeHold(id: quit.id)
        precondition(fixture.pending == nil && fixture.confirmations.isEmpty && fixture.didStartDrain)
        precondition(fixture.presses.consumeRetired(12, isRelease: false), "Retired repeat stays intercepted")
        precondition(!fixture.presses.consumeRetired(13, isRelease: false), "Other shortcut is unaffected")
        precondition(fixture.presses.consumeRetired(12, isRelease: true))
        precondition(!fixture.presses.consumeRetired(12, isRelease: false), "Fresh press is admitted")

        let close = QuitProtectionFixture.Pending(shortcut: .close, event: .init(keyCode: 13), mode: .hold)
        fixture.pending = close
        fixture.completeHold(id: quit.id)
        precondition(fixture.pending?.id == close.id && fixture.confirmations.isEmpty)
        fixture.completeHold(id: close.id)
        precondition(fixture.confirmations == [.close])

        var presses = QuitProtectionPresses()
        presses.swallowedDown(12)
        presses.swallowedDown(13)
        presses.deliveredUp(13)
        presses.retireAll()
        precondition(!presses.consumeRetired(13, isRelease: true))
        presses.discardReleased { _ in false }
        precondition(!presses.hasRetiredKeys, "A missing release cannot keep the tap alive indefinitely")
        print("Quit Protection disable and held-release checks passed")
    }
}
