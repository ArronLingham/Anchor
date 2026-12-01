// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Darwin
import Foundation

/// One row of the live process list: either a single process, or - when
/// grouping is on - a responsible app with every helper process it owns
/// folded into it (`groupedCount > 1`).
struct KillProcessEntry: Identifiable, Equatable {
    let pid: pid_t
    let ppid: pid_t
    let name: String
    let path: String
    let cpuPercent: Double
    let memoryBytes: Double
    let isRegularApp: Bool
    let bundleURL: URL?
    let groupedCount: Int
    let isProtected: Bool
    /// Kernel start time in microseconds. A PID alone is reusable and is not a
    /// safe identity for a destructive action confirmed from an old row.
    let startedAt: UInt64?

    var id: pid_t { pid }
}

/// Lists every running process (via `ps`, the same source
/// `ProcessUsageService` uses for the resource breakdown) and kills,
/// force-kills, restarts, or tears down whole process trees. Backs both the
/// Kill Process settings page and its Command Bar rows, which share this
/// service's cache instead of shelling out twice.
final class KillProcessService: ObservableObject {
    private static let serviceSlot = FeatureServiceSlot<KillProcessService>([.killProcess], make: { KillProcessService() }, onDisable: { $0.releaseResources() })
    static var shared: KillProcessService { serviceSlot.value }
    static var existing: KillProcessService? { serviceSlot.existing }

    private var refreshGeneration = UUID()
    private let actionLock = NSLock()
    private var actionGeneration = UUID()

    @discardableResult
    func releaseResources() -> Bool {
        refreshGeneration = UUID()
        actionLock.withLock { actionGeneration = UUID() }
        cancelPendingRestart()
        entries = []
        isRefreshing = false
        hasLoadedOnce = false
        cacheLock.lock(); lastRefresh = 0; cacheLock.unlock()
        return true
    }


    enum SortBy: String {
        case cpu, memory, name, pid
    }

    private enum DirectKillResult {
        case killed, alreadyGone, needsAdmin, failed, stale
    }

    private struct KillTarget {
        let pid: pid_t
        let startedAt: UInt64
    }

    private struct AdminKillTarget {
        let target: KillTarget
        let startDescription: String
    }

    struct ActionTicket {
        fileprivate let generation: UUID
        fileprivate let system: UUID
    }

    @Published private(set) var entries: [KillProcessEntry] = []
    @Published var query: String = ""
    @Published private(set) var sortBy: SortBy
    @Published private(set) var sortAscending: Bool
    @Published private(set) var groupRelated: Bool
    @Published private(set) var isRefreshing = false
    /// True once a `ps` snapshot has completed successfully at least once, so
    /// the view can tell "still loading for the first time" apart from
    /// "search matched nothing" - both look like an empty `entries` array
    /// otherwise.
    @Published private(set) var hasLoadedOnce = false

    private let cacheLock = NSLock()
    private var lastRefresh: TimeInterval = 0
    private let cacheFreshSeconds: TimeInterval = 3

    private var restartObserver: NSObjectProtocol?
    private var pendingRestart: UUID?

    private init() {
        sortBy = SortBy(rawValue: UtilityPreferences.standard.string(forKey: DefaultsKey.killProcessSortBy) ?? "cpu") ?? .cpu
        sortAscending = UtilityPreferences.standard.bool(forKey: DefaultsKey.killProcessSortAscending)
        groupRelated = UtilityPreferences.standard.bool(forKey: DefaultsKey.killProcessGroupRelated)
    }

    var sortedEntries: [KillProcessEntry] {
        let ascending = sortAscending
        return entries.sorted { lhs, rhs in
            switch sortBy {
            case .cpu:
                return KillProcessSupport.numberComesBefore(lhs.cpuPercent, rhs.cpuPercent,
                                                            lhsPID: lhs.pid, rhsPID: rhs.pid,
                                                            ascending: ascending)
            case .memory:
                return KillProcessSupport.numberComesBefore(lhs.memoryBytes, rhs.memoryBytes,
                                                            lhsPID: lhs.pid, rhsPID: rhs.pid,
                                                            ascending: ascending)
            case .name:
                return KillProcessSupport.nameComesBefore(lhs.name, rhs.name,
                                                          lhsPID: lhs.pid, rhsPID: rhs.pid,
                                                          ascending: ascending)
            case .pid:
                return KillProcessSupport.numberComesBefore(Double(lhs.pid), Double(rhs.pid),
                                                            lhsPID: lhs.pid, rhsPID: rhs.pid,
                                                            ascending: ascending)
            }
        }
    }

