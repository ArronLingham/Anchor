// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Darwin
import Foundation

final class PortManagerService: ObservableObject {
    private static let serviceSlot = FeatureServiceSlot<PortManagerService>([.portManager], make: { PortManagerService() }, onDisable: { $0.releaseResources() })
    static var shared: PortManagerService { serviceSlot.value }
    static var existing: PortManagerService? { serviceSlot.existing }

    private let lifecycleLock = NSLock()
    private var refreshGeneration = UUID()

    struct ActionTicket {
        fileprivate let generation: UUID
        fileprivate let kill: KillProcessService.ActionTicket
    }

    private func currentGeneration() -> UUID {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        return refreshGeneration
    }

    private func accepts(_ generation: UUID) -> Bool {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        return refreshGeneration == generation
    }

    @discardableResult
    func releaseResources() -> Bool {
        lifecycleLock.lock()
        refreshGeneration = UUID()
        lifecycleLock.unlock()
        entries = []
        isRefreshing = false
        hasLoadedOnce = false
        refreshFailed = false
        return true
    }

    @Published private(set) var entries: [PortManagerEntry] = []
    @Published var query = ""
    @Published private(set) var isRefreshing = false
    @Published private(set) var hasLoadedOnce = false
    @Published private(set) var refreshFailed = false

    var filteredEntries: [PortManagerEntry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return entries }
        return entries.filter { "\($0.port) \($0.processName) \($0.pid) \($0.address)".lowercased().contains(q) }
    }

    func refresh() {
        guard AppFeature.portManager.isAvailable else { return }
        guard !isRefreshing else { return }
        let generation = currentGeneration()
        isRefreshing = true
        refreshFailed = false
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Self.snapshot()
            DispatchQueue.main.async {
                guard self.accepts(generation), AppFeature.portManager.isAvailable else { return }
                if let result {
                    self.entries = result
                    self.hasLoadedOnce = true
                }
                self.refreshFailed = result == nil
                self.isRefreshing = false
            }
        }
    }

    func captureActionTicket() -> ActionTicket? {
        guard AppFeature.portManager.isAvailable, AppFeature.killProcess.isAvailable,
              let kill = KillProcessService.shared.captureActionTicket() else { return nil }
        return ActionTicket(generation: currentGeneration(), kill: kill)
    }

    func acceptsAction(_ ticket: ActionTicket) -> Bool {
        acceptsFeatureAction(ticket) && KillProcessService.existing?.acceptsAction(ticket.kill) == true
    }

    private func acceptsFeatureAction(_ ticket: ActionTicket) -> Bool {
        AppFeature.portManager.isAvailable && accepts(ticket.generation)
    }

    func terminate(_ entry: PortManagerEntry, force: Bool, ticket: ActionTicket) {
        guard acceptsAction(ticket), let startedAt = entry.startedAt,
              let killService = KillProcessService.existing else { return }
        killService.kill(pid: entry.pid, name: entry.processName, startedAt: startedAt,
                         force: force, ticket: ticket.kill,
                         shouldProceed: { [weak self] in self?.acceptsFeatureAction(ticket) == true }) { [weak self] in
            guard let self, self.acceptsFeatureAction(ticket) else { return }
            self.refresh()
        }
    }

    private static func startTimes() -> [pid_t: UInt64] {
        let estimatedCount = max(1, Int(proc_listallpids(nil, 0)))
        var pids = [pid_t](repeating: 0, count: estimatedCount + 32)
        let count = pids.withUnsafeMutableBytes { buffer in
            proc_listallpids(buffer.baseAddress, Int32(buffer.count))
        }
        guard count > 0 else { return [:] }
        var identities: [pid_t: UInt64] = [:]
        for pid in pids.prefix(min(Int(count), pids.count)) where pid > 0 {
            identities[pid] = KillProcessService.startTime(for: pid)
        }
        return identities
    }

    private static func snapshot() -> [PortManagerEntry]? {
        let identities = startTimes()
        let result = Shell.run("/usr/sbin/lsof", ["-nP", "+c0", "-iTCP", "-sTCP:LISTEN", "-F", "pcnPT"])
        // Negative status means Shell.run hit its own timeout — always bail.
        guard result.status >= 0 else { return nil }
        let parsed = PortManagerSupport.parseLsof(result.output).map { entry in
            // Only the same process observed across the entire listing may
            // be terminated. New or reused PIDs remain visible without actions
            // until a subsequent refresh can establish their identity.
            let startedAt = identities[entry.pid]
            let stable = startedAt != nil && startedAt == KillProcessService.startTime(for: entry.pid)
            return PortManagerEntry(port: entry.port,
                             protocolName: entry.protocolName,
                             address: entry.address,
                             pid: entry.pid,
                             processName: entry.processName,
                             startedAt: stable ? startedAt : nil)
        }
        // lsof exits 1 when no listening sockets are found or when it prints a
        // warning. Both cases yield a clean result: an empty list or the parsed rows.
        // A negative status code above (timeout) is the only infrastructure failure.
        return parsed
    }
}
