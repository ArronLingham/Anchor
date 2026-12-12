
enum DefaultsKey {
    static let focusFollowsMouseEnabled = "enabled"
    static let focusFollowsMouseRaise = "raise"
    static let focusFollowsMouseWaitForStop = "stop"
}

enum UtilityPreferences {
    static let standard = UserDefaults(suiteName: "utility-focus-fixture.\(UUID())")!
}

enum AppFeature {
    case focusFollowsMouse
    func isAvailable(in preferences: UserDefaults) -> Bool { true }
}

struct UtilityWorkspace {
    static let shared = Self()
    func prepareOwnership() {}
}

func AXIsProcessTrusted() -> Bool { true }

struct NSWorkspace {
    static let shared = Self()
    static let activeSpaceDidChangeNotification = Notification.Name("FixtureSpaceChanged")
    static let didWakeNotification = Notification.Name("FixtureWoke")
    static let sessionDidBecomeActiveNotification = Notification.Name("FixtureSessionActive")
    static let sessionDidResignActiveNotification = Notification.Name("FixtureSessionInactive")
    let notificationCenter = NotificationCenter()
}

enum NSApplication {
    static let didChangeScreenParametersNotification = Notification.Name("FixtureScreenChanged")
}

enum SessionActivitySupport {
    static func isOnConsole(_ session: [String: Any]?) -> Bool { true }
    static func tapShouldRun(featureWanted: Bool, accessibilityGranted: Bool, sessionIsActive: Bool) -> Bool {
        featureWanted && accessibilityGranted && sessionIsActive
    }
}

enum FocusFollowsMouseSupport {
    static let defaultDelayMilliseconds = 250
    static func sanitizedDelay(_ value: Int) -> Int { value }
}

struct NSEvent {
    struct EventTypeMask: OptionSet {
        let rawValue: Int
        static let mouseMoved = Self(rawValue: 1)
        static let leftMouseDragged = Self(rawValue: 2)
        static let rightMouseDragged = Self(rawValue: 4)
        static let otherMouseDragged = Self(rawValue: 8)
    }

    struct Event { let location: CGPoint }
    let cgEvent: Event?
    static var movement: ((NSEvent) -> Void)?

    static func addGlobalMonitorForEvents(matching: EventTypeMask, handler: @escaping (NSEvent) -> Void) -> Any? {
        movement = handler
        return UUID()
    }

    static func removeMonitor(_ token: Any) { movement = nil }
}

extension FocusFollowsMouseService {
    private static func savedDelay() -> Int { 250 }
    private static func receivingWindow(at point: CGPoint) -> CGWindowID? { nil }
    private func evaluateIfSettled() {}

    fileprivate static func verifyLifecycle() {
        let service = FocusFollowsMouseService()
        let preferences = UtilityPreferences.standard
        let center = NSWorkspace.shared.notificationCenter
        preferences.set(true, forKey: DefaultsKey.focusFollowsMouseEnabled)
        service.syncWithPreferences()

        guard let retiredMovement = NSEvent.movement, let retiredRegistration = service.registration else {
            preconditionFailure("Expected initial monitor")
        }
        let initialSessionObserver = service.sessionObserver
        precondition(initialSessionObserver != nil)
        let point = CGPoint(x: 1, y: 2)
        let event = NSEvent(cgEvent: .init(location: point))
        retiredMovement(event)
        precondition(service.state.point == point)

        center.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        precondition(NSEvent.movement == nil && service.state.point == nil)
        precondition(service.sessionObserver == initialSessionObserver)
        center.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        precondition(NSEvent.movement != nil && service.sessionObserver == initialSessionObserver)

        preferences.set(false, forKey: DefaultsKey.focusFollowsMouseEnabled)
        service.syncWithPreferences()
        precondition(service.sessionObserver == nil && NSEvent.movement == nil)
        preferences.set(true, forKey: DefaultsKey.focusFollowsMouseEnabled)
        service.syncWithPreferences()
        retiredMovement(event)
        precondition(service.state.point == nil && service.timer == nil)
        NSEvent.movement?(event)
        precondition(service.state.point == point && service.timer != nil)
        service.resetMovement(from: retiredRegistration)
        precondition(service.state.point == point && service.timer != nil)
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        precondition(service.state.point == nil && service.timer == nil)

        service.stop()
        center.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        center.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        precondition(NSEvent.movement == nil && service.sessionObserver == nil)
    }
}

@main
enum UtilityFocusFollowsMouseLifecycleTests {
    static func main() {
        FocusFollowsMouseService.verifyLifecycle()
        print("Utility Focus Follows Mouse registration, login restoration and retirement passed")
    }
}
