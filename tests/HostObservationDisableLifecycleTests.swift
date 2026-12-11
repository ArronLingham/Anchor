import Combine
import Foundation

enum Defaults {
    enum Key { case enableCapsLockIndicator, enableBatteryHistory }
    enum ModeKey { case hideNotchOption }
    enum HideMode { case nowPlayingOnly, always }
    static var hideMode = HideMode.nowPlayingOnly
    static subscript(key: ModeKey) -> HideMode { hideMode }
    struct Change { let newValue: Bool }
    private static var values: [Key: Bool] = [:]
    private static let changes = PassthroughSubject<(Key, Bool), Never>()
    static subscript(key: Key) -> Bool {
        get { values[key] ?? false }
        set { values[key] = newValue; changes.send((key, newValue)) }
    }
    static func publisher(_ key: Key, options: [Int]) -> AnyPublisher<Change, Never> {
        changes.filter { $0.0 == key }.map { Change(newValue: $0.1) }.eraseToAnyPublisher()
    }
}

struct FixtureEvent {
    enum EventType { case flagsChanged }
    enum Modifier { case capsLock }
    let modifierFlags: Set<Modifier>
    static var modifierFlags: Set<Modifier> = []
    static var globals: [(FixtureEvent) -> Void] = []
    static var removed = 0
    static func addLocalMonitorForEvents(matching: EventType, handler: (FixtureEvent) -> FixtureEvent?) -> Any? { 1 }
    static func addGlobalMonitorForEvents(matching: EventType, handler: @escaping (FixtureEvent) -> Void) -> Any? {
        globals.append(handler)
        return globals.count + 1
    }
    static func removeMonitor(_ monitor: Any) { removed += 1 }
}

@MainActor
final class AnchorViewCoordinator {
    enum Kind { case capsLock, volume }
    struct Peek { var show = false; var type = Kind.volume }
    static let shared = AnchorViewCoordinator()
    var sneakPeek = Peek()
    func toggleSneakPeek(status: Bool, type: Kind, duration: Double, value: Double, icon: String) {
        sneakPeek = Peek(show: status, type: type)
    }
}

@MainActor
final class BatteryActivityManager {
    enum BatteryEvent { case batteryLevelChanged(Float), isChargingChanged(Bool), powerSourceChanged(Bool), other }
    static let shared = BatteryActivityManager()
    var observations: [(BatteryEvent) -> Void] = []
    var removed: [Int] = []
    func addObserver(_ body: @escaping (BatteryEvent) -> Void) -> Int {
        observations.append(body)
        return observations.count
    }
    func removeObserver(byId id: Int) { removed.append(id) }
    func initializeBatteryInfo() -> (currentCapacity: Float, isCharging: Bool) { (70, false) }
}

enum AppSupportDirectory {
    static let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
}

@MainActor
final class MusicManager {
    static let shared = MusicManager()
    @Published var bundleIdentifier: String?
}

@MainActor
final class FullscreenFixture {
    var generation = UUID()
    var wantsMonitoring = true
    var scan: DispatchWorkItem?
    var observers: [(NotificationCenter, NSObjectProtocol)] = []
    var playbackObservation: AnyCancellable?
    var playbackSession: UUID?
    var fullscreenStatus = ["display": true]
    var queued: [DispatchWorkItem] = []
    var scans = 0
    func enqueue(_ work: DispatchWorkItem) { queued.append(work) }
    func updateFullScreenStatus() { scans += 1 }
}

