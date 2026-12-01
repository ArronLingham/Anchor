// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

enum FinderRenameSupport {
    private static let editableRoles: Set<String> = [
        "AXTextField", "AXTextArea", "AXComboBox", "AXSecureTextField",
    ]

    static func acceptsFocusedRole(_ role: String?) -> Bool {
        guard let role else { return false }
        return !editableRoles.contains(role)
    }
}

/// A shortcut route can cross a blocking Accessibility query. Carry the
/// registration identity through that query and through deferred tap cleanup.
final class FinderRenameAdmission {
    private let lock = NSLock()
    private var shortcut: GlobalShortcut?
    private var generation = UUID()

    func update(_ shortcut: GlobalShortcut?) {
        lock.withLock {
            guard self.shortcut != shortcut else { return }
            self.shortcut = shortcut
            generation = UUID()
        }
    }

    func capture() -> (shortcut: GlobalShortcut, generation: UUID)? {
        lock.withLock { shortcut.map { ($0, generation) } }
    }

    func accepts(_ generation: UUID) -> Bool {
        lock.withLock { shortcut != nil && self.generation == generation }
    }
}
