// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Carbon.HIToolbox
import CoreGraphics

/// Temporarily places plain text on the general pasteboard, pastes it, then
/// restores the previous content if the user did not copy something else.
/// All pasteboard reads share the app's serial lane because promised data can
/// block while its owning process renders it.
final class TransientPaste {
    private static var existing: TransientPaste?
    static let shared: TransientPaste = {
        let service = TransientPaste()
        existing = service
        return service
    }()

    /// Called from the main-thread exit preflight without starting the service.
    static var hasActivePaste: Bool {
        guard let existing else { return false }
        return existing.isPerforming || existing.pendingRestore != nil || existing.restoresInFlight > 0
    }

    private static let restoreDelay: TimeInterval = 0.5

    private var pendingRestore: (snapshot: [NSPasteboardItem], changeCount: Int)?
    private var restoreWork: DispatchWorkItem?
    private var isPerforming = false
    private var restoresInFlight = 0

    /// Forwards a paste of non-text content without reading promised data,
    /// taking a snapshot or changing the clipboard. It shares the modifier
    /// wait and shortcut handoff used by a temporary text paste.
    @discardableResult
    func pasteCurrentContents(shouldPost: @escaping () -> Bool = { true },
                              willPostShortcut: (() -> Void)? = nil,
                              didPostShortcut: (() -> Void)? = nil,
                              didFail: (() -> Void)? = nil) -> Bool {
        guard Thread.isMainThread, !isPerforming,
              FeatureRuntime.shared.canStartProtectedOperation else { return false }
        isPerforming = true
        Self.postPasteWhenModifiersReleased(attempt: 0,
                                            shouldPost: shouldPost,
                                            willPost: willPostShortcut,
                                            didPost: didPostShortcut,
                                            didFail: didFail) {
            self.isPerforming = false
        }
        return true
    }

    @discardableResult
    func paste(_ text: String,
               targetPID: pid_t? = nil,
               shouldPrepare: @escaping () -> Bool = { true },
               shouldPost: @escaping () -> Bool = { true },
               willPostShortcut: (() -> Void)? = nil,
               didPostShortcut: (() -> Void)? = nil,
               didFail: (() -> Void)? = nil) -> Bool {
        guard Thread.isMainThread, !isPerforming,
              FeatureRuntime.shared.canStartProtectedOperation else { return false }
        isPerforming = true

        let previous = pendingRestore
        restoreWork?.cancel()
        restoreWork = nil

        let failPreparation = {
            DispatchQueue.main.async {
                self.isPerforming = false
                if let previous {
                    self.scheduleRestore(snapshot: previous.snapshot, changeCount: previous.changeCount)
                }
                didFail?()
            }
        }
        GeneralPasteboardAccess.shared.async {
            guard shouldPrepare() else { failPreparation(); return }
            let pasteboard = NSPasteboard.general
            let originalChangeCount = pasteboard.changeCount
            let snapshot: [NSPasteboardItem]?
            if let previous, pasteboard.changeCount == previous.changeCount {
                snapshot = previous.snapshot
            } else {
                snapshot = Self.snapshot(of: pasteboard)
            }
            guard let snapshot, pasteboard.changeCount == originalChangeCount,
                  shouldPrepare() else { failPreparation(); return }

            pasteboard.clearContents()
            guard pasteboard.setString(text, forType: .string) else {
                if !snapshot.isEmpty { pasteboard.writeObjects(snapshot) }
                failPreparation()
                return
            }
            let changeCount = pasteboard.changeCount

            DispatchQueue.main.async {
                ClipboardHistoryService.existing?.ignoreNextChange(upTo: changeCount)
                self.pendingRestore = (snapshot, changeCount)
                Self.postPasteWhenModifiersReleased(
                    attempt: 0,
                    shouldPost: {
                        shouldPost() && NSPasteboard.general.changeCount == changeCount
                    },
                    willPost: willPostShortcut,
                    didPost: didPostShortcut,
                    didFail: didFail,
                    post: { willPost, completion in
                        Self.postPasteShortcut(targetPID: targetPID, willPost: willPost, completion: completion)
                    }
                ) {
                    self.isPerforming = false
                    self.scheduleRestore(snapshot: snapshot, changeCount: changeCount)
                }
            }
        }
        return true
    }

