import AppKit
import AnchorUtilities
import Combine
import Defaults
import Foundation

/// Owns the native settings/phone bridge. Detection itself uses file events and
/// a reset deadline, independently of whether the usage card is visible.
@MainActor
final class CodexUsageRecoveryManager {
    static let shared = CodexUsageRecoveryManager()
    private var subscriptions = Set<AnyCancellable>()
    private var started = false
    private var phoneTimer: Timer?
    private var phoneReset: Date?
    private let phoneAdmission = PhonePushAdmission()
    private var phoneAttempts = 0
    private var phoneSendPending = false
    private var wakeObserver: NSObjectProtocol?
    func start() {
        guard !started else { return }
        started = true
        UtilityCodexRecovery.shared.$resetDate.removeDuplicates().sink { [weak self] date in
            guard let self else { return }
            self.retirePhone()
            self.phoneReset = date
            self.phoneAttempts = 0
            if let date { self.schedulePhone(reset: date) }
        }.store(in: &subscriptions)
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    if let self, let date = self.phoneReset { self.schedulePhone(reset: date) }
                }
            }
        Defaults.publisher(.codexUsageWatchEnabled)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] change in
                self?.sync(enabled: change.newValue)
            }
            .store(in: &subscriptions)
        Defaults.publisher(.codexUsageAutoResume).sink { [weak self] _ in
            Task { @MainActor in self?.sync() }
        }.store(in: &subscriptions)
        sync()
    }
    private func sync(enabled: Bool = Defaults[.codexUsageWatchEnabled]) {
        if !enabled { retirePhone() }
        UtilityCodexRecovery.shared.configure(enabled: enabled,
                                             autoResume: Defaults[.codexUsageAutoResume])
    }
    private func retirePhone() {
        phoneTimer?.invalidate()
        phoneTimer = nil
        phoneReset = nil
        phoneSendPending = false
        phoneAdmission.retire()
    }

    private func schedulePhone(reset: Date) {
        phoneTimer?.invalidate(); phoneTimer = nil
        guard Defaults[.codexUsageWatchEnabled], phoneReset == reset, !phoneSendPending,
              Defaults[.codexPhoneLastScheduled] != reset.timeIntervalSince1970 else { return }
        // ntfy rejects delivery more than three days ahead. Use a one-shot
        // deadline to enter that window, and recheck it on wake/relaunch.
        let wait = reset.timeIntervalSinceNow - (3 * 24 * 3600 - 60)
        if wait > 0 {
            phoneTimer = Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { [weak self] _ in
                Task { @MainActor in self?.schedulePhone(reset: reset) }
            }
            return
        }
        let token = phoneAdmission.capture()
        phoneSendPending = true
        PhonePush.send(title: "Codex usage reset", body: "Your Codex usage window has reset.",
                       deliverAt: reset,
                       shouldProceed: phoneAdmission.check { Defaults[.codexUsageWatchEnabled] }) { [weak self] sent in
            Task { @MainActor in
                guard let self, self.phoneAdmission.accepts(token), self.phoneReset == reset else { return }
                self.phoneSendPending = false
                if sent { Defaults[.codexPhoneLastScheduled] = reset.timeIntervalSince1970 }
                else if self.phoneAttempts < 3 {
                    self.phoneAttempts += 1
                    self.phoneTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: false) { [weak self] _ in
                        Task { @MainActor in self?.schedulePhone(reset: reset) }
                    }
                }
            }
        }
    }

}
