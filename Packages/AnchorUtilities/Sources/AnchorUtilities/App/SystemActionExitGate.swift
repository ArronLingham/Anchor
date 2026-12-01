// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Shares exit admission with actions that cross from AppKit to a worker queue.
/// A queued request is only a ticket. Work becomes active when it is admitted
/// immediately before the system call.
final class SystemActionExitGate: @unchecked Sendable {
    private let lock = NSLock()
    private var generation = UUID()
    private var exitReserved = false
    private var active = 0

    var hasActiveAction: Bool { lock.withLock { active > 0 } }

    func capture() -> UUID? {
        lock.withLock { exitReserved ? nil : generation }
    }

    func accepts(_ ticket: UUID) -> Bool {
        lock.withLock { !exitReserved && ticket == generation }
    }

    func perform<Result>(_ ticket: UUID, _ action: () throws -> Result) rethrows -> Result? {
        let admitted = lock.withLock {
            guard !exitReserved, ticket == generation else { return false }
            active += 1
            return true
        }
        guard admitted else { return nil }
        defer { lock.withLock { active -= 1 } }
        return try action()
    }

    func reserveExit() -> Bool {
        lock.withLock {
            guard !exitReserved, active == 0 else { return false }
            exitReserved = true
            generation = UUID()
            return true
        }
    }

    func cancelExit() {
        lock.withLock { exitReserved = false }
    }
}
