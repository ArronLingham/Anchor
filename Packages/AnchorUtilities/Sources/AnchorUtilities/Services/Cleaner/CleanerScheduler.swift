// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Combine

struct CleanerSchedulerGeneration {
    private(set) var value = 0

    mutating func retire() {
        value &+= 1
    }

    func capture() -> Int { value }

    func accepts(_ ticket: Int, enabled: Bool) -> Bool {
        enabled && ticket == value
    }
}

/// Runs the safe part of the cleanup on a schedule the user picked: daily or
/// weekly at a chosen time. Only ever cleans what a manual scan would start
/// with already checked (the safe groups), everything still goes to the
/// Trash, and an optional notification reports the outcome. Nothing exists
/// while the schedule is off: no timer, no observers, no cost.
final class CleanerScheduler: ObservableObject {
    static let shared = CleanerScheduler()

    /// When the next automatic pass fires; the interface shows this line so
    /// arming the schedule gives visible confirmation on the spot.
    @Published private(set) var nextFire: Date?

    private var timer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var clockObservers: [NSObjectProtocol] = []
    private var runObserver: AnyCancellable?
    private var activeRun: UUID?
    private var acceptedMove = false
    private var generation = CleanerSchedulerGeneration()

    private init() {}

    private var isEnabled: Bool {
        AppFeature.cleaner.isAvailable && settings.frequency != .off
    }

    func syncWithPreferences() {
        UtilityWorkspace.shared.prepareOwnership()
        let frequency = CleanerSchedule.Frequency.sanitized(
            UtilityPreferences.standard.string(forKey: DefaultsKey.cleanerScheduleFrequency) ?? "off")
        guard AppFeature.cleaner.isAvailable, frequency != .off else {
            stop()
            return
        }
        installWakeObserver()
        scheduleNext()
    }

    func stop() {
        generation.retire()
        timer?.invalidate()
        timer = nil
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
        wakeObserver = nil
        for observer in clockObservers { NotificationCenter.default.removeObserver(observer) }
        clockObservers = []
        let cleaner = JunkCleaner.existing
        // Keep the observer even if a completed move is awaiting delivery.
        if !acceptedMove {
            let wasRunning = activeRun != nil
            activeRun = nil
            runObserver = nil
            if wasRunning, cleaner?.phase == .scanning || cleaner?.phase == .results {
                cleaner?.reset()
            }
        }
        if nextFire != nil { nextFire = nil }
    }

