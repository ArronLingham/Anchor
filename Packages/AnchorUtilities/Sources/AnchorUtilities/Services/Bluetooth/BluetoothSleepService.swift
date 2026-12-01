// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import IOKit

/// Switches Bluetooth off while the Mac sleeps, so a closed laptop in a bag
/// stops grabbing the headphones the user is listening to elsewhere.
///
/// Unlike the plain sleep-and-wake toggle, the restore is honest: the state
/// found before sleep is remembered, so Bluetooth the user had already turned
/// off is never switched back on for them. The memory is a preference rather
/// than a variable, so a Mac shut down while asleep still gets its Bluetooth
/// back on the next launch instead of staying dark.
///
/// Nothing runs while the feature is off: no observers, no polling, no cost.
final class BluetoothSleepService {
    static let shared = BluetoothSleepService(
        defaults: UtilityPreferences.standard,
        isEnabled: {
            isSupported && AppFeature.bluetoothSleep.isAvailable
                && UtilityPreferences.standard.bool(forKey: DefaultsKey.bluetoothSleepEnabled)
        },
        observe: observeWorkspace,
        isPoweredOn: { isSupported && BluetoothSleepService.isPoweredOn },
        setPowered: { if isSupported { setPowered($0) } },
        prepareOwnership: { UtilityWorkspace.shared.prepareOwnership() }
    )

    static func recoverAtLaunchIfNeeded() {
        guard !AppFeature.bluetoothSleep.isAvailable, isSupported,
              UtilityPreferences.standard.bool(forKey: DefaultsKey.bluetoothSleepRestorePending) else { return }
        shared.restoreIfOwed()
    }

    /// A Bluetooth controller is soldered in or it is not; the answer cannot
    /// change while the Mac is running, so resolve it once.
    static let isSupported: Bool = {
        let service = IOServiceGetMatchingService(kIOMainPortDefault,
                                                  IOServiceMatching("IOBluetoothHCIController"))
        guard service != 0 else { return false }
        IOObjectRelease(service)
        return true
    }()

    typealias Observe = (_ willSleep: @escaping () -> Void, _ didWake: @escaping () -> Void) -> () -> Void

    private let defaults: UserDefaults
    private let isEnabled: () -> Bool
    private let observe: Observe
    private let readPower: () -> Bool
    private let writePower: (Bool) -> Void
    private let prepareOwnership: () -> Void
    private var stopObserving: (() -> Void)?
    private var generation = UUID()

    init(defaults: UserDefaults, isEnabled: @escaping () -> Bool, observe: @escaping Observe,
         isPoweredOn: @escaping () -> Bool, setPowered: @escaping (Bool) -> Void,
         prepareOwnership: @escaping () -> Void = {}) {
        self.defaults = defaults
        self.isEnabled = isEnabled
        self.observe = observe
        readPower = isPoweredOn
        writePower = setPowered
        self.prepareOwnership = prepareOwnership
    }

    func syncWithPreferences() {
        prepareOwnership()
        guard isEnabled() else {
            stop()
            return
        }
        guard stopObserving == nil else { return }
        // Recover a previous run's debt when observation starts. Repeated sync
        // in the same session cannot turn the radio back on before wake.
        restoreIfOwed()
        let generation = generation
        stopObserving = observe({ [weak self] in
            guard let self, self.accepts(generation) else { return }
            self.macWillSleep()
        }, { [weak self] in
            guard let self, self.accepts(generation) else { return }
            self.restoreIfOwed()
        })
    }

    private func accepts(_ generation: UUID) -> Bool {
        self.generation == generation && stopObserving != nil && isEnabled()
    }

    func stop() {
        generation = UUID()
        let cancel = stopObserving
        stopObserving = nil
        cancel?()
        restoreIfOwed()
    }

    private func macWillSleep() {
        let plan = BluetoothSleepSupport.sleepPlan(
            isPoweredOn: readPower(),
            restoresOnWake: defaults.bool(forKey: DefaultsKey.bluetoothSleepRestoreOnWake))
        guard plan.powersOff else { return }
        defaults.set(plan.owesRestore, forKey: DefaultsKey.bluetoothSleepRestorePending)
        writePower(false)
    }

    private func restoreIfOwed() {
        guard defaults.bool(forKey: DefaultsKey.bluetoothSleepRestorePending) else { return }
        if BluetoothSleepSupport.restores(owesRestore: true, isPoweredOn: readPower()) {
            writePower(true)
        }
        // Keep the debt when the controller is missing or rejected the write.
        if readPower() {
            defaults.set(false, forKey: DefaultsKey.bluetoothSleepRestorePending)
        }
    }

    private static func observeWorkspace(willSleep: @escaping () -> Void, didWake: @escaping () -> Void) -> () -> Void {
        let center = NSWorkspace.shared.notificationCenter
        let observers = [
            center.addObserver(forName: NSWorkspace.willSleepNotification,
                               object: nil, queue: .main) { _ in willSleep() },
            center.addObserver(forName: NSWorkspace.didWakeNotification,
                               object: nil, queue: .main) { _ in didWake() },
        ]
        return { for observer in observers { center.removeObserver(observer) } }
    }

    // MARK: Controller power

    private typealias PowerGet = @convention(c) () -> Int32
    private typealias PowerSet = @convention(c) (Int32) -> Void

    /// The Bluetooth controller's power switch, the same pair the menu bar
    /// item uses. Resolved once and guarded: without it the feature simply
    /// does nothing rather than pretending to work.
    private static let controllerPower: (get: PowerGet, set: PowerSet)? = {
        let path = "/System/Library/Frameworks/IOBluetooth.framework/IOBluetooth"
        guard let handle = dlopen(path, RTLD_LAZY),
              let getSymbol = dlsym(handle, "IOBluetoothPreferenceGetControllerPowerState"),
              let setSymbol = dlsym(handle, "IOBluetoothPreferenceSetControllerPowerState")
        else { return nil }
        return (unsafeBitCast(getSymbol, to: PowerGet.self),
                unsafeBitCast(setSymbol, to: PowerSet.self))
    }()

    private static var isPoweredOn: Bool {
        guard let controllerPower else { return false }
        return controllerPower.get() != 0
    }

    private static func setPowered(_ on: Bool) {
        controllerPower?.set(on ? 1 : 0)
    }
}
