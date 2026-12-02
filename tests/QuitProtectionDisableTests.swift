import Foundation

enum AppFeature {
    case quitWindowProtection
    static var available = true
    var isAvailable: Bool { Self.available }
}
final class SessionActivity {
    static let shared = SessionActivity()
    var isActive = true
    var handlers: [UUID: (Bool) -> Void] = [:]

    func onChange(_ handler: @escaping (Bool) -> Void) -> UUID {
        let id = UUID()
        handlers[id] = handler
        return id
    }

    func removeChangeHandler(_ id: UUID) {
        handlers.removeValue(forKey: id)
    }

    func change(to active: Bool) {
        guard isActive != active else { return }
        isActive = active
        for id in Array(handlers.keys) {
            handlers[id]?(active)
        }
    }
}

final class UtilityWorkspace {
    static let shared = UtilityWorkspace()
    var preparations = 0
    func prepareOwnership() { preparations += 1 }
}

enum NSWorkspace {
    static let shared = Self.workspace
    case workspace
    var notificationCenter: NotificationCenter { .default }
}

var accessibilityGranted = true
var accessibilityChecks = 0

func AXIsProcessTrusted() -> Bool {
    accessibilityChecks += 1
    return accessibilityGranted
}

enum SwitcherLetterAction {
    case quitApp, closeWindow
}

struct NSRunningApplication {
    init?(processIdentifier: Int) {}
    let bundleIdentifier = "com.anchor.fixture"
}

final class AppSwitcher {
    static var existing: AppSwitcher?

    struct Item {
        let id = "selected"
        let pid = 1
    }
    var windows = [Item()]
    var selectedIndex = 0
    var placementScreen: Int? = nil
    var pendingLetterConfirmation: PendingLetterConfirmation?
    var actions: [SwitcherLetterAction] = []

    func performLetterAction(_ action: SwitcherLetterAction) { actions.append(action) }
}

typealias QuitProtectionService = QuitProtectionFixture

final class QuitProtectionFixture {
    static let shared = QuitProtectionFixture()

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
    var sessionObservation: UUID?
    var activationObserver: NSObjectProtocol?
    var drainTimer: Timer?
    var tap: UUID?
    var starts = 0
    var showsSelectionHUD = false

    func configuration(for shortcut: QuitProtectionShortcut) -> QuitProtectionConfiguration {
        .init(enabled: armed.contains(shortcut), mode: .hold, holdDurationMilliseconds: 800,
              doublePressIntervalMilliseconds: 600, extraModifier: .shift, scope: .all,
              exceptions: [], showFeedback: true)
    }
    func start() {
        guard !isRunning else { return }
        starts += 1
        isRunning = true
        if tap == nil { tap = UUID() }
    }
    func removeTap() {
        drainTimer?.invalidate()
        drainTimer = nil
        presses = QuitProtectionPresses()
        tap = nil
    }
    func deferToSwitcherIfNeeded() -> Bool { false }
    func cancelPending() { pending = nil }
    func watchForLostReleases() { didStartDrain = presses.hasRetiredKeys }
    func showSelectionHUD(for shortcut: QuitProtectionShortcut, on screen: Int?) {
        showsSelectionHUD = true
    }
    func hideSelectionHUD() { showsSelectionHUD = false }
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

