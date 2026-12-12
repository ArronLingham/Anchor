import Foundation

enum Defaults {
    protocol Serializable {}
    struct Key<Value> {
        let name: String
        let fallback: Value
    }
    static var values: [String: Any] = [:]

    static subscript<Value>(_ key: Key<Value>) -> Value {
        get { values[key.name] as? Value ?? key.fallback }
        set { values[key.name] = newValue }
    }
}

extension Defaults.Key where Value == Bool {
    static let enablePerAppAudio = Self(name: "enabled", fallback: false)
}

extension Defaults.Key where Value == [String: PerAppAudioState] {
    static let perAppAudioStates = Self(name: "audioStates", fallback: [:])
}

struct EQSettings {
    static let bandCount = 10
    let bandGains: [Float]
    let isEnabled: Bool
}
struct EQPreset { let settings: EQSettings }
struct TapInitialState { let eqSettings: EQSettings }
struct AudioDevice {}
struct AudioApp {
    let id: pid_t
    let name: String
    let persistenceIdentifier: String
    let processObjectIDs: [Int]
}
enum AudioCapturePermissionStatus { case unknown, authorized, denied }
enum Logger {
    enum Category { case error }
    static func log(_ message: String, category: Category) {}
}

@MainActor
final class UtilityIntegration {
    static let shared = UtilityIntegration()
    var owners: Set<String> = []
}

@MainActor
final class AudioRecordingPermission {
    static var starts = 0
    static var stops = 0
    static var requests = 0
    let status = AudioCapturePermissionStatus.unknown
    var onStatusChanged: ((AudioCapturePermissionStatus) -> Void)? {
        didSet { if let onStatusChanged { Self.publish = onStatusChanged } }
    }
    static var publish: ((AudioCapturePermissionStatus) -> Void)?

    init() { Self.starts += 1 }
    func stop() { Self.stops += 1 }
    func refreshStatus() {}
    func request() { Self.requests += 1 }
}

@MainActor
final class AudioProcessMonitor {
    static var starts = 0
    static var onPublish: (([AudioApp]) -> Void)?
    static let app = AudioApp(id: 44, name: "Player", persistenceIdentifier: "player", processObjectIDs: [45])

    var onAppsChanged: (([AudioApp]) -> Void)?
    func start() {
        Self.starts += 1
        Self.onPublish = onAppsChanged
        onAppsChanged?([Self.app])
    }
    func stop() {}
}

@MainActor
final class AudioDeviceMonitor {
    var onDeviceDisconnected: ((String, String) -> Void)?
    var onDeviceConnected: ((String, String) -> Void)?
    var onOutputDeviceSampleRateChanged: ((String, Double) -> Void)?
    let outputDevices: [AudioDevice] = []

    func start() {}
    func stop() {}
}

enum SwitchError: Error { case routingFailed }

@MainActor
final class ProcessTapController {
    static var activated: [ProcessTapController] = []
    static var pendingSwitch: CheckedContinuation<Void, Error>?
    static var switchStarted: (() -> Void)?
    static var switchFinished: (() -> Void)?
    static var lastSwitchWasCancelled = false

    let app: AudioApp
    let currentDeviceUIDs: [String]
    let targetDeviceUIDs: [String]
    var isInvalidated = false
    var volume: Float = 1
    var isMuted = false
    let audioLevel: Float = 0

    init(app: AudioApp, targetDeviceUID: String, deviceMonitor: AudioDeviceMonitor,
         preferredTapSourceDeviceUID: String) {
        self.app = app
        currentDeviceUIDs = [targetDeviceUID]
        targetDeviceUIDs = [targetDeviceUID]
    }

    func activate(initial: TapInitialState) throws { Self.activated.append(self) }
    func invalidate() { isInvalidated = true }
    func updateEQSettings(_ settings: EQSettings) {}

    func switchDevice(to uid: String, preferredTapSourceDeviceUID: String) async throws {
        defer {
            Self.lastSwitchWasCancelled = Task.isCancelled
            Self.switchFinished?()
        }
        try await withCheckedThrowingContinuation { continuation in
            Self.pendingSwitch = continuation
            Self.switchStarted?()
        }
    }
}