    private func scheduleRestore(snapshot: [NSPasteboardItem], changeCount: Int) {
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.restoreWork = nil
            self.pendingRestore = nil
            self.restoresInFlight += 1
            GeneralPasteboardAccess.shared.async {
                let pasteboard = NSPasteboard.general
                let restoredCount: Int?
                if pasteboard.changeCount == changeCount {
                    pasteboard.clearContents()
                    if !snapshot.isEmpty { pasteboard.writeObjects(snapshot) }
                    restoredCount = pasteboard.changeCount
                } else {
                    restoredCount = nil
                }
                DispatchQueue.main.async {
                    self.restoresInFlight -= 1
                    if let restoredCount {
                        ClipboardHistoryService.existing?.ignoreNextChange(upTo: restoredCount)
                    }
                }
            }
        }
        restoreWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.restoreDelay, execute: work)
    }

    /// Nil means at least one advertised flavor could not be preserved, so the
    /// transient paste fails open instead of clearing incomplete user data.
    private static func snapshot(of pasteboard: NSPasteboard) -> [NSPasteboardItem]? {
        guard let items = pasteboard.pasteboardItems else {
            return pasteboard.types?.isEmpty == false ? nil : []
        }
        var snapshot: [NSPasteboardItem] = []
        for item in items {
            let copy = NSPasteboardItem()
            for type in item.types {
                guard let data = item.data(forType: type) else { return nil }
                copy.setData(data, forType: type)
            }
            snapshot.append(copy)
        }
        return snapshot
    }

    static func postPasteWhenModifiersReleased(attempt: Int,
                                               shouldPost: @escaping () -> Bool,
                                               willPost: (() -> Void)?,
                                               didPost: (() -> Void)?,
                                               didFail: (() -> Void)?,
                                               modifiersHeld: @escaping () -> Bool = {
                                                   !CGEventSource.flagsState(.combinedSessionState)
                                                       .intersection([.maskCommand, .maskAlternate, .maskShift, .maskControl]).isEmpty
                                               },
                                               schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void = { delay, work in
                                                   DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
                                               },
                                               post: @escaping ((() -> Void)?, @escaping (Bool) -> Void) -> Void = { willPost, completion in
                                                   postPasteShortcut(willPost: willPost, completion: completion)
                                               },
                                               completion: @escaping () -> Void) {
        guard shouldPost() else {
            didFail?()
            completion()
            return
        }
        if !modifiersHeld() || attempt >= 100 {
            schedule(0.06) {
                guard shouldPost() else {
                    didFail?()
                    completion()
                    return
                }
                post(willPost) { succeeded in
                    if succeeded {
                        didPost?()
                    } else {
                        didFail?()
                    }
                    completion()
                }
            }
            return
        }
        schedule(0.015) {
            postPasteWhenModifiersReleased(attempt: attempt + 1,
                                           shouldPost: shouldPost,
                                           willPost: willPost,
                                           didPost: didPost,
                                           didFail: didFail,
                                           modifiersHeld: modifiersHeld,
                                           schedule: schedule,
                                           post: post,
                                           completion: completion)
        }
    }

    private static func postPasteShortcut(targetPID: pid_t? = nil, willPost: (() -> Void)?,
                                          completion: @escaping (Bool) -> Void) {
        guard let keyDown = CGEvent(keyboardEventSource: nil,
                                    virtualKey: CGKeyCode(kVK_ANSI_V),
                                    keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: nil,
                                  virtualKey: CGKeyCode(kVK_ANSI_V),
                                  keyDown: false)
        else {
            completion(false)
            return
        }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        willPost?()
        func post(_ event: CGEvent) {
            if let targetPID { event.postToPid(targetPID) }
            else { event.post(tap: .cghidEventTap) }
        }
        post(keyDown)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
            post(keyUp)
            completion(true)
        }
    }
}
