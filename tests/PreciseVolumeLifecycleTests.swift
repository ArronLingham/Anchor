// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit

@main
enum PreciseVolumeLifecycleTests {
    @MainActor static func main() async {
        let service = PreciseVolumeRollerService.shared
        let defaults = UtilityPreferences.standard
        let center = NotificationCenter.default
        service.syncWithPreferences()
        precondition(service.fixtureTapID == nil && !service.fixtureObservesSession)

        defaults.set(true, forKey: DefaultsKey.preciseVolumeRollerEnabled)
        service.syncWithPreferences()
        let preciseTap = service.fixtureTapID!
        precondition(service.fixtureObservesSession)

        NotchService.shared.acceptsSystemFeedback = true
        service.syncWithPreferences()
        precondition(service.fixtureTapID == preciseTap)
        let firstRoute = service.fixtureRouteGeneration
        precondition(service.fixtureAcceptsRoute(preciseTap, firstRoute))
        service.fixtureVolumeUp()

        NotchService.shared.acceptsSystemFeedback = false
        service.syncWithPreferences()
        precondition(service.fixtureTapID == preciseTap)
        precondition(!service.fixtureAcceptsRoute(preciseTap, firstRoute))
        await drainMainQueue()
        precondition(AppVolumeMixer.shared.queuedCompletions.isEmpty)

        NotchService.shared.acceptsSystemFeedback = true
        defaults.set(false, forKey: DefaultsKey.preciseVolumeRollerEnabled)
        service.syncWithPreferences()
        precondition(service.fixtureTapID == preciseTap && service.fixtureObservesSession)
        precondition(service.fixtureAcceptsRoute(preciseTap, service.fixtureRouteGeneration))
        precondition(!service.fixtureAcceptsRoute(preciseTap, firstRoute))
        service.fixtureVolumeUp()
        await drainMainQueue()
        let acceptedCompletion = AppVolumeMixer.shared.queuedCompletions.removeFirst()

        center.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        precondition(service.fixtureTapID == nil && service.fixtureObservesSession)
        center.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        let resumedTap = service.fixtureTapID!
        precondition(resumedTap != preciseTap)
        acceptedCompletion(true)
        precondition(NotchService.shared.volumeFeedbacks == 0)

        NotchService.shared.acceptsSystemFeedback = false
        service.fixtureTimeout()
        precondition(PreciseVolumeRollerService.fixtureRearms == 0)
        service.syncWithPreferences()
        precondition(service.fixtureTapID == nil && !service.fixtureObservesSession)

        defaults.set(true, forKey: DefaultsKey.preciseVolumeRollerEnabled)
        service.syncWithPreferences()
        let newTap = service.fixtureTapID!
        let syncs = UtilityWorkspace.shared.syncs
        await drainMainQueue()
        precondition(service.fixtureTapID == newTap && UtilityWorkspace.shared.syncs == syncs)

        service.fixtureTimeout()
        precondition(PreciseVolumeRollerService.fixtureRearms == 1)
        service.suspend()
        precondition(service.fixtureTapID == nil && !service.fixtureObservesSession)
        center.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        center.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        precondition(service.fixtureTapID == nil)
        print("Precise volume lifecycle tests passed")
    }

    @MainActor private static func drainMainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}

enum UtilityPreferences {
    static let standard = UserDefaults(suiteName: "anchor.tests.volume.\(UUID())")!
}

enum DefaultsKey {
    static let preciseVolumeRollerEnabled = "preciseVolumeRollerEnabled"
}

enum AppFeature {
    case mixer
    var isAvailable: Bool { true }
}

final class UtilityWorkspace {
    static let shared = UtilityWorkspace()
    var syncs = 0
    func prepareOwnership() { syncs += 1 }
}

enum CleaningSystemKeyEvent {
    static let systemDefinedEventTypeRawValue: UInt32 = 14
}

enum NotchSupport {
    enum Event { case volume }
    static func routes(_ event: Event) -> Bool { AppFeature.mixer.isAvailable }
    static func volumeLevel(current: Double, direction: Int, fine: Bool) -> Double { current }
}

final class NotchService {
    static let shared = NotchService()
    var acceptsSystemFeedback = false
    var showsSystemFeedback: Bool { acceptsSystemFeedback }
    var volumeFeedbacks = 0
    func showCurrentVolume() { volumeFeedbacks += 1 }
}

final class AppVolumeMixer {
    static let shared = AppVolumeMixer()
    var systemOutputVolume: Double? = 0.5
    var systemOutputMuted: Bool? = false
    var queuedCompletions: [(Bool) -> Void] = []
    func requestOutputMuteToggle(completion: @escaping (Bool) -> Void) { queuedCompletions.append(completion) }
    func requestOutputStep(level: @escaping (Double) -> Double, completion: @escaping (Bool) -> Void) {
        queuedCompletions.append(completion)
    }
}