    private func installWakeObserver() {
        guard wakeObserver == nil else { return }
        let ticket = generation.capture()
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil, queue: .main) { [weak self] _ in
            // A fire date that passed during sleep never triggers its timer;
            // recomputing catches the miss within a couple of minutes.
            guard let self, self.generation.accepts(ticket, enabled: self.isEnabled) else { return }
            self.scheduleNext()
        }
        // The chosen time means the user's wall clock: when the time zone
        // or the system clock changes, the armed fire date is stale and the
        // schedule recomputes against the new local time.
        clockObservers = [NSNotification.Name.NSSystemTimeZoneDidChange,
                          NSNotification.Name.NSSystemClockDidChange].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil,
                                                   queue: .main) { [weak self] _ in
                guard let self, self.generation.accepts(ticket, enabled: self.isEnabled) else { return }
                self.scheduleNext()
            }
        }
    }

    private var settings: (frequency: CleanerSchedule.Frequency, hour: Int, minute: Int, weekday: Int) {
        let defaults = UtilityPreferences.standard
        return (CleanerSchedule.Frequency.sanitized(
                    defaults.string(forKey: DefaultsKey.cleanerScheduleFrequency) ?? "off"),
                defaults.integer(forKey: DefaultsKey.cleanerScheduleHour),
                defaults.integer(forKey: DefaultsKey.cleanerScheduleMinute),
                defaults.integer(forKey: DefaultsKey.cleanerScheduleWeekday))
    }

    private func scheduleNext() {
        guard isEnabled else { stop(); return }
        let current = settings

        let defaults = UtilityPreferences.standard
        let lastRunStamp = defaults.double(forKey: DefaultsKey.cleanerLastAutoRun)
        let lastRun = lastRunStamp > 0 ? Date(timeIntervalSince1970: lastRunStamp) : nil

        let fireDate: Date
        if CleanerSchedule.missedRun(now: Date(), lastRun: lastRun,
                                     frequency: current.frequency,
                                     hour: current.hour, minute: current.minute,
                                     weekday: current.weekday) {
            // Missed while the Mac was off: run soon, not the instant the
            // app comes up, so launch stays snappy.
            fireDate = Date().addingTimeInterval(120)
        } else if let next = CleanerSchedule.nextFireDate(after: Date(),
                                                          frequency: current.frequency,
                                                          hour: current.hour, minute: current.minute,
                                                          weekday: current.weekday) {
            fireDate = next
        } else {
            return
        }
        schedule(at: fireDate)
    }

    private func schedule(at fireDate: Date) {
        guard isEnabled else { stop(); return }
        timer?.invalidate()
        let scheduledGeneration = generation.capture()
        let timer = Timer(fire: fireDate, interval: 0, repeats: false) { [weak self] timer in
            guard let self, self.timer === timer,
                  self.generation.accepts(scheduledGeneration, enabled: self.isEnabled) else { return }
            self.runAutomaticCleanup()
        }
        // Tight tolerance: one shot a day costs nothing, and a schedule that
        // fires a minute late reads as broken to anyone testing it.
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        if nextFire != fireDate { nextFire = fireDate }
    }

    /// One automatic pass: scan, clean exactly what the scan pre checked
    /// (the safe groups), record the outcome, leave the tool idle again.
    private func runAutomaticCleanup() {
        guard isEnabled else { stop(); return }
        // Do not claim or record a scheduled pass while host exit is pending.
        guard FeatureRuntime.shared.canStartProtectedOperation else {
            schedule(at: Date().addingTimeInterval(600))
            return
        }
        let runGeneration = generation.capture()
        let cleaner = JunkCleaner.shared
        guard cleaner.phase == .idle, runObserver == nil else {
            // The user is in the middle of a manual session: their review
            // wins. Try again in ten minutes instead of losing the day.
            schedule(at: Date().addingTimeInterval(600))
            return
        }

        let run = UUID()
        activeRun = run
        // dropFirst: a published property replays its CURRENT value (.idle)
        // to every new subscriber, and that echo must not be read as "the
        // user interrupted the pass" before the pass even started.
        runObserver = cleaner.$phase
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] phase in
                guard let self, self.activeRun == run else { return }
                // Completion belongs to an accepted file operation. Preserve
                // its accounting even if scheduling was switched off while it ran.
                if case let .done(freed, failed) = phase, self.acceptedMove {
                    self.finishRun(freed: freed, failed: failed, ticket: runGeneration)
                    return
                }
                guard self.generation.accepts(runGeneration, enabled: self.isEnabled) else { return }
                switch phase {
                case .results:
                    guard cleaner.phase == .results else { return }
                    guard FeatureRuntime.shared.canStartProtectedOperation else {
                        self.activeRun = nil
                        self.runObserver = nil
                        cleaner.reset()
                        self.schedule(at: Date().addingTimeInterval(600))
                        return
                    }
                    // The scan pre checks exactly the safe groups; an
                    // automatic run takes that selection as is.
                    if cleaner.selectedCount > 0 {
                        cleaner.cleanSelected(escalate: false)
                        self.acceptedMove = cleaner.phase == .cleaning
                    } else {
                        self.finishRun(freed: 0, failed: 0, ticket: runGeneration)
                    }
                case .idle:
                    // The user (or a reset) interrupted the automatic pass.
                    self.activeRun = nil
                    self.runObserver = nil
                    self.scheduleNext()
                default:
                    break
                }
            }
        cleaner.scan(attended: false)
    }

    private func finishRun(freed: Int64, failed: Int, ticket: Int) {
        let expectedPhase: JunkCleaner.Phase = acceptedMove ? .done(freed: freed, failed: failed) : .results
        acceptedMove = false
        activeRun = nil
        runObserver = nil
        if let cleaner = JunkCleaner.existing, cleaner.phase == expectedPhase { cleaner.reset() }
        let defaults = UtilityPreferences.standard
        defaults.set(Date().timeIntervalSince1970, forKey: DefaultsKey.cleanerLastAutoRun)
        defaults.set(freed, forKey: DefaultsKey.cleanerLastAutoFreed)
        defaults.set(failed, forKey: DefaultsKey.cleanerLastAutoFailed)
        if isEnabled {
            if generation.accepts(ticket, enabled: true) {
                notifyIfWanted(freed: freed, failed: failed)
            }
            scheduleNext()
        }
    }

    /// Reports the outcome when the user asked to be told, through the
    /// app's regular notifier (which drops the note quietly if macOS
    /// notifications are not allowed). Even a run that found nothing posts,
    /// so a fresh schedule gives proof of life on its first pass.
    private func notifyIfWanted(freed: Int64, failed: Int) {
        guard UtilityPreferences.standard.bool(forKey: DefaultsKey.cleanerScheduleNotify) else { return }
        let strings = L10n.shared.s
        var sentences: [String] = []
        if freed > 0 {
            sentences.append(String(format: strings.cleanerAutoNotificationFormat,
                                    ByteCountFormatter.string(fromByteCount: freed, countStyle: .file)))
        }
        // An unattended pass never escalates, so what it left behind has to
        // be said or a deferred find reads like one that was never there.
        if failed > 0 {
            sentences.append(strings.uninstallerSomeFailed)
        }
        if sentences.isEmpty { sentences.append(strings.cleanerNothingFound) }
        Notifier.post(title: strings.cleanerScheduleTitle, body: sentences.joined(separator: " "))
    }
}
