// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit

/// Sends the pointer to the centre of the next display on a shortcut, in the
/// same order Next display cycles through. Warping the pointer needs no
/// permission.
final class PointerDisplayService: ObservableObject {
    static let shared = PointerDisplayService()

    @Published private(set) var shortcutRegistrationFailed = false

    private let hotkey = QuickToolHotkey()

    private init() {
        hotkey.capturePress = { [weak self] in self?.captureMove() }
    }

    func syncWithPreferences() {
        UtilityWorkspace.shared.prepareOwnership()
        shortcutRegistrationFailed = !hotkey.sync(
            enabled: SessionActivity.shared.isActive && canReceiveShortcut,
            shortcut: GlobalShortcutRole.pointerNextDisplay.savedShortcut,
            storageKey: DefaultsKey.pointerDisplayShortcut)
    }

    private var canReceiveShortcut: Bool {
        guard AppFeature.windowLayout.isAvailable,
              UtilityPreferences.standard.bool(forKey: DefaultsKey.pointerDisplayEnabled),
              !ShortcutCapture.isCapturing else { return false }
        // Like Window Layout's other keys, this one steps aside while an app
        // from Ignore apps is in front, so the key reaches that app.
        let front = NSWorkspace.shared.frontmostApplication
        return !WindowLayoutIgnoredApps.shared.contains(bundleID: front?.bundleIdentifier,
                                                       executablePath: front?.executableURL?.path)
    }

    private func captureMove() -> (() -> Void)? {
        guard canReceiveShortcut, let session = SessionActivity.shared.captureActiveSession() else { return nil }
        let actions = FeatureRuntime.shared.systemActions
        guard let action = actions.capture() else { return nil }
        return { [weak self] in
            guard let self, self.canReceiveShortcut, SessionActivity.shared.acceptsSession(session) else { return }
            actions.perform(action) { self.moveToNextDisplay() }
        }
    }

    func suspend() {
        hotkey.unregister()
    }

    private func moveToNextDisplay() {
        let screens = NSScreen.screens
        // NSMouseInRect, like the brightness shortcuts: frame.contains misses
        // a pointer resting on a display's top edge.
        guard let currentIndex = screens.firstIndex(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }),
              let target = WindowLayoutGeometry.adjacentDisplayIndex(currentIndex: currentIndex,
                                                                      frames: screens.map(\.frame),
                                                                      movingForward: true)
        else { return }
        let displayID = screens[target].displayID
        guard displayID != 0 else { return }
        let bounds = CGDisplayBounds(displayID)
        CGWarpMouseCursorPosition(CGPoint(x: bounds.midX, y: bounds.midY))
        // Without this the next physical movement can snap the pointer back
        // to where it was before the warp.
        CGAssociateMouseAndMouseCursorPosition(1)
    }
}
