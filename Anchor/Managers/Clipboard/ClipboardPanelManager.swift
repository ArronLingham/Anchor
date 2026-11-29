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

import AppKit
import Combine
import Defaults
import SwiftUI

struct ClipboardPanelPresentationGate {
    private(set) var generation: UInt = 0

    func capture(enabled: Bool) -> UInt? {
        enabled ? generation : nil
    }

    func accepts(_ ticket: UInt, enabled: Bool) -> Bool {
        enabled && ticket == generation
    }

    mutating func revoke() {
        generation &+= 1
    }
}

class ClipboardPanelManager: ObservableObject {
    static let shared = ClipboardPanelManager()
    
    private var clipboardPanel: ClipboardPanel?
    private var presentationGate = ClipboardPanelPresentationGate()
    private var featureCancellable: AnyCancellable?
    
    private init() {
        featureCancellable = Defaults.publisher(.enableClipboardManager, options: [])
            .receive(on: DispatchQueue.main)
            .sink { [weak self] change in
                guard !change.newValue else { return }
                self?.hideClipboardPanel()
            }
    }
    
    func showClipboardPanel() {
        presentationGate.revoke()
        guard let ticket = presentationGate.capture(enabled: Defaults[.enableClipboardManager]) else { return }
        guard Defaults[.requireBiometricForClipboard] else {
            presentPanel(ticket: ticket)
            return
        }
        // The gate has to come before the panel is built, not before it is
        // shown: clipboard history is where copied passwords end up, and a
        // panel that exists then gets hidden has already rendered them.
        Task { @MainActor in
            guard presentationGate.accepts(ticket, enabled: Defaults[.enableClipboardManager]) else { return }
            let granted = await BiometricAuthManager.shared.authenticate(
                "clipboard", reason: "unlock your clipboard history")
            guard granted else { return }
            self.presentPanel(ticket: ticket)
        }
    }

    private func presentPanel(ticket: UInt) {
        guard presentationGate.accepts(ticket, enabled: Defaults[.enableClipboardManager]) else { return }
        closePanel()
        
        let panel = ClipboardPanel()
        panel.positionNearNotch()
        
        self.clipboardPanel = panel
        
        // Make the panel key and order front to ensure it can receive focus
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        
        // Activate the app to ensure proper focus handling
        NSApp.activate(ignoringOtherApps: true)
        
        // Ensure the panel becomes the key window for text input
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self, weak panel] in
            guard let self, let panel,
                  self.clipboardPanel === panel,
                  self.presentationGate.accepts(ticket, enabled: Defaults[.enableClipboardManager]) else { return }
            panel.makeKey()
        }
    }
    
    func hideClipboardPanel() {
        presentationGate.revoke()
        closePanel()
    }

    private func closePanel() {
        clipboardPanel?.close()
        clipboardPanel = nil
    }

    
    func toggleClipboardPanel() {
        guard Defaults[.enableClipboardManager] else {
            hideClipboardPanel()
            return
        }
        if let panel = clipboardPanel, panel.isVisible {
            hideClipboardPanel()
        } else {
            showClipboardPanel()
        }
    }
    
    var isPanelVisible: Bool {
        return clipboardPanel?.isVisible ?? false
    }
}
