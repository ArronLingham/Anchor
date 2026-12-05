// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Recognizes repeated, fast horizontal reversals inside one window.
struct FullScreenMouseShake {
    private var direction = 0
    private var distance: Double = 0
    private var reversals: [TimeInterval] = []
    private var lastMovement: TimeInterval?

    mutating func update(x: Double, y: Double, at time: TimeInterval) -> Bool {
        if let lastMovement, time - lastMovement > 0.26 { self = Self() }
        guard abs(x) >= 2, abs(x) > abs(y) else { return false }
        lastMovement = time
        let next = x > 0 ? 1 : -1
        if direction == next {
            distance += abs(x)
            return false
        }
        if distance >= 30 { reversals.append(time) }
        direction = next
        distance = abs(x)
        reversals.removeAll { time - $0 > 0.85 }
        guard reversals.count >= 4, time - reversals[0] >= 0.20 else { return false }
        reversals.removeAll()
        return true
    }
}
