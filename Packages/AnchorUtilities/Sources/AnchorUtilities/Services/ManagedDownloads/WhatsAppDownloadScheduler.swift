// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Combine
import Foundation

/// Runs one lightweight pass per day while automatic WhatsApp cleanup is on.
/// Missed passes are recovered after launch/wake, and nothing remains alive
/// when either the feature or the automation is off.
final class WhatsAppDownloadScheduler: ObservableObject {
    static let shared = WhatsAppDownloadScheduler()

    @Published private(set) var nextFire: Date?

    private var timer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var clockObservers: [NSObjectProtocol] = []
    private var runObserver: AnyCancellable?
    private var generation = 0

    private init() {}

    private var isEnabled: Bool {
        let defaults = UtilityPreferences.standard
        return AppFeature.cleaner.isAvailable && WhatsAppDownloadSupport.isEnabled
            && defaults.bool(forKey: DefaultsKey.whatsAppDownloadsAutomaticEnabled)
            && defaults.bool(forKey: DefaultsKey.whatsAppDownloadsAccessConfirmed)
    }

    func syncWithPreferences() {
        UtilityWorkspace.shared.prepareOwnership()
        let defaults = UtilityPreferences.standard
        guard AppFeature.cleaner.isAvailable,
              WhatsAppDownloadSupport.isEnabled,
              defaults.bool(forKey: DefaultsKey.whatsAppDownloadsAutomaticEnabled),
              defaults.bool(forKey: DefaultsKey.whatsAppDownloadsAccessConfirmed) else {
            stop()
            return
        }
        if defaults.double(forKey: DefaultsKey.whatsAppDownloadsAutomaticStartDate) <= 0,
           !defaults.bool(forKey: DefaultsKey.whatsAppDownloadsIncludeExisting) {
            defaults.set(Date().timeIntervalSince1970,
                         forKey: DefaultsKey.whatsAppDownloadsAutomaticStartDate)
        }
        installObservers()
        scheduleNext()
    }

    func stop() {
        generation &+= 1
        timer?.invalidate()
        timer = nil
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
        wakeObserver = nil
        for observer in clockObservers { NotificationCenter.default.removeObserver(observer) }
        clockObservers = []
        runObserver = nil
        nextFire = nil
    }

    private func installObservers() {
        guard wakeObserver == nil else { return }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.scheduleNext() }
        clockObservers = [NSNotification.Name.NSSystemTimeZoneDidChange,
                          NSNotification.Name.NSSystemClockDidChange].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil,
                                                   queue: .main) { [weak self] _ in
                self?.scheduleNext()
            }
        }
    }

    private func scheduleNext() {
        guard AppFeature.cleaner.isAvailable,
              WhatsAppDownloadSupport.isEnabled,
              UtilityPreferences.standard.bool(
                forKey: DefaultsKey.whatsAppDownloadsAutomaticEnabled),
              UtilityPreferences.standard.bool(
                forKey: DefaultsKey.whatsAppDownloadsAccessConfirmed) else { return }
        guard !WhatsAppDownloadOrganizer.shared.hasPendingPartialUndo else {
            timer?.invalidate()
            timer = nil
            nextFire = nil
            return
        }
        let now = Date()
        let lastStamp = UtilityPreferences.standard.double(
            forKey: DefaultsKey.whatsAppDownloadsLastAutoRun)
        let lastRun = lastStamp > 0 ? Date(timeIntervalSince1970: lastStamp) : nil
        let fireDate: Date
        if WhatsAppDownloadSupport.missedAutomaticCheck(now: now, lastRun: lastRun) {
            fireDate = now.addingTimeInterval(120)
        } else {
            guard let next = WhatsAppDownloadSupport.nextAutomaticCheck(after: now) else { return }
            fireDate = next
        }
        schedule(at: fireDate)
    }

    private func schedule(at date: Date) {
        guard isEnabled else { return }
        timer?.invalidate()
        let scheduledGeneration = generation
        let timer = Timer(fire: date, interval: 0, repeats: false) { [weak self] _ in
            guard let self, self.generation == scheduledGeneration else { return }
            self.runAutomaticCleanup()
        }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        nextFire = date
    }

    private func runAutomaticCleanup() {
        guard isEnabled else { stop(); return }
        guard FeatureRuntime.shared.canStartProtectedOperation else {
            schedule(at: Date().addingTimeInterval(600))
            return
        }
        let runGeneration = generation
        let manager = WhatsAppDownloadManager.shared
        let organizer = WhatsAppDownloadOrganizer.shared
        guard !organizer.hasPendingPartialUndo else {
            timer?.invalidate()
            timer = nil
            nextFire = nil
            return
        }
        let userIsReviewing = manager.phase == .results && manager.reviewVisible
        guard runObserver == nil,
              !organizer.isBusy,
              manager.phase != .scanning,
              manager.phase != .cleaning,
              !userIsReviewing else {
            schedule(at: Date().addingTimeInterval(600))
            return
        }

        runObserver = manager.$phase
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] phase in
                guard let self else { return }
                guard self.generation == runGeneration else { return }
                guard self.isEnabled else { self.stop(); return }
                switch phase {
                case .results:
                    guard !organizer.isBusy, !organizer.hasPendingPartialUndo else {
                        self.runObserver = nil
                        self.scheduleNext()
                        return
                    }
                    // The person may have opened the review while the pass's
                    // scan was in flight; automation must never rewrite their
                    // checkboxes or clean under their eyes. Step aside and
                    // try again later.
                    guard !manager.reviewVisible else {
                        self.runObserver = nil
                        self.schedule(at: Date().addingTimeInterval(600))
                        return
                    }
                    manager.selectAutomaticRules()
                    let admitted = manager.selectedCount > 0
                        ? manager.cleanSelected(automatic: true)
                        : manager.completeAutomaticWithoutCleaning()
                    if !admitted {
                        self.runObserver = nil
                        self.schedule(at: Date().addingTimeInterval(600))
                    }
                case let .done(moved, bytes, failed):
                    self.finishRun(moved: moved, bytes: bytes, failed: failed)
                case .failed:
                    if FeatureRuntime.shared.canStartProtectedOperation {
                        self.finishRun(moved: 0, bytes: 0, failed: 1, notify: false)
                    } else {
                        self.runObserver = nil
                        self.schedule(at: Date().addingTimeInterval(600))
                    }
                default:
                    break
                }
            }
        manager.scan()
    }

    private func finishRun(moved: Int, bytes: Int64, failed: Int, notify: Bool = true) {
        runObserver = nil
        UtilityPreferences.standard.set(Date().timeIntervalSince1970,
                                  forKey: DefaultsKey.whatsAppDownloadsLastAutoRun)
        if notify, UtilityPreferences.standard.bool(forKey: DefaultsKey.whatsAppDownloadsNotify) {
            let strings = FeatureStrings.whatsAppDownloads(L10n.shared.language)
            let body = String(format: strings.notificationFormat, moved,
                              ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file), failed)
            Notifier.post(title: strings.notificationTitle, body: body)
        }
        scheduleNext()
    }
}