@main
enum HostObservationDisableLifecycleTests {
    @MainActor
    static func main() async throws {
        let caps = CapsLockManager.shared
        let coordinator = AnchorViewCoordinator.shared
        precondition(FixtureEvent.globals.isEmpty)
        Defaults[.enableCapsLockIndicator] = true
        await waitUntil { FixtureEvent.globals.count == 1 }
        FixtureEvent.globals[0](FixtureEvent(modifierFlags: [.capsLock]))
        await waitUntil { caps.isCapsLockActive }
        precondition(coordinator.sneakPeek.show && coordinator.sneakPeek.type == .capsLock)
        Defaults[.enableCapsLockIndicator] = false
        await waitUntil { FixtureEvent.removed == 2 }
        precondition(!caps.isCapsLockActive && !coordinator.sneakPeek.show)
        coordinator.sneakPeek = .init(show: true, type: .volume)
        Defaults[.enableCapsLockIndicator] = true
        await waitUntil { FixtureEvent.globals.count == 2 }
        FixtureEvent.globals[0](FixtureEvent(modifierFlags: [.capsLock]))
        await Task.yield()
        precondition(!caps.isCapsLockActive && coordinator.sneakPeek.show && coordinator.sneakPeek.type == .volume)

        try await checkBatteryHistory()

        let fullscreen = FullscreenFixture()
        let oldFullscreen = fullscreen.generation
        fullscreen.scheduleScan(generation: oldFullscreen)
        fullscreen.scheduleScan(generation: oldFullscreen)
        for work in fullscreen.queued { work.perform() }
        precondition(fullscreen.scans == 1)
        fullscreen.scheduleScan(generation: oldFullscreen)
        fullscreen.stopMonitoring()
        fullscreen.queued.last?.perform()
        fullscreen.scheduleScan(generation: oldFullscreen)
        precondition(fullscreen.scans == 1 && fullscreen.fullscreenStatus.isEmpty)
        fullscreen.scheduleScan(generation: fullscreen.generation)
        fullscreen.queued.last?.perform()
        precondition(fullscreen.scans == 2)
        fullscreen.observePlaybackIfNeeded()
        let playing = MusicManager.shared
        let beforePlayback = fullscreen.queued.count
        playing.bundleIdentifier = "player.one"
        await waitUntil { fullscreen.queued.count == beforePlayback + 1 }
        fullscreen.queued.last?.perform()
        precondition(fullscreen.scans == 3)

        playing.bundleIdentifier = "player.two"
        fullscreen.stopMonitoring()
        precondition(fullscreen.playbackObservation == nil && fullscreen.playbackSession == nil)
        fullscreen.observePlaybackIfNeeded()
        try? await Task.sleep(for: .milliseconds(20))
        precondition(fullscreen.queued.count == beforePlayback + 1)
        playing.bundleIdentifier = "player.three"
        await waitUntil { fullscreen.queued.count == beforePlayback + 2 }
        fullscreen.stopPlaybackObservation()
        Defaults.hideMode = .always
        playing.bundleIdentifier = "player.four"
        try? await Task.sleep(for: .milliseconds(20))
        precondition(fullscreen.queued.count == beforePlayback + 2)
        print("Caps Lock and fullscreen disablement, plus Battery History disablement and exit durability checks passed")
    }

    @MainActor
    private static func checkBatteryHistory() async throws {
        let files = FileManager.default
        let root = AppSupportDirectory.root
        let url = root.appendingPathComponent("battery-history.json")
        let releaseCold = try BatteryHistoryManager.reserveTermination()
        precondition(!files.fileExists(atPath: root.path))
        releaseCold()

        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let priorSample = BatterySample(at: Date().addingTimeInterval(-120), level: 60, charging: false)
        let priorData = try JSONEncoder().encode([priorSample])
        try priorData.write(to: url)

        let battery = BatteryHistoryManager.shared
        let activity = BatteryActivityManager.shared
        await waitUntil { battery.samples == [priorSample] }
        let releaseClean = try BatteryHistoryManager.reserveTermination()
        let cleanData = try Data(contentsOf: url)
        precondition(cleanData == priorData)
        releaseClean()

        Defaults[.enableBatteryHistory] = true
        await waitUntil { activity.observations.count == 1 }
        let oldObserver = activity.observations[0]
        Defaults[.enableBatteryHistory] = false
        oldObserver(.batteryLevelChanged(80))
        await waitUntil { activity.removed == [1] }
        precondition(battery.samples.map(\.level) == [60, 70])
        Defaults[.enableBatteryHistory] = true
        await waitUntil { activity.observations.count == 2 }
        oldObserver(.batteryLevelChanged(80))
        activity.observations[1](.batteryLevelChanged(85))
        await waitUntil { battery.samples.last?.level == 85 }
        precondition(battery.samples.map(\.level) == [60, 70, 85])

        let release = try BatteryHistoryManager.reserveTermination()
        let saved = try JSONDecoder().decode([BatterySample].self, from: Data(contentsOf: url))
        precondition(saved == battery.samples)
        activity.observations[1](.batteryLevelChanged(90))
        try await Task.sleep(for: .milliseconds(20))
        precondition(battery.samples.last?.level == 85)
        release()

        activity.observations[1](.batteryLevelChanged(95))
        await waitUntil { battery.samples.last?.level == 95 }
        try files.removeItem(at: url)
        try files.createDirectory(at: url, withIntermediateDirectories: false)
        do {
            _ = try BatteryHistoryManager.reserveTermination()
            preconditionFailure("An unwritable Battery History snapshot must block exit")
        } catch {
            precondition(battery.samples.last?.level == 95)
        }
        activity.observations[1](.batteryLevelChanged(96))
        await waitUntil { battery.samples.last?.level == 96 }
        try files.removeItem(at: url)
        let releaseRetry = try BatteryHistoryManager.reserveTermination()
        let retried = try JSONDecoder().decode([BatterySample].self, from: Data(contentsOf: url))
        precondition(retried == battery.samples)
        releaseRetry()
    }

    @MainActor
    private static func waitUntil(_ ready: () -> Bool) async {
        for _ in 0..<400 {
            if ready() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        preconditionFailure("Observation fixture did not reach the expected state")
    }
}