    var filteredEntries: [KillProcessEntry] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return sortedEntries }
        return sortedEntries.filter {
            $0.name.lowercased().contains(needle) || String($0.pid) == needle
        }
    }

    /// Column-header sorting: clicking the active column flips direction,
    /// clicking a different one switches to it at that column's natural
    /// default direction (highest-first for CPU/memory/PID, A-Z for name).
    func toggleSort(_ value: SortBy) {
        if sortBy == value {
            sortAscending.toggle()
        } else {
            sortBy = value
            sortAscending = value == .name
        }
        UtilityPreferences.standard.set(sortBy.rawValue, forKey: DefaultsKey.killProcessSortBy)
        UtilityPreferences.standard.set(sortAscending, forKey: DefaultsKey.killProcessSortAscending)
    }

    func setGroupRelated(_ value: Bool) {
        groupRelated = value
        UtilityPreferences.standard.set(value, forKey: DefaultsKey.killProcessGroupRelated)
        refresh(force: true)
    }

    /// Refreshes the process list off the main thread and republishes on the
    /// main thread. `force` bypasses the freshness cache, so a kill's
    /// reconciling refresh and an explicit tap of the refresh button always
    /// see the current state. `completion` always fires on the main thread,
    /// even when the cache was already fresh, so a caller that needs the
    /// current snapshot (the Command Bar's lazy load) can sequence off it
    /// instead of guessing at a delay.
    func refresh(force: Bool = false, completion: (() -> Void)? = nil) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.refresh(force: force, completion: completion) }
            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        cacheLock.lock()
        let fresh = !force && now - lastRefresh < cacheFreshSeconds
        cacheLock.unlock()
        guard !fresh else {
            completion?()
            return
        }

        let generation = refreshGeneration
        isRefreshing = true
        let grouped = groupRelated
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let rows = Self.snapshot(grouped: grouped)
            DispatchQueue.main.async {
                guard let self else {
                    completion?()
                    return
                }
                guard self.refreshGeneration == generation, AppFeature.killProcess.isAvailable else {
                    completion?()
                    return
                }
                // A failed or empty `ps` call (transient - a timeout under
                // load, a hiccup) must never wipe a list that was already
                // showing good data; only a genuine snapshot replaces it.
                if let rows {
                    self.entries = rows
                    self.hasLoadedOnce = true
                }
                self.isRefreshing = false
                self.cacheLock.lock()
                self.lastRefresh = ProcessInfo.processInfo.systemUptime
                self.cacheLock.unlock()
                completion?()
            }
        }
    }

    // MARK: - Kill

    func captureActionTicket() -> ActionTicket? {
        guard AppFeature.killProcess.isAvailable,
              let systemTicket = FeatureRuntime.shared.systemActions.capture() else { return nil }
        return actionLock.withLock { ActionTicket(generation: actionGeneration, system: systemTicket) }
    }

    func acceptsAction(_ ticket: ActionTicket) -> Bool {
        acceptsFeatureAction(ticket) && FeatureRuntime.shared.systemActions.accepts(ticket.system)
    }

    private func acceptsFeatureAction(_ ticket: ActionTicket) -> Bool {
        AppFeature.killProcess.isAvailable && actionLock.withLock { actionGeneration == ticket.generation }
    }

    func kill(_ entry: KillProcessEntry, force: Bool, ticket: ActionTicket? = nil) {
        guard !entry.isProtected, let target = Self.target(for: entry),
              let ticket = ticket ?? captureActionTicket(), acceptsAction(ticket) else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let removed = self.killBatch([target], force: force, adminPromptProcessName: entry.name, ticket: ticket)
            self.finishKill(removed: removed, ticket: ticket)
        }
    }

    /// Kills a process identified by its pid, name, and kernel start time.
    /// This is the shared safe path for rows supplied by another feature.
    func kill(pid: pid_t,
              name: String,
              startedAt: UInt64,
              force: Bool,
              ticket: ActionTicket,
              shouldProceed: @escaping () -> Bool = { true },
              completion: (() -> Void)? = nil) {
        guard !Self.isProtected(pid: pid, name: name), acceptsAction(ticket), shouldProceed() else {
            completion?()
            return
        }
        let target = KillTarget(pid: pid, startedAt: startedAt)
        DispatchQueue.global(qos: .userInitiated).async {
            let removed = self.killBatch([target], force: force, adminPromptProcessName: name,
                                         ticket: ticket, shouldProceed: shouldProceed)
            self.finishKill(removed: removed, ticket: ticket, completion: completion)
        }
    }

    /// Kills every currently listed process sharing this exact name.
    func killAll(named name: String, force: Bool, ticket: ActionTicket? = nil) {
        let targets = entries.filter { $0.name == name && !$0.isProtected }
            .compactMap(Self.target(for:))
        guard !targets.isEmpty, let ticket = ticket ?? captureActionTicket(), acceptsAction(ticket) else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let removed = self.killBatch(targets, force: force, adminPromptProcessName: name, ticket: ticket)
            self.finishKill(removed: removed, ticket: ticket)
        }
    }

    /// Kills a process together with every descendant, deepest first, so a
    /// parent never outlives children it might otherwise try to restart.
    func killTree(_ entry: KillProcessEntry, force: Bool, ticket: ActionTicket? = nil) {
        guard !entry.isProtected, let root = Self.target(for: entry),
              let ticket = ticket ?? captureActionTicket(), acceptsAction(ticket) else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            guard self.acceptsAction(ticket), Self.identityMatches(root) else { return }
            let descendants = Self.descendants(of: entry.pid)
                .filter { !Self.isProtected(pid: $0) }
                .compactMap(Self.currentTarget(pid:))
            let targets = Array(descendants.reversed()) + [root]
            let removed = self.killBatch(targets, force: force, adminPromptProcessName: entry.name, ticket: ticket)
            self.finishKill(removed: removed, ticket: ticket)
        }
    }

    /// Sends the direct-kill signal to every pid, then escalates every pid
    /// that came back EPERM through a single `AdminShell` prompt, so killing
    /// several processes owned by another user asks for the password once.
    private func killBatch(_ targets: [KillTarget],
                           force: Bool,
                           adminPromptProcessName: String,
                           ticket: ActionTicket,
                           shouldProceed: () -> Bool = { true }) -> Set<pid_t> {
        var removed = Set<pid_t>()
        var needsAdmin: [AdminKillTarget] = []
        for target in targets {
            guard acceptsAction(ticket), shouldProceed() else { return removed }
            guard !Self.isProtected(pid: target.pid), Self.identityMatches(target) else { continue }
            guard let result = FeatureRuntime.shared.systemActions.perform(ticket.system, {
                guard self.acceptsFeatureAction(ticket), shouldProceed() else { return DirectKillResult.stale }
                return Self.attemptDirectKill(target: target, force: force)
            }) else { return removed }
            switch result {
            case .killed, .alreadyGone:
                removed.insert(target.pid)
            case .needsAdmin:
                if let description = Self.currentStartDescription(pid: target.pid),
                   Self.identityMatches(target) {
                    needsAdmin.append(AdminKillTarget(target: target,
                                                      startDescription: description))
                }
            case .failed, .stale:
                break
            }
        }
        // Accepted direct signals may finish. An administrator prompt is a new
        // authorization and must still belong to both available feature sessions.
        guard !needsAdmin.isEmpty, acceptsAction(ticket), shouldProceed() else { return removed }

        let signalFlag = force ? "-9" : "-15"
        let command = needsAdmin.map { candidate in
            let pid = candidate.target.pid
            return "if [ \"$(LC_ALL=C /bin/ps -p \(pid) -o lstart= | /usr/bin/xargs)\" = '\(candidate.startDescription)' ]; then /bin/kill \(signalFlag) \(pid); fi"
        }.joined(separator: "; ")
        let prompt = String(format: FeatureStrings.killProcess(L10n.shared.language).adminPromptFormat,
                            adminPromptProcessName)
        if FeatureRuntime.shared.systemActions.perform(ticket.system, {
            AdminShell.runSync(command, prompt: prompt, shouldProceed: {
                self.acceptsAction(ticket) && shouldProceed()
            })
        }) == true {
            for candidate in needsAdmin where !Self.identityMatches(candidate.target) {
                removed.insert(candidate.target.pid)
            }
        }
        return removed
    }

    private static func attemptDirectKill(target: KillTarget, force: Bool) -> DirectKillResult {
        guard identityMatches(target) else { return .stale }
        let pid = target.pid
        if let running = NSRunningApplication(processIdentifier: pid),
           !running.isTerminated, running.activationPolicy == .regular {
            guard identityMatches(target) else { return .stale }
            return (force ? running.forceTerminate() : running.terminate()) ? .killed : .failed
        }
        let signal = force ? SIGKILL : SIGTERM
        guard identityMatches(target) else { return .stale }
        if Darwin.kill(pid, signal) == 0 { return .killed }
        switch errno {
        case EPERM: return .needsAdmin
        case ESRCH: return .alreadyGone
        default: return .failed
        }
    }

    /// Removes killed rows immediately so the list feels responsive, then
    /// reconciles with a real `ps` snapshot shortly after - long enough for
    /// the kernel to have reaped the process, short enough nobody notices
    /// the wait.
    private func finishKill(removed: Set<pid_t>, ticket: ActionTicket, completion: (() -> Void)? = nil) {
        DispatchQueue.main.async {
            // The signal already completed while admitted. Keep its UI
            // bookkeeping even if exit reservation began after the syscall.
            guard self.acceptsFeatureAction(ticket) else { return }
            if !removed.isEmpty {
                self.entries.removeAll { removed.contains($0.pid) }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            defer { completion?() }
            guard let self, self.acceptsFeatureAction(ticket) else { return }
            self.refresh(force: true)
        }
    }

    /// Every descendant of `pid`, walked in memory from a single `ps` parent
    /// table. The BFS used to run `pgrep -P` once per pid it had found, so
    /// tearing down a tree of a few hundred processes forked that many short
    /// lived helpers one after another - seconds of stalling while the list
    /// had already dropped the rows.
    ///
    /// A grandchild forked between this snapshot and the signal is missed;
    /// the per-pid `pgrep` walk raced the same way, and `killBatch` still
    /// re-checks every target's identity before it signals anything.
    private static func descendants(of pid: pid_t) -> [pid_t] {
        let listing = Shell.run("/bin/ps", ["-eo", "pid,ppid"])
        guard listing.status == 0 else { return [] }
        let parents: [(pid: pid_t, ppid: pid_t)] = listing.output
            .split(separator: "\n").dropFirst().compactMap { line in
                let columns = line.split(separator: " ", omittingEmptySubsequences: true)
                guard columns.count >= 2, let child = pid_t(columns[0]),
                      let parent = pid_t(columns[1]) else { return nil }
                return (child, parent)
            }
        return KillProcessSupport.descendants(of: pid, parents: parents)
    }

    // MARK: - Restart

    func canRestart(_ entry: KillProcessEntry) -> Bool {
        !entry.isProtected && entry.bundleURL != nil && entry.startedAt != nil
    }

    /// Terminates the app, waits for the real termination notification (not
    /// a fixed delay), then relaunches it - the same sequence
    /// `CommandBarService.restart` uses for its own restart row.
    func restart(_ entry: KillProcessEntry) {
        guard !entry.isProtected,
              let url = entry.bundleURL,
              let target = Self.target(for: entry),
              let ticket = captureActionTicket() else { return }
        cancelPendingRestart()
        let request = UUID()
        let systemTicket = ticket.system
        pendingRestart = request
        restartObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil, queue: .main
        ) { [weak self] note in
            guard let self, self.pendingRestart == request, self.acceptsAction(ticket),
                  FeatureRuntime.shared.systemActions.accepts(systemTicket),
                  let terminated = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  terminated.processIdentifier == target.pid else { return }
            self.cancelPendingRestart()
            guard FeatureRuntime.shared.systemActions.perform(systemTicket, {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, _ in
                    DispatchQueue.main.async {
                        guard let self, self.acceptsAction(ticket),
                              FeatureRuntime.shared.systemActions.accepts(systemTicket) else { return }
                        self.refresh(force: true)
                    }
                }
            }) != nil else { return }
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self, self.acceptsAction(ticket) else { return }
            let result = FeatureRuntime.shared.systemActions.perform(systemTicket) {
                Self.attemptDirectKill(target: target, force: false)
            }
            guard let result else { return }
            switch result {
            case .failed, .needsAdmin, .stale:
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.pendingRestart == request else { return }
                    self.cancelPendingRestart()
                }
            case .killed, .alreadyGone:
                break
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard self?.pendingRestart == request else { return }
            self?.cancelPendingRestart()
        }
    }

    private func cancelPendingRestart() {
        if let restartObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(restartObserver)
        }
        restartObserver = nil
        pendingRestart = nil
    }

    // MARK: - Protected Processes

    static func isProtected(pid: pid_t, name: String = "", path: String = "") -> Bool {
        KillProcessSupport.isProtected(pid: pid, name: name, path: path)
    }

    static func startTime(for pid: pid_t) -> UInt64? {
        currentStartTime(pid: pid)
    }

    private static func target(for entry: KillProcessEntry) -> KillTarget? {
        guard let startedAt = entry.startedAt else { return nil }
        return KillTarget(pid: entry.pid, startedAt: startedAt)
    }

    private static func currentTarget(pid: pid_t) -> KillTarget? {
        currentStartTime(pid: pid).map { KillTarget(pid: pid, startedAt: $0) }
    }

    private static func identityMatches(_ target: KillTarget) -> Bool {
        currentStartTime(pid: target.pid) == target.startedAt
    }

    private static func currentStartTime(pid: pid_t,
                                         expectedParent: pid_t? = nil,
                                         expectedPath: String? = nil) -> UInt64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        if let expectedParent, pid_t(info.pbi_ppid) != expectedParent { return nil }
        if let expectedPath, expectedPath.contains("/") {
            var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
            guard proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count)) > 0,
                  String(cString: pathBuffer) == expectedPath else { return nil }
        }
        return info.pbi_start_tvsec &* 1_000_000 &+ info.pbi_start_tvusec
    }

    private static func currentStartDescription(pid: pid_t) -> String? {
        let result = Shell.run("/usr/bin/env", ["LC_ALL=C", "/bin/ps", "-p", String(pid),
                                                "-o", "lstart="])
        guard result.status == 0 else { return nil }
        return KillProcessSupport.normalizedStartDescription(result.output)
    }

    // MARK: - Snapshot

    /// Nil on a failed or clearly-wrong snapshot (a timed-out or non-zero
    /// `ps`, or zero rows parsed - never legitimately true on a running Mac),
    /// so a transient hiccup can be told apart from an actually-empty list.
    private static func snapshot(grouped: Bool) -> [KillProcessEntry]? {
        let result = Shell.run("/bin/ps", ["-eo", "pid,ppid,pcpu,rss,comm"])
        guard result.status == 0 else { return nil }
        let rows = parsePS(result.output)
        guard !rows.isEmpty else { return nil }
        return (grouped ? groupedByApp(rows) : rows).sorted { $0.cpuPercent > $1.cpuPercent }
    }

    /// Lines look like "  437     1  12.5  20480 /System/Library/.../WindowServer".
    private static func parsePS(_ output: String) -> [KillProcessEntry] {
        var rows: [KillProcessEntry] = []
        for line in output.split(separator: "\n").dropFirst() {
            let columns = line.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
            guard columns.count == 5,
                  let pid = pid_t(columns[0]), pid > 0,
                  let ppid = pid_t(columns[1]),
                  let cpu = Double(columns[2])
            else { continue }
            let rss = Double(columns[3]) ?? 0
            let commandPath = String(columns[4]).trimmingCharacters(in: .whitespaces)
            let shortName = commandPath.contains("/")
                ? (commandPath as NSString).lastPathComponent : commandPath
            let running = NSRunningApplication(processIdentifier: pid)
            let startedAt = currentStartTime(pid: pid,
                                             expectedParent: ppid,
                                             expectedPath: commandPath)
            let isProt = isProtected(pid: pid, name: shortName, path: commandPath)
                || startedAt == nil
            rows.append(KillProcessEntry(
                pid: pid,
                ppid: ppid,
                name: ResponsibleProcess.displayName(pid: pid, fallback: shortName),
                path: commandPath,
                cpuPercent: cpu,
                memoryBytes: rss * 1024,
                isRegularApp: running?.activationPolicy == .regular,
                bundleURL: running?.bundleURL,
                groupedCount: 1,
                isProtected: isProt,
                startedAt: startedAt))
        }
        return rows
    }

    /// Folds helper processes under the app responsible for them, summing
    /// their CPU/memory - the same grouping `ProcessUsageService` applies to
    /// the resource breakdown, reused here via `ResponsibleProcess`.
    private static func groupedByApp(_ rows: [KillProcessEntry]) -> [KillProcessEntry] {
        var byOwner: [pid_t: [KillProcessEntry]] = [:]
        for row in rows {
            byOwner[ResponsibleProcess.owner(of: row.pid), default: []].append(row)
        }
        return byOwner.compactMap { owner, members in
            guard let primary = members.first(where: { $0.pid == owner }) else { return nil }
            let running = NSRunningApplication(processIdentifier: owner)
            let isProt = isProtected(pid: owner, name: primary.name, path: primary.path)
                || primary.startedAt == nil
            return KillProcessEntry(
                pid: owner,
                ppid: primary.ppid,
                name: ResponsibleProcess.displayName(pid: owner, fallback: primary.name),
                path: primary.path,
                cpuPercent: members.reduce(0) { $0 + $1.cpuPercent },
                memoryBytes: members.reduce(0) { $0 + $1.memoryBytes },
                isRegularApp: running?.activationPolicy == .regular,
                bundleURL: running?.bundleURL,
                groupedCount: members.count,
                isProtected: isProt,
                startedAt: primary.startedAt)
        }
    }
}
