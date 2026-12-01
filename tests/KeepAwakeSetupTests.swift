import Combine
import Foundation

enum UtilityPreferences {
    static let standard = UserDefaults(suiteName: UUID().uuidString)!
}

enum AppFeature {
    case keepAwake

    private static let lock = NSLock()
    private static var available = true

    var isAvailable: Bool { Self.lock.withLock { Self.available } }

    static func setAvailable(_ value: Bool) {
        lock.withLock { available = value }
    }
}

enum Sudoers {
    static let probeStarted = DispatchSemaphore(value: 0)
    static let releaseProbe = DispatchSemaphore(value: 0)
    static var installReplies: [(Bool) -> Void] = []
    static var configuredResult = false

    static func isConfigured(shouldProceed: () -> Bool = { true }) -> Bool {
        precondition(shouldProceed())
        probeStarted.signal()
        precondition(releaseProbe.wait(timeout: .now() + 5) == .success)
        return configuredResult
    }

    static func install(shouldProceed: @escaping () -> Bool, completion: @escaping (Bool) -> Void) {
        precondition(shouldProceed())
        installReplies.append(completion)
    }
}

final class SetupFixture {
    var isTerminating = false
    var clamshellRestorePending = false
    var clamshellPreferred = true
    var clamshellSetupInProgress = false
    var clamshellSetupFailed = false
    var clamshellSetupRequest: BoundedProcessCancellation?
    var passwordlessStatusRequest: BoundedProcessCancellation?
    var clamshellOperationGeneration = 0
    var passwordlessClamshell = false
    var isActive = true
    var sessionPausedForScreenLock = false
    var enableCount = 0
    var defaultsObserver: AnyCancellable?
    var preferenceObservationID: UUID?
    var preferenceSyncScheduled = false
    var preferenceSyncs = 0

    func syncWithPreferences() { preferenceSyncs += 1 }

    func markClamshellSetupFailed() {
        clamshellPreferred = false
        clamshellSetupFailed = true
    }

    func enableClamshell() { enableCount += 1 }
}

@main struct KeepAwakeSetupTests {
    @MainActor static func main() async {
        let fixture = SetupFixture()
        AppFeature.setAvailable(false)
        fixture.refreshPasswordlessStatus()
        precondition(Sudoers.probeStarted.wait(timeout: .now() + 0.1) == .timedOut,
                     "Off must reject passive status probes")
        fixture.prepareClamshellPreference()
        precondition(fixture.clamshellSetupRequest == nil, "Off must reject fresh setup")

        AppFeature.setAvailable(true)
        fixture.prepareClamshellPreference()
        precondition(Sudoers.probeStarted.wait(timeout: .now() + 3) == .success)
        let staleProbe = fixture.clamshellSetupRequest!
        AppFeature.setAvailable(false)
        fixture.cancelClamshellSetup()
        Sudoers.releaseProbe.signal()
        AppFeature.setAvailable(true)

        fixture.prepareClamshellPreference()
        precondition(Sudoers.probeStarted.wait(timeout: .now() + 3) == .success)
        Sudoers.releaseProbe.signal()
        for _ in 0..<30 where Sudoers.installReplies.isEmpty {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        precondition(staleProbe.isCancelled)
        precondition(Sudoers.installReplies.count == 1, "Only the new probe may request authorization")

        AppFeature.setAvailable(false)
        fixture.cancelClamshellSetup()
        precondition(!fixture.clamshellSetupInProgress && fixture.clamshellPreferred)
        AppFeature.setAvailable(true)
        fixture.prepareClamshellPreference()
        precondition(Sudoers.probeStarted.wait(timeout: .now() + 3) == .success)
        let current = fixture.clamshellSetupRequest!
        Sudoers.installReplies[0](false)
        Sudoers.releaseProbe.signal()
        for _ in 0..<30 where Sudoers.installReplies.count < 2 {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        precondition(Sudoers.installReplies.count == 2)
        precondition(fixture.clamshellSetupRequest === current && fixture.clamshellPreferred)
        precondition(!fixture.clamshellSetupFailed && fixture.enableCount == 0)

        Sudoers.installReplies[1](true)
        for _ in 0..<30 where fixture.clamshellSetupInProgress {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        precondition(fixture.passwordlessClamshell && fixture.enableCount == 1)
        precondition(fixture.clamshellSetupRequest == nil && !fixture.clamshellSetupInProgress)

        Sudoers.configuredResult = true
        fixture.passwordlessClamshell = false
        fixture.refreshPasswordlessStatus()
        precondition(Sudoers.probeStarted.wait(timeout: .now() + 3) == .success)
        fixture.retirePasswordlessStatusProbe()
        precondition(fixture.clamshellOperationGeneration == 0,
                     "Retiring a status read must not retire closed-lid recovery")
        AppFeature.setAvailable(false)
        Sudoers.releaseProbe.signal()
        try? await Task.sleep(nanoseconds: 200_000_000)
        precondition(!fixture.passwordlessClamshell, "Retired status reply must not publish while off")

        AppFeature.setAvailable(true)
        fixture.refreshPasswordlessStatus()
        precondition(Sudoers.probeStarted.wait(timeout: .now() + 3) == .success)
        Sudoers.releaseProbe.signal()
        for _ in 0..<30 where !fixture.passwordlessClamshell {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        precondition(fixture.passwordlessClamshell, "Re-enable must accept a fresh status reply")
        await checkPreferenceObserver(fixture)
        print("Keep Awake setup and preference observer lifecycle checks passed")
    }

    @MainActor private static func checkPreferenceObserver(_ fixture: SetupFixture) async {
        func announcePreferences() {
            NotificationCenter.default.post(name: UserDefaults.didChangeNotification,
                                            object: UtilityPreferences.standard)
        }

        func nextMainTurn(_ work: @escaping () -> Void = {}) async {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async {
                    work()
                    continuation.resume()
                }
            }
        }

        AppFeature.setAvailable(false)
        fixture.startObservingPreferences()
        precondition(fixture.defaultsObserver == nil, "Cold off must not attach an observer")
        announcePreferences()
        await nextMainTurn()
        precondition(fixture.preferenceSyncs == 0)

        AppFeature.setAvailable(true)
        fixture.startObservingPreferences()
        fixture.startObservingPreferences()
        announcePreferences()
        announcePreferences()
        await nextMainTurn()
        await nextMainTurn()
        precondition(fixture.preferenceSyncs == 1, "The enabled observer coalesces a burst")

        announcePreferences()
        await nextMainTurn {
            AppFeature.setAvailable(false)
            fixture.stopObservingPreferences()
            precondition(fixture.defaultsObserver == nil)
            AppFeature.setAvailable(true)
            fixture.startObservingPreferences()
        }
        await nextMainTurn()
        precondition(fixture.preferenceSyncs == 1, "The retired notification cannot use the new observer")

        announcePreferences()
        await nextMainTurn()
        await nextMainTurn()
        precondition(fixture.preferenceSyncs == 2, "The new observer handles live changes")
        fixture.stopObservingPreferences()
    }

}