struct AudioObjectID {
    static let system = Self()

    static func readDefaultOutputDevice() throws -> Self { .system }
    func readDeviceUID() throws -> String { "speakers" }
}

struct AudioObjectPropertyAddress {
    let mSelector: Int
    let mScope: Int
    let mElement: Int
}

let kAudioHardwarePropertyDefaultOutputDevice = 0
let kAudioObjectPropertyScopeGlobal = 0
let kAudioObjectPropertyElementMain = 0
let noErr = 0
typealias AudioObjectPropertyListenerBlock = (Int, Int) -> Void

func AudioObjectAddPropertyListenerBlock(_ object: AudioObjectID, _ address: inout AudioObjectPropertyAddress,
                                         _ queue: DispatchQueue, _ block: AudioObjectPropertyListenerBlock) -> Int {
    noErr
}
func AudioObjectRemovePropertyListenerBlock(_ object: AudioObjectID, _ address: inout AudioObjectPropertyAddress,
                                            _ queue: DispatchQueue, _ block: AudioObjectPropertyListenerBlock) {}

@main
enum PerAppAudioDisableLifecycleTests {
    @MainActor
    static func main() async {
        let manager = PerAppAudioManager.shared
        let app = AudioProcessMonitor.app

        manager.refresh()
        manager.requestPermission()
        manager.setMuted(true, for: app)
        precondition(AudioProcessMonitor.starts == 0 && AudioRecordingPermission.requests == 0)
        precondition(AudioRecordingPermission.starts == 0)
        precondition(Defaults[.perAppAudioStates].isEmpty && ProcessTapController.activated.isEmpty)

        Defaults[.enablePerAppAudio] = true
        manager.start()
        manager.setMuted(true, for: app)
        precondition(manager.isEngaged(app.id) && ProcessTapController.activated.count == 1)
        let original = ProcessTapController.activated[0]
        let retiredPublication = AudioProcessMonitor.onPublish
        let retiredPermission = AudioRecordingPermission.publish
        retiredPermission?(.authorized)
        precondition(manager.permission == .authorized)

        await withCheckedContinuation { (started: CheckedContinuation<Void, Never>) in
            ProcessTapController.switchStarted = { started.resume() }
            manager.setOutputDevice("headphones", for: app)
        }

        Defaults[.enablePerAppAudio] = false
        let saved = Defaults[.perAppAudioStates]
        manager.setVolume(0.2, for: app)
        precondition(Defaults[.perAppAudioStates] == saved)
        manager.stop()
        precondition(original.isInvalidated && !manager.isEngaged(app.id))
        precondition(AudioRecordingPermission.stops == 1 && manager.permission == .unknown)

        UtilityIntegration.shared.owners.insert("mixer")
        Defaults[.enablePerAppAudio] = true
        manager.refresh()
        precondition(AudioProcessMonitor.starts == 1 && AudioRecordingPermission.starts == 1)
        UtilityIntegration.shared.owners.remove("mixer")
        manager.start()
        precondition(ProcessTapController.activated.count == 2)
        let replacement = ProcessTapController.activated[1]

        retiredPublication?([])
        precondition(manager.apps.count == 1 && !replacement.isInvalidated)
        retiredPermission?(.denied)
        precondition(manager.permission == .unknown)
        await withCheckedContinuation { (finished: CheckedContinuation<Void, Never>) in
            ProcessTapController.switchFinished = { finished.resume() }
            let pending = ProcessTapController.pendingSwitch!
            ProcessTapController.pendingSwitch = nil
            pending.resume(throwing: SwitchError.routingFailed)
        }
        ProcessTapController.switchStarted = nil
        ProcessTapController.switchFinished = nil
        precondition(ProcessTapController.lastSwitchWasCancelled)
        precondition(ProcessTapController.activated.count == 2 && !replacement.isInvalidated)
        precondition(manager.isEngaged(app.id))
        manager.stop()
        print("Per-App Audio cold Off, ownership, retired publication, and route-switch recovery checks passed")
    }
}
