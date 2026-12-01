import Combine
import Foundation

final class FeatureRuntime {
    static let shared = FeatureRuntime()
    var canStartProtectedOperation = true
}

final class JunkCleaner {
    enum Phase: Equatable {
        case idle, scanning, results, cleaning
        case done(freed: Int64, failed: Int)
    }

    static let shared = JunkCleaner()
    @Published var phase = Phase.idle
    let selectedCount = 1
    var scans = 0
    var moves = 0

    func scan(attended: Bool) {
        scans += 1
        phase = .scanning
    }

    func cleanSelected(escalate: Bool) {
        moves += 1
        phase = .cleaning
    }

    func reset() { phase = .idle }
}

@main
struct CleanerSchedulerDisablementTests {
    @MainActor
    static func main() async {
        func drainMainQueue() async {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }

        var generation = CleanerSchedulerGeneration()
        let first = generation.capture()
        precondition(generation.accepts(first, enabled: true))
        precondition(!generation.accepts(first, enabled: false))
        generation.retire()
        precondition(!generation.accepts(first, enabled: true))
        precondition(generation.accepts(generation.capture(), enabled: true))

        let scheduler = CleanerScheduler()
        let cleaner = JunkCleaner.shared
        let runtime = FeatureRuntime.shared
        runtime.canStartProtectedOperation = false
        scheduler.runAutomaticCleanup()
        precondition(cleaner.scans == 0 && scheduler.retryCount == 1)

        runtime.canStartProtectedOperation = true
        scheduler.runAutomaticCleanup()
        precondition(cleaner.phase == .scanning && cleaner.scans == 1)
        runtime.canStartProtectedOperation = false
        cleaner.phase = .results
        await drainMainQueue()
        precondition(cleaner.moves == 0 && cleaner.phase == .idle)
        precondition(scheduler.finishedMoves == 0 && scheduler.retryCount == 2)

        runtime.canStartProtectedOperation = true
        scheduler.runAutomaticCleanup()
        cleaner.phase = .results
        await drainMainQueue()
        precondition(cleaner.moves == 1 && cleaner.phase == .cleaning)
        scheduler.generation.retire()
        scheduler.isEnabled = false
        cleaner.phase = .done(freed: 100, failed: 0)
        await drainMainQueue()
        precondition(scheduler.finishedMoves == 1, "Accepted cleanup must record its result")

        print("Cleaner scheduler admission, retry and accepted completion passed")
    }
}
