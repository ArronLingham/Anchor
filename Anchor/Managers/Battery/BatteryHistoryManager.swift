/*
 * Anchor
 * Derived from Atoll (DynamicIsland), itself derived from boring.notch.
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program. If not, see <https://www.gnu.org/licenses/>.
 */

import Combine
import Defaults
import Foundation

/// A single battery reading.
struct BatterySample: Codable, Equatable {
    let at: Date
    let level: Float
    let charging: Bool
}

/// Battery level over the last 24 hours. Category 8.
///
/// Records nothing on a timer. `BatteryActivityManager` already owns an
/// `IOPSNotificationCreateRunLoopSource`, which the OS signals when the power
/// source actually changes, so this subscribes to that and writes a sample only
/// when the level or charging state moves. On a machine sitting at 100% plugged
/// in, that is zero samples per hour.
@MainActor
final class BatteryHistoryManager: ObservableObject {
    private static weak var existing: BatteryHistoryManager?
    private static var terminationReserved = false
    static let shared: BatteryHistoryManager = {
        let manager = BatteryHistoryManager()
        existing = manager
        return manager
    }()

    /// Oldest first. Capped by age, not by count — see `retention`.
    @Published private(set) var samples: [BatterySample] = []

    private let retention: TimeInterval = 24 * 60 * 60

    /// Enough to draw a smooth 24 h line without unbounded growth if something
    /// upstream ever starts chattering.
    private let maxSamples = 720

    private var observerID: Int?
    private var observerGeneration = UUID()
    private var cancellables = Set<AnyCancellable>()
    private var saveWorkItem: DispatchWorkItem?
    private var revision = 0
    private let store = Store()

    private var storeURL: URL {
        AppSupportDirectory.root.appendingPathComponent("battery-history.json")
    }

    private init() {
        // Defer disk and IOKit work until after the main run loop starts. The store
        // touches disk, and subscribing reaches into IOKit.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.load()
            Defaults.publisher(.enableBatteryHistory, options: [])
                .receive(on: DispatchQueue.main)
                .sink { [weak self] change in
                    if change.newValue { self?.syncToSettings() } else { self?.stop() }
                }
                .store(in: &self.cancellables)
            self.syncToSettings()
        }
    }

    private func syncToSettings() {
        if Defaults[.enableBatteryHistory] { start() } else { stop() }
    }

    private func start() {
        guard Defaults[.enableBatteryHistory], observerID == nil, !Self.terminationReserved else { return }
        let manager = BatteryActivityManager.shared
        let generation = observerGeneration
        observerID = manager.addObserver { [weak self] event in
            Task { @MainActor [weak self] in self?.handle(event, generation: generation) }
        }
        // Seed with where we are now, so a fresh install draws something.
        let info = manager.initializeBatteryInfo()
        record(level: info.currentCapacity, charging: info.isCharging)
    }

    private func stop() {
        observerGeneration = UUID()
        if let observerID {
            BatteryActivityManager.shared.removeObserver(byId: observerID)
        }
        observerID = nil
        if let saveWorkItem {
            saveWorkItem.cancel()
            self.saveWorkItem = nil
            save()
        }
    }

    private func handle(_ event: BatteryActivityManager.BatteryEvent, generation: UUID) {
        guard Defaults[.enableBatteryHistory], observerID != nil,
              observerGeneration == generation else { return }
        let last = samples.last
        switch event {
        case let .batteryLevelChanged(level):
            record(level: level, charging: last?.charging ?? false)
        case let .isChargingChanged(isCharging):
            record(level: last?.level ?? 0, charging: isCharging)
        case let .powerSourceChanged(isPluggedIn):
            record(level: last?.level ?? 0, charging: isPluggedIn)
        default:
            break
        }
    }

    private func record(level: Float, charging: Bool) {
        guard level > 0, !Self.terminationReserved else { return }
        let now = Date()

        // The OS can signal several times for one real change. Collapse a
        // repeat that says nothing new.
        if let last = samples.last,
           last.level == level,
           last.charging == charging,
           now.timeIntervalSince(last.at) < 60
        {
            return
        }

        samples.append(BatterySample(at: now, level: level, charging: charging))
        prune(now: now)
        revision += 1
        scheduleSave()
    }

    private func prune(now: Date) {
        let cutoff = now.addingTimeInterval(-retention)
        if let first = samples.first, first.at < cutoff {
            samples.removeAll { $0.at < cutoff }
        }
        if samples.count > maxSamples {
            samples.removeFirst(samples.count - maxSamples)
        }
    }

    /// Coalesced — a burst of events writes the file once.
    private func scheduleSave() {
        saveWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.saveWorkItem = nil
            self?.save()
        }
        saveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
    }

    private func save() {
        let snapshot = samples
        let url = storeURL
        let revision = revision
        store.queue.async { [store] in
            try? store.write(snapshot, revision: revision, to: url)
        }
    }

    private func flush() throws {
        guard revision > 0 else { return }
        let snapshot = samples
        let revision = revision
        let url = storeURL
        // Finish older queued writes before saving the latest accepted samples.
        try store.queue.sync {
            try store.write(snapshot, revision: revision, to: url)
        }
        saveWorkItem?.cancel()
        saveWorkItem = nil
    }

    static func reserveTermination() throws -> () -> Void {
        try existing?.flush()
        terminationReserved = true
        return {
            terminationReserved = false
            existing?.syncToSettings()
        }
    }

    private final class Store: @unchecked Sendable {
        let queue = DispatchQueue(label: "com.arronlingham.Anchor.batteryHistory", qos: .utility)
        // Accessed only on queue. Advance only after an atomic write succeeds.
        private var persistedRevision = 0

        func write(_ samples: [BatterySample], revision: Int, to url: URL) throws {
            guard revision > persistedRevision else { return }
            let data = try JSONEncoder().encode(samples)
            try data.write(to: url, options: [.atomic])
            persistedRevision = revision
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: storeURL),
              let decoded = try? JSONDecoder().decode([BatterySample].self, from: data)
        else { return }
        samples = decoded
        prune(now: Date())
    }

    /// Percentage points gained or lost over the recorded window.
    var netChange: Float? {
        guard let first = samples.first, let last = samples.last, samples.count > 1
        else { return nil }
        return last.level - first.level
    }
}
