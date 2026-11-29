import Foundation
import SwiftUI

struct TimerPreset { let id: UUID; let color: Color }
enum Defaults {
    struct Key<Value> { let value: Value }
    static subscript<Value>(_ key: Key<Value>) -> Value { key.value }
}
extension Defaults.Key where Value == Bool {
    static let enableTimerFeature = Self(value: true)
    static let mirrorSystemTimer = Self(value: true)
}
extension Defaults.Key where Value == [TimerPreset] {
    static let timerPresets = Self(value: [])
}
@MainActor final class FocusSessionManager {
    static let shared = FocusSessionManager()
    func restoreIfNeeded() {}
}

@main struct Checks {
    @MainActor static func main() async throws {
        let timer = TimerManager.shared
        timer.startTimer(duration: 30)
        timer.stopTimer()
        timer.adoptExternalTimer(name: "New Clock timer", totalDuration: 90, remaining: 90, isPaused: false)
        try await Task.sleep(for: .milliseconds(3150))
        precondition(timer.isExternalTimerActive && timer.timerName == "New Clock timer")
        timer.completeExternalTimer()
        timer.scheduleCompletedExternalTimerCleanup()
        timer.updateExternalTimer(remaining: 120, totalDuration: 120, isPaused: false, name: "Replacement")
        try await Task.sleep(for: .milliseconds(3350))
        precondition(timer.isExternalTimerActive && timer.timerName == "Replacement")
        timer.completeExternalTimer()
        timer.scheduleCompletedExternalTimerCleanup()
        try await Task.sleep(for: .milliseconds(3350))
        precondition(timer.activeSource == .none && !timer.isTimerActive)
        print("Mirrored timer handoff and completed cleanup checks passed")
    }
}
