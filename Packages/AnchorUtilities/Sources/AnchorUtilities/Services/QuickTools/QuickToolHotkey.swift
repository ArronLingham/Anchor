// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Carbon.HIToolbox
import Foundation

/// One Carbon global hotkey with the register/unregister lifecycle the quick
/// tools share. A single process-wide event handler routes presses to the
/// owning instance by id, so each tool stays a few lines.
final class QuickToolHotkey {
    private static var instances: [UInt32: QuickToolHotkey] = [:]
    private static var sharedHandler: EventHandlerRef?
    private static var lastRegistrationID: UInt32 = 0

    private var registration: PressRegistration?
    private var hotKeyRef: EventHotKeyRef?
    private var registeredShortcut: GlobalShortcut?
    /// The key the registered combination is stored under, so the take-over
    /// hears about this hotkey coming and going.
    private var claimedKey: String?
    var onPress: (() -> Void)?
    /// Captures feature-specific state before a Carbon callback is queued.
    var capturePress: (() -> (() -> Void)?)?

    /// Carbon events and deferred callbacks both belong to one registration.
    final class PressRegistration {
        let id: UInt32
        private var active = true

        init(id: UInt32) { self.id = id }

        func retire() { active = false }

        func deferred(_ action: (() -> Void)?) -> (() -> Void)? {
            guard active, let action else { return nil }
            return { [weak self] in
                guard self?.active == true else { return }
                action()
            }
        }
    }

    /// Applies the wanted state; returns false when macOS refused the
    /// registration (combination taken by another app).
    @discardableResult
    func sync(enabled: Bool, shortcut: GlobalShortcut, storageKey: String) -> Bool {
        guard enabled else {
            unregister()
            return true
        }
        if hotKeyRef != nil, registeredShortcut == shortcut {
            return true
        }
        unregister()
        repeat { Self.lastRegistrationID &+= 1 } while Self.instances[Self.lastRegistrationID] != nil
        let registration = PressRegistration(id: Self.lastRegistrationID)
        let id = EventHotKeyID(signature: 0x5655_5154, id: registration.id) // 'VUQT'
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(shortcut.carbonKeyCode,
                                         shortcut.carbonModifiers,
                                         id, GetEventDispatcherTarget(), 0, &ref)
        guard status == noErr, let ref else { return false }
        Self.installSharedHandlerIfNeeded()
        guard Self.sharedHandler != nil else {
            UnregisterEventHotKey(ref)
            return false
        }
        self.registration = registration
        Self.instances[registration.id] = self
        hotKeyRef = ref
        registeredShortcut = shortcut
        claimedKey = storageKey
        SystemShortcutTakeover.claim(storageKey, shortcut: shortcut)
        return true
    }

    func unregister() {
        if let registration {
            registration.retire()
            Self.instances.removeValue(forKey: registration.id)
            self.registration = nil
        }
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
        }
        if let claimedKey {
            SystemShortcutTakeover.release(claimedKey)
        }
        claimedKey = nil
        hotKeyRef = nil
        registeredShortcut = nil
        if Self.instances.isEmpty, let handler = Self.sharedHandler,
           RemoveEventHandler(handler) == noErr {
            Self.sharedHandler = nil
        }
    }

    /// Releases every quick tool key at once, for the moment a shortcut field
    /// is listening and the combination being typed must reach it instead of
    /// firing a tool. Each owner registers again on its next `sync`.
    static func unregisterAll() {
        for instance in Array(instances.values) { instance.unregister() }
    }

    private static func installSharedHandlerIfNeeded() {
        guard sharedHandler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetEventDispatcherTarget(), { _, event, _ -> OSStatus in
            var id = EventHotKeyID()
            if let event {
                GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                  EventParamType(typeEventHotKeyID), nil,
                                  MemoryLayout<EventHotKeyID>.size, nil, &id)
            }
            guard id.signature == 0x5655_5154,
                  let instance = QuickToolHotkey.instances[id.id],
                  let registration = instance.registration
            else { return OSStatus(eventNotHandledErr) }
            let action: (() -> Void)?
            if let capturePress = instance.capturePress { action = capturePress() }
            else { action = instance.onPress }
            if let deferred = registration.deferred(action) {
                DispatchQueue.main.async(execute: deferred)
            }
            return noErr
        }, 1, &spec, nil, &sharedHandler)
    }
}
