
enum Defaults {
    final class Key<Value> {
        let setting: CurrentValueSubject<Value, Never>

        init(_ initialValue: Value) {
            setting = CurrentValueSubject(initialValue)
        }
    }

    enum Keys {
        static let enableBatteryAlert = Key(true)
        static let enableDiskAlert = Key(true)
        static let enableCPUAlert = Key(true)
        static let batteryAlertPercent = Key(20)
        static let diskAlertPercent = Key(101)
        static let cpuAlertPercent = Key(85)
    }

    static subscript<Value>(key: Key<Value>) -> Value {
        get { key.setting.value }
        set { key.setting.value = newValue }
    }

    static func publisher<Value>(_ key: Key<Value>, options: [Never]) -> some Publisher<(newValue: Value, oldValue: Value), Never> {
        key.setting.dropFirst().map { (newValue: $0, oldValue: $0) }
    }
}

extension Defaults.Key where Value == Bool {
    static var enableBatteryAlert: Defaults.Key<Bool> { Defaults.Keys.enableBatteryAlert }
    static var enableDiskAlert: Defaults.Key<Bool> { Defaults.Keys.enableDiskAlert }
    static var enableCPUAlert: Defaults.Key<Bool> { Defaults.Keys.enableCPUAlert }
}

extension Defaults.Key where Value == Int {
    static var batteryAlertPercent: Defaults.Key<Int> { Defaults.Keys.batteryAlertPercent }
    static var diskAlertPercent: Defaults.Key<Int> { Defaults.Keys.diskAlertPercent }
    static var cpuAlertPercent: Defaults.Key<Int> { Defaults.Keys.cpuAlertPercent }
}

final class SystemActivityGate {
    static let shared = SystemActivityGate()
    @Published var shouldSuspendBackgroundWork = false
}

final class BatteryActivityManager {
    enum Event {
        case batteryLevelChanged(Int), isChargingChanged(Bool), powerSourceChanged(Bool), other
    }

    static let shared = BatteryActivityManager()
    func addObserver(_ callback: @escaping (Event) -> Void) -> Int { 1 }
    func removeObserver(byId id: Int) {}
    func initializeBatteryInfo() -> (isCharging: Bool, currentCapacity: Int) { (false, 10) }
}

extension SystemAlertManager {
    @MainActor
    fileprivate static func verifyRetirement() async {
        let manager = SystemAlertManager()
        manager.start()
        guard let sharedTimer = manager.timer else { preconditionFailure("Expected shared alert timer") }

        let testRule = AlertThreshold(threshold: 90, recoveryMargin: 3, reArmSeconds: 3600, firesAbove: true)
        manager.apply(testRule, value: 95, to: .diskFull, detail: "fixture disk")
        precondition(manager.visibleAlert?.kind == .diskFull)
        Defaults[.enableDiskAlert] = false
        Defaults[.enableDiskAlert] = true
        await drainSettingsChanges()
        precondition(manager.visibleAlert == nil && !manager.active.contains(.diskFull))
        precondition(manager.bannerTask == nil && manager.timer === sharedTimer)
        manager.apply(testRule, value: 95, to: .diskFull, detail: "new disk alert")
        precondition(manager.visibleAlert?.detail == "new disk alert")

        manager.apply(testRule, value: 95, to: .cpuHigh, detail: "fixture CPU")
        manager.cpuHighSince = Date()
        manager.previousTicks = (used: 1, total: 2)
        manager.evaluateBattery()
        let batteryBanner = manager.bannerTask
        Defaults[.enableCPUAlert] = false
        await drainSettingsChanges()
        precondition(manager.visibleAlert?.kind == .batteryLow && manager.active.contains(.batteryLow))
        precondition(batteryBanner?.isCancelled == false && manager.active.contains(.diskFull))
        precondition(!manager.active.contains(.cpuHigh) && manager.cpuHighSince == nil && manager.previousTicks == nil)
        precondition(manager.timer === sharedTimer)

        manager.apply(testRule, value: 75, to: .diskFull, detail: "recovered")
        precondition(manager.lastCleared[.diskFull] != nil)
        Defaults[.enableDiskAlert] = false
        await drainSettingsChanges()
        precondition(manager.lastCleared[.diskFull] == nil)
        precondition(manager.timer == nil && !sharedTimer.isValid)
        precondition(manager.visibleAlert?.kind == .batteryLow)
        manager.dismissVisibleAlert()
    }

    private static func drainSettingsChanges() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}

@main
enum SystemAlertDisableLifecycleTests {
    static func main() async {
        await SystemAlertManager.verifyRetirement()
        print("Disk and CPU alert retirement, shared timer and independent battery banner passed")
    }
}