        checkObservationLifetime()
        checkSwitcherConfirmationLifetime()
        print("Quit Protection and Switcher confirmation lifecycle checks passed")
    }

    static func checkObservationLifetime() {
        let fixture = QuitProtectionFixture()
        let session = SessionActivity.shared
        fixture.isRunning = false
        fixture.armed = []
        fixture.syncWithPreferences()
        let idlePreparations = UtilityWorkspace.shared.preparations
        let idleAccessibilityChecks = accessibilityChecks
        session.change(to: false)
        session.change(to: true)
        precondition(session.handlers.isEmpty && UtilityWorkspace.shared.preparations == idlePreparations)
        precondition(accessibilityChecks == idleAccessibilityChecks)
        precondition(fixture.selectionConfirmation(for: .quit, bundleIdentifier: nil) == nil)

        fixture.armed = [.quit]
        accessibilityGranted = false
        precondition(fixture.selectionConfirmation(for: .quit, bundleIdentifier: nil) != nil)
        precondition(session.handlers.isEmpty && accessibilityChecks == idleAccessibilityChecks,
                     "Policy-only confirmation does not acquire a login observer or query Accessibility")
        fixture.syncWithPreferences()
        precondition(session.handlers.count == 1 && fixture.tap == nil)
        accessibilityGranted = true
        session.change(to: false)
        session.change(to: true)
        precondition(fixture.starts == 1 && session.handlers.count == 1)

        fixture.presses.swallowedDown(12)
        fixture.armed = []
        fixture.syncWithPreferences()
        precondition(!fixture.isRunning && fixture.tap != nil && session.handlers.count == 1)
        precondition(fixture.presses.consumeRetired(12, isRelease: true))
        fixture.finishDrainIfPossible()
        precondition(fixture.tap == nil && session.handlers.isEmpty)

        fixture.armed = [.quit]
        fixture.syncWithPreferences()
        fixture.presses.swallowedDown(12)
        session.change(to: false)
        precondition(fixture.tap == nil && session.handlers.count == 1)
        precondition(!fixture.presses.hasRetiredKeys)
        session.change(to: true)
        precondition(fixture.starts == 3 && session.handlers.count == 1)

        fixture.presses.swallowedDown(12)
        fixture.armed = []
        fixture.syncWithPreferences()
        session.change(to: false)
        precondition(fixture.tap == nil && session.handlers.isEmpty)
        session.change(to: true)
        precondition(fixture.starts == 3)

        fixture.armed = [.close]
        fixture.syncWithPreferences()
        fixture.suspend()
        session.change(to: false)
        session.change(to: true)
        precondition(!fixture.isRunning && fixture.tap == nil && session.handlers.isEmpty)
        precondition(fixture.starts == 4)

        session.change(to: false)
        fixture.syncWithPreferences()
        precondition(fixture.tap == nil && session.handlers.count == 1)
        session.change(to: true)
        precondition(fixture.starts == 5 && session.handlers.count == 1)
        fixture.presses.swallowedDown(13)
        AppFeature.available = false
        fixture.syncWithPreferences()
        precondition(fixture.selectionConfirmation(for: .close, bundleIdentifier: nil) == nil)
        precondition(fixture.tap != nil && session.handlers.count == 1)
        fixture.presses.discardReleased { _ in false }
        fixture.finishDrainIfPossible()
        precondition(fixture.tap == nil && session.handlers.isEmpty)
    }

    static func checkSwitcherConfirmationLifetime() {
        let switcher = AppSwitcher()
        AppSwitcher.existing = switcher
        let service = QuitProtectionFixture.shared
        AppFeature.available = true
        accessibilityGranted = false
        service.isRunning = false
        service.armed = [.quit, .close]
        service.syncWithPreferences()
        precondition(service.tap == nil)
        let checksBeforeConfirmation = accessibilityChecks

        switcher.runProtectedLetterAction(.quitApp)
        let first = switcher.pendingLetterConfirmation!
        precondition(switcher.actions.isEmpty && service.showsSelectionHUD)
        precondition(accessibilityChecks == checksBeforeConfirmation)

        service.armed.remove(.quit)
        service.syncWithPreferences()
        precondition(switcher.pendingLetterConfirmation == nil && !service.showsSelectionHUD)
        service.armed.insert(.quit)
        service.syncWithPreferences()
        switcher.runProtectedLetterAction(.quitApp)
        let successor = switcher.pendingLetterConfirmation!
        precondition(switcher.actions.isEmpty && successor.id != first.id)
        switcher.cancelLetterConfirmation(id: first.id)
        precondition(switcher.pendingLetterConfirmation?.id == successor.id && service.showsSelectionHUD)
        switcher.runProtectedLetterAction(.quitApp)
        precondition(switcher.actions == [.quitApp] && switcher.pendingLetterConfirmation == nil)

        switcher.pendingLetterConfirmation = .init(id: UUID(), action: .closeWindow,
                                                    itemID: switcher.windows[0].id, deadline: .now() - 1,
                                                    expiry: DispatchWorkItem {})
        switcher.runProtectedLetterAction(.closeWindow)
        precondition(switcher.actions == [.quitApp], "An expired prompt cannot confirm before its timer runs")
        precondition(switcher.pendingLetterConfirmation?.action == .closeWindow)

        service.armed.remove(.close)
        switcher.runProtectedLetterAction(.closeWindow)
        precondition(switcher.actions == [.quitApp, .closeWindow])
        precondition(switcher.pendingLetterConfirmation == nil && !service.showsSelectionHUD)
        service.suspend()
        AppSwitcher.existing = nil
    }
}
