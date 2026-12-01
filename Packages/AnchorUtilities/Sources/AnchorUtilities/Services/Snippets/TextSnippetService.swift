// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import AudioToolbox
import Carbon.HIToolbox
import CoreGraphics

/// Accessed under the tap lifecycle lock. A stop invalidates even a restart
/// that the old tap thread has already dispatched to the main queue.
struct SnippetTapRestartGate {
    private(set) var ticket = UUID()
    mutating func invalidate() { ticket = UUID() }
    func accepts(_ candidate: UUID) -> Bool { ticket == candidate }
}

/// Recorded while matching the trigger on the tap thread. A later main-queue
/// capture cannot make a different foreground app the owner of the trigger.
struct SnippetDeferredOrigin {
    let targetPID: pid_t
    let focus: UUID
    let tapGeneration: UUID

    func matches(frontmostPID: pid_t, focus: UUID) -> Bool {
        targetPID == frontmostPID && self.focus == focus
    }
}

/// Delivery and fail-open replay share the original destination. Off
/// invalidates the expansion, while the swallowed key can still be returned
/// to the same active target.
struct SnippetDeferredDelivery {
    let targetPID: pid_t
    let canPrepare: () -> Bool
    let canReplayKey: () -> Bool

    func canPost() -> Bool { canPrepare() && canReplayKey() }
}

/// Text snippets: typing a trigger replaces it with its expansion, with
/// {{date}}, {{time}}, {{datetime}} and {{clipboard}} filled in. The key tap,
/// the observers and the snippet cache only exist while the feature is on;
/// off means nothing lives. Requires Accessibility (the tap).
final class TextSnippetService {
    static let shared = TextSnippetService()

    #if DEBUG
    typealias TestPoster = (Int, String, CGKeyCode?, CGEventFlags, String, CGKeyCode?, CGEventFlags, (() -> Void)?) -> Bool
    private var testPoster: TestPoster?

    init(testPoster: @escaping TestPoster) {
        self.testPoster = testPoster
    }

    func configureForTest(_ snippets: [TextSnippet]) {
        inputLock.withLock { installSnippets(snippets) }
    }
    #endif

    /// Marks our own synthetic events so the tap never re-processes them.
    private static let syntheticMarker = OwnKeyEvent.textSnippetMarker

    // The tap callback and its mutable text state live off the main thread so
    // demanding foreground apps cannot turn a main-thread stall into queued
    // keyboard input for the whole session.
    private let tapLifecycleLock = NSLock()
    private var tap: CFMachPort?
    private var tapRunLoop: CFRunLoop?
    private var tapThread: Thread?
    private var shouldStopTapThread = false
    private var pendingTapRestart = false
    private var restartGate = SnippetTapRestartGate()
    private var activationObserver: NSObjectProtocol?
    private let inputLock = NSLock()
    private var focusGeneration = UUID()
    private var focusedProcessIdentifier: pid_t?
    private var buffer = ""
    private var legacyBuffer = ""
    private var legacyUndo = LegacySnippetUndoState()
    private var libraryVisible = false
    private var commandBarVisible = false
    /// Registered once when the preferences change, so no expansion pays
    /// for the file read. nil means no sound plays.
    private var expansionSound: AlertSound?
    /// Split by expansion mode at load time; the tap callback only scans.
    private var immediateSnippets: [TextSnippet] = []
    private var delimiterSnippets: [TextSnippet] = []
    private var legacyImmediateSnippets: [TextSnippet] = []
    private var legacyDelimiterSnippets: [TextSnippet] = []

    private init() {
        SessionActivity.shared.onChange { [weak self] _ in self?.syncWithPreferences() }
    }

    var isRunning: Bool { tapLifecycleLock.withLock { tap != nil } }

    func syncWithPreferences() {
        UtilityWorkspace.shared.prepareOwnership()
        let enabled = AppFeature.textSnippets.isAvailable
            && UtilityPreferences.standard.bool(forKey: DefaultsKey.textSnippetsEnabled)
        guard enabled else {
            syncExpansionSound(featureEnabled: false)
            stop()
            return
        }
        reloadSnippets()
        let hasWork = inputLock.withLock {
            !(immediateSnippets.isEmpty && delimiterSnippets.isEmpty
              && legacyImmediateSnippets.isEmpty && legacyDelimiterSnippets.isEmpty)
        }
        syncExpansionSound(featureEnabled: enabled)
        if SessionActivitySupport.tapShouldRun(featureWanted: enabled && hasWork,
                                               accessibilityGranted: AXIsProcessTrusted(),
                                               sessionIsActive: SessionActivity.shared.isActive) {
            let libraryIsVisible = SnippetLibraryService.shared.isVisible
            let commandBarIsVisible = AppFeature.commandBar.isAvailable
                && CommandBarService.shared.isVisible
            inputLock.withLock {
                libraryVisible = libraryIsVisible
                commandBarVisible = commandBarIsVisible
            }
            start()
        } else {
            stop()
        }
    }

    /// Plays the sound an expansion would play, for the picker's preview.
    /// Plays the retained one, so the preview cannot demonstrate a sound
    /// other than the one that will fire; it resolves for itself only
    /// when nothing is retained, which is when the feature is off.
    func previewExpansionSound() {
        let retained = inputLock.withLock { expansionSound }
        (retained ?? Self.preferredExpansionSound())?.play()
    }

    /// The sound the stored preference resolves to. Both the preview and
    /// the armed sound come through here, so they cannot disagree about
    /// which name wins when the stored one is not available.
    private static func preferredExpansionSound() -> AlertSound? {
        TextSnippetSupport.resolvedSoundName(
            stored: UtilityPreferences.standard.string(forKey: DefaultsKey.snippetSoundName))
            .flatMap { AlertSound(name: $0) }
    }

    /// Picks up a change to the sound preferences on their own. The picker
    /// fires on every arrow-key move through the list, and going through
    /// syncWithPreferences would reload every snippet and tear down and
    /// rebuild the event tap each time.
    ///
    /// `featureEnabled` is whether text snippets are on at all. Passed in
    /// by syncWithPreferences, which has already worked it out, so the two
    /// cannot answer that question differently.
    func syncExpansionSound(featureEnabled: Bool? = nil) {
        let featureOn = featureEnabled ?? (AppFeature.textSnippets.isAvailable
            && UtilityPreferences.standard.bool(forKey: DefaultsKey.textSnippetsEnabled))
        let soundEnabled = featureOn
            && UtilityPreferences.standard.bool(forKey: DefaultsKey.snippetSoundEnabled)
        let sound = soundEnabled ? Self.preferredExpansionSound() : nil
        inputLock.withLock { expansionSound = sound }
    }

    func suspend() { stop() }

    func setLibraryVisible(_ visible: Bool) {
        inputLock.withLock {
            libraryVisible = visible
            if visible { resetBufferLocked() }
        }
    }

    func setCommandBarVisible(_ visible: Bool) {
        inputLock.withLock {
            commandBarVisible = visible
            if visible { resetBufferLocked() }
        }
    }

    /// Reloads the stored snippets; called by the settings page after edits.
    private func reloadSnippets() {
        let all = TextSnippetSupport.decode(
            UtilityPreferences.standard.data(forKey: DefaultsKey.textSnippets))
        inputLock.withLock { installSnippets(all) }
    }

    /// Called with inputLock held.
    private func installSnippets(_ all: [TextSnippet]) {
        immediateSnippets = all.filter { $0.enabled && !$0.legacyBehavior && $0.expansion == .immediate }
        delimiterSnippets = all.filter { $0.enabled && !$0.legacyBehavior && $0.expansion == .afterDelimiter }
        legacyImmediateSnippets = all.filter { $0.enabled && $0.legacyBehavior && $0.expansion == .immediate }
        legacyDelimiterSnippets = all.filter { $0.enabled && $0.legacyBehavior && $0.expansion == .afterDelimiter }
    }

    private func start() {
        let thread = tapLifecycleLock.withLock { () -> Thread? in
            if tapThread != nil {
                if shouldStopTapThread { pendingTapRestart = true }
                return nil
            }
            shouldStopTapThread = false
            pendingTapRestart = false
            let thread = Thread { [weak self] in self?.runEventTap() }
            thread.name = "Anchor Text Expansion"
            thread.qualityOfService = .userInteractive
            tapThread = thread
            return thread
        }
        thread?.start()
    }

    private func stop() {
        let snapshot = tapLifecycleLock.withLock {
            () -> (runLoop: CFRunLoop?, tap: CFMachPort?, threadExists: Bool) in
            restartGate.invalidate()
            shouldStopTapThread = true
            pendingTapRestart = false
            return (tapRunLoop, tap, tapThread != nil)
        }
        if let tap = snapshot.tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let runLoop = snapshot.runLoop {
            CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) {
                CFRunLoopStop(runLoop)
            }
            CFRunLoopWakeUp(runLoop)
        } else if !snapshot.threadExists {
            tapLifecycleLock.withLock {
                shouldStopTapThread = false
                tapThread = nil
            }
        }
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
            self.activationObserver = nil
        }
        inputLock.withLock {
            focusedProcessIdentifier = nil
            buffer = ""; legacyBuffer = ""; legacyUndo.reset()
            installSnippets([])
            expansionSound = nil
        }
    }

    private func runEventTap() {
        autoreleasepool {
            let runLoop = CFRunLoopGetCurrent()
            tapLifecycleLock.withLock { tapRunLoop = runLoop }
            guard !tapLifecycleLock.withLock({ shouldStopTapThread }) else {
                if let ticket = clearEventTapThread() { startOnMain(ticket: ticket) }
                return
            }

            let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue)
                | (1 << CGEventType.leftMouseDown.rawValue)
                | (1 << CGEventType.rightMouseDown.rawValue)
            guard let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: mask,
                callback: { _, type, event, userInfo in
                    guard let userInfo else { return Unmanaged.passUnretained(event) }
                    let service = Unmanaged<TextSnippetService>.fromOpaque(userInfo)
                        .takeUnretainedValue()
                    return service.handle(type: type, event: event)
                },
                userInfo: Unmanaged.passUnretained(self).toOpaque()
            ) else {
                if let ticket = clearEventTapThread() { startOnMain(ticket: ticket) }
                return
            }

            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            tapLifecycleLock.withLock { self.tap = tap }
            CFRunLoopAddSource(runLoop, source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            DispatchQueue.main.async { [weak self] in self?.tapDidStart(tap) }

            if tapLifecycleLock.withLock({ shouldStopTapThread }) {
                CGEvent.tapEnable(tap: tap, enable: false)
            } else {
                CFRunLoopRun()
            }

            CGEvent.tapEnable(tap: tap, enable: false)
            CFRunLoopRemoveSource(runLoop, source, .commonModes)
            CFMachPortInvalidate(tap)
            if let ticket = clearEventTapThread() { startOnMain(ticket: ticket) }
        }
    }

    private func clearEventTapThread() -> UUID? {
        tapLifecycleLock.withLock {
            let ticket = pendingTapRestart ? restartGate.ticket : nil
            tap = nil
            tapRunLoop = nil
            tapThread = nil
            shouldStopTapThread = false
            pendingTapRestart = false
            return ticket
        }
    }

    private func startOnMain(ticket: UUID) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.tapLifecycleLock.withLock({ self.restartGate.accepts(ticket) }) else { return }
            // Re-evaluate availability, preference, permission, session and
            // the current snippet list instead of reviving the old demand.
            self.syncWithPreferences()
        }
    }

    private func tapDidStart(_ startedTap: CFMachPort) {
        let active = tapLifecycleLock.withLock {
            tap === startedTap && !shouldStopTapThread
        }
        guard active, activationObserver == nil else { return }
        let initialPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        inputLock.withLock { focusedProcessIdentifier = initialPID }
        // Switching apps invalidates whatever was half-typed there.
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            // Not when the Accessibility Keyboard itself comes forward: pressing
            // one of its keys is typing into the app you were already in, so the
            // buffer has to survive it. Otherwise this clears what the mouse-down
            // branch above just took care to keep.
            if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
               app.bundleIdentifier == AssistiveKeyboard.bundleID {
                return
            }
            guard let self else { return }
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self.inputLock.withLock {
                self.resetBufferLocked()
                self.focusedProcessIdentifier = app?.processIdentifier
            }
        }
    }

    private func resetBuffer() {
        inputLock.withLock { resetBufferLocked() }
    }

    private func resetBufferLocked() {
        focusGeneration = UUID()
        buffer = ""
        legacyBuffer = ""
        legacyUndo.reset()
    }

    // MARK: - Tap

    func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        #if DEBUG
        let testing = testPoster != nil
        #else
        let testing = false
        #endif
        guard testing || (AppFeature.textSnippets.isAvailable
            && UtilityPreferences.standard.bool(forKey: DefaultsKey.textSnippetsEnabled)
            && SessionActivity.shared.isActive
            && tapLifecycleLock.withLock({ !shouldStopTapThread })) else {
            return Unmanaged.passUnretained(event)
        }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            resetBuffer()
            let currentTap = tapLifecycleLock.withLock { shouldStopTapThread ? nil : tap }
            if SessionActivity.shared.isActive, AXIsProcessTrusted(), let currentTap {
                CGEvent.tapEnable(tap: currentTap, enable: true)
            } else {
                DispatchQueue.main.async { [weak self] in self?.syncWithPreferences() }
            }
            return Unmanaged.passUnretained(event)
        }
        // Clicks move the caret somewhere unknown; the half-typed trigger is
        // no longer where the deletes would land. A click on the Accessibility
        // Keyboard is the exception: there the mouse is how a key is pressed,
        // so the click types a character and leaves the caret alone. Window
        // enumeration is skipped when the keyboard is not running.
        if type == .leftMouseDown || type == .rightMouseDown {
            if !AssistiveKeyboard.ownsPoint(event.location) { resetBuffer() }
            return Unmanaged.passUnretained(event)
        }
        guard type == .keyDown else { return Unmanaged.passUnretained(event) }
        // Never react to our own synthetic typing.
        guard event.getIntegerValueField(.eventSourceUserData) != Self.syntheticMarker else {
            return Unmanaged.passUnretained(event)
        }
        // Password fields: the system enables secure input; typing there must
        // stay exactly as typed, and the buffer must not remember any of it.
        guard !IsSecureEventInputEnabled() else {
            resetBuffer()
            return Unmanaged.passUnretained(event)
        }
        // Visibility is mirrored behind the same lock as the buffer, so this
        // callback never has to ask AppKit or wait for the main thread.
        guard !inputLock.withLock({ libraryVisible || commandBarVisible }) else {
            resetBuffer()
            return Unmanaged.passUnretained(event)
        }
        // Shortcuts are commands, not text.
        if !event.flags.intersection([.maskCommand, .maskControl]).isEmpty {
            resetBuffer()
            return Unmanaged.passUnretained(event)
        }

        let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
        let optionHeld = event.flags.contains(.maskAlternate)
        let previous = inputLock.withLock { () -> (LegacySnippetUndoState.Entry, SnippetDeferredOrigin?)? in
            if optionHeld { legacyBuffer = ""; legacyUndo.reset() }
            return legacyUndo.observeInput().map { ($0, deferredOriginLocked(for: event)) }
        }
        switch keyCode {
        case kVK_Delete:
            if let (previous, origin) = previous, event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                inputLock.withLock { buffer = ""; legacyBuffer = "" }
                return postExpansion(deleteCount: previous.inserted.count,
                                     text: previous.trigger,
                                     trailingKeyCode: nil, trailingFlags: [],
                                     origin: origin)
                    ? nil : Unmanaged.passUnretained(event)
            }
            inputLock.withLock {
                if !buffer.isEmpty { buffer.removeLast() }
                if !legacyBuffer.isEmpty { legacyBuffer.removeLast() }
            }
            return Unmanaged.passUnretained(event)
        case kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow, kVK_Escape,
             kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown, kVK_ForwardDelete:
            resetBuffer()
            return Unmanaged.passUnretained(event)
        default:
            break
        }

        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        event.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &length, unicodeString: &characters)
        guard length > 0 else { return Unmanaged.passUnretained(event) }
        let typed = String(utf16CodeUnits: characters, count: length)

        let first = typed.first
        let standardDelimiter = first.map(TextSnippetSupport.delimiters.contains) ?? false
        let legacyDelimiter = first.map(TextSnippetSupport.legacyDelimiters.contains) ?? false
        if standardDelimiter || legacyDelimiter {
            // A delimiter can complete an afterDelimiter trigger. The typed
            // delimiter is swallowed and kept after the replacement, either
            // in the same paste or as the original key after typed injection.
            let matched = inputLock.withLock { () -> (TextSnippet, SnippetDeferredOrigin?)? in
                let advanced = standardDelimiter ? first.flatMap {
                    TextSnippetSupport.matchAfterDelimiter(buffer: buffer, delimiter: $0, snippets: delimiterSnippets)
                } : nil
                let classic = !optionHeld && legacyDelimiter ? first.flatMap {
                    TextSnippetSupport.matchAfterDelimiter(buffer: legacyBuffer, delimiter: $0, snippets: legacyDelimiterSnippets)
                } : nil
                let match = TextSnippetSupport.longerMatch(advanced, classic)
                if standardDelimiter || match != nil { buffer = ""; legacyBuffer = "" }
                return match.map { ($0, deferredOriginLocked(for: event)) }
            }
            if let (matched, origin) = matched {
                return expand(matched,
                              deleteCount: matched.trigger.count,
                              trailingKeyCode: matched.legacyBehavior ? nil : CGKeyCode(keyCode),
                              trailingFlags: event.flags,
                              trailingText: matched.legacyBehavior ? "" : typed,
                              failureKeyCode: CGKeyCode(keyCode),
                              failureFlags: event.flags,
                              origin: origin)
                    ? nil
                    : Unmanaged.passUnretained(event)
            }
            if standardDelimiter { return Unmanaged.passUnretained(event) }
        }

        let matched = inputLock.withLock { () -> (TextSnippet, SnippetDeferredOrigin?)? in
            buffer = TextSnippetSupport.bufferAppending(buffer, typed: typed)
            if !optionHeld && (!legacyImmediateSnippets.isEmpty || !legacyDelimiterSnippets.isEmpty) {
                legacyBuffer = TextSnippetSupport.bufferAppending(legacyBuffer, typed: typed)
            }
            let advanced = TextSnippetSupport.match(buffer: buffer, expansion: .immediate, snippets: immediateSnippets)
            let classic = !optionHeld && !legacyDelimiter
                ? TextSnippetSupport.match(buffer: legacyBuffer, expansion: .immediate, snippets: legacyImmediateSnippets) : nil
            let match = TextSnippetSupport.longerMatch(advanced, classic)
            if match != nil { buffer = ""; legacyBuffer = "" }
            return match.map { ($0, deferredOriginLocked(for: event)) }
        }
        if let (matched, origin) = matched {
            // Suppress the final trigger event once the replacement path has
            // accepted it. A busy transient paste fails open to normal typing.
            return expand(matched,
                          deleteCount: max(0, matched.trigger.count - typed.count),
                          trailingKeyCode: nil,
                          trailingFlags: [],
                          trailingText: "",
                          failureKeyCode: CGKeyCode(keyCode),
                          failureFlags: event.flags,
                          origin: origin)
                ? nil
                : Unmanaged.passUnretained(event)
        }
        return Unmanaged.passUnretained(event)
    }

    // MARK: - Expansion

    @discardableResult
    private func expand(_ snippet: TextSnippet,
                        deleteCount: Int,
                        trailingKeyCode: CGKeyCode?,
                        trailingFlags: CGEventFlags,
                        trailingText: String,
                        failureKeyCode: CGKeyCode?,
                        failureFlags: CGEventFlags = [],
                        origin: SnippetDeferredOrigin?) -> Bool {
        let playSound = expansionSoundCue()
        let generation = inputLock.withLock { legacyUndo.generation }
        let post = { () -> Bool in
            // Variable expansion is decided while the triggering event still
            // belongs to this callback. Only an explicit clipboard variable
            // pays for a synchronous read; the multiline write itself runs on
            // the shared pasteboard lane.
            let clipboard = TextSnippetSupport.needsClipboard(snippet)
                ? NSPasteboard.general.string(forType: .string)
                : nil
            let text = TextSnippetSupport.expand(
                snippet,
                date: Date(),
                clipboard: clipboard
            )
            let didExpand = { [weak self] in
                playSound?()
                guard snippet.legacyBehavior, !text.isEmpty, let self else { return }
                self.inputLock.withLock {
                    self.legacyUndo.arm(trigger: snippet.trigger, inserted: text, generation: generation)
                }
            }
            return self.postExpansion(deleteCount: deleteCount,
                                      text: text,
                                      trailingKeyCode: trailingKeyCode,
                                      trailingFlags: trailingFlags,
                                      trailingText: trailingText,
                                      failureKeyCode: failureKeyCode,
                                      failureFlags: failureFlags,
                                      didExpand: didExpand,
                                      origin: origin)
        }
        return Thread.isMainThread ? post() : DispatchQueue.main.sync(execute: post)
    }

    /// Hung off the replacement going out rather than off `postExpansion`'s
    /// return value: a transient paste reports success as soon as it reaches
    /// the pasteboard lane, so its return cannot tell a paste that went out
    /// from one that failed open to typing. It also keeps the sound behind
    /// the paste instead of ahead of it, since the shortcut waits for the
    /// modifiers to come up.
    ///
    /// Nil when no sound is retained, which is when the feature is off.
    private func expansionSoundCue() -> (() -> Void)? {
        guard let sound = inputLock.withLock({ expansionSound }) else { return nil }
        return {
            // Async because the typed path calls this while the tap callback
            // may still be blocked on the main queue, and asking the sound
            // server to play is a round trip that must not sit inside the
            // window macOS disables the tap for.
            DispatchQueue.main.async { sound.play() }
        }
    }

    // Called under inputLock as part of matching, before main-queue capture.
    private func deferredOriginLocked(for event: CGEvent) -> SnippetDeferredOrigin? {
        let eventPID = pid_t(exactly: event.getIntegerValueField(.eventTargetUnixProcessID))
        let postingPID = eventPID.flatMap { $0 > 0 ? $0 : nil }
        guard let targetPID = postingPID ?? focusedProcessIdentifier else { return nil }
        let generation = tapLifecycleLock.withLock { restartGate.ticket }
        return SnippetDeferredOrigin(targetPID: targetPID, focus: focusGeneration, tapGeneration: generation)
    }

    private func postExpansion(deleteCount: Int, text: String, trailingKeyCode: CGKeyCode?,
                               trailingFlags: CGEventFlags, trailingText: String = "",
                               failureKeyCode: CGKeyCode? = nil, failureFlags: CGEventFlags = [],
                               didExpand: (() -> Void)? = nil, origin: SnippetDeferredOrigin?) -> Bool {
        #if DEBUG
        if let testPoster {
            return testPoster(deleteCount, text, trailingKeyCode, trailingFlags, trailingText,
                              failureKeyCode, failureFlags, didExpand)
        }
        #endif
        guard TextSnippetSupport.requiresPaste(text) else {
            return Self.postExpansion(deleteCount: deleteCount, text: text, trailingKeyCode: trailingKeyCode,
                                      trailingFlags: trailingFlags, trailingText: trailingText, didExpand: didExpand)
        }
        let post = {
            guard let origin, let delivery = self.captureDeferredDelivery(origin) else { return false }
            return Self.postExpansion(deleteCount: deleteCount, text: text, trailingKeyCode: trailingKeyCode,
                                      trailingFlags: trailingFlags, trailingText: trailingText,
                                      failureKeyCode: failureKeyCode, failureFlags: failureFlags, didExpand: didExpand,
                                      delivery: delivery)
        }
        return Thread.isMainThread ? post() : DispatchQueue.main.sync(execute: post)
    }

    private func captureDeferredDelivery(_ origin: SnippetDeferredOrigin) -> SnippetDeferredDelivery? {
        guard let target = NSWorkspace.shared.frontmostApplication, !target.isTerminated,
              let session = SessionActivity.shared.captureActiveSession() else { return nil }
        let delivery = SnippetDeferredDelivery(targetPID: target.processIdentifier, canPrepare: { [weak self] in
            guard let self, AppFeature.textSnippets.isAvailable,
                  UtilityPreferences.standard.bool(forKey: DefaultsKey.textSnippetsEnabled),
                  SessionActivity.shared.acceptsSession(session),
                  self.inputLock.withLock({ self.focusGeneration == origin.focus }) else { return false }
            return self.tapLifecycleLock.withLock { self.restartGate.accepts(origin.tapGeneration) && !self.shouldStopTapThread }
        }, canReplayKey: { [weak self] in
            guard let self, AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
                  SessionActivity.shared.acceptsSession(session), !target.isTerminated,
                  let frontmost = NSWorkspace.shared.frontmostApplication else { return false }
            return self.inputLock.withLock {
                origin.matches(frontmostPID: frontmost.processIdentifier, focus: self.focusGeneration)
            }
        })
        return delivery.canPost() ? delivery : nil
    }

    /// Also the snippet library's insertion path (deleteCount 0): one typing
    /// routine, one synthetic marker, one set of quirks.
    @discardableResult
    static func postExpansion(deleteCount: Int,
                              text: String,
                              trailingKeyCode: CGKeyCode?,
                              trailingFlags: CGEventFlags,
                              trailingText: String = "",
                              failureKeyCode: CGKeyCode? = nil,
                              failureFlags: CGEventFlags = [],
                              didExpand: (() -> Void)? = nil,
                              delivery: SnippetDeferredDelivery? = nil) -> Bool {
        let source = CGEventSource(stateID: .hidSystemState)
        source?.userData = syntheticMarker

        func post(_ event: CGEvent?) {
            if let delivery { event?.postToPid(delivery.targetPID) }
            else { event?.post(tap: .cghidEventTap) }
        }
        func postKey(_ keyCode: CGKeyCode, flags: CGEventFlags = []) {
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: down)
                event?.flags = flags
                post(event)
            }
        }

        if TextSnippetSupport.requiresPaste(text) {
            let payload = TextSnippetSupport.pastePayload(text: text, trailingText: trailingText)
            return TransientPaste.shared.paste(
                payload,
                targetPID: delivery?.targetPID,
                shouldPrepare: { delivery?.canPrepare() ?? true },
                shouldPost: { delivery?.canPost() ?? true },
                willPostShortcut: {
                    for _ in 0..<deleteCount { postKey(CGKeyCode(kVK_Delete)) }
                },
                didPostShortcut: { didExpand?() },
                didFail: {
                    guard delivery?.canReplayKey() ?? true else { return }
                    if let failureKeyCode { postKey(failureKeyCode, flags: failureFlags) }
                }
            )
        }

        for _ in 0..<deleteCount { postKey(CGKeyCode(kVK_Delete)) }

        // Typed injection instead of pasting: the clipboard stays untouched.
        // Keystroke events carry at most ~20 UTF-16 units reliably.
        let units = Array(text.utf16)
        var index = 0
        while index < units.count {
            var end = min(index + 20, units.count)
            // Never split a surrogate pair across chunks: two lone halves in
            // separate events render as replacement characters in some apps.
            if end < units.count, UTF16.isLeadSurrogate(units[end - 1]) {
                end -= 1
            }
            let chunk = Array(units[index..<end])
            for down in [true, false] {
                guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { continue }
                event.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                post(event)
            }
            index = end
        }

        if let trailingKeyCode {
            postKey(trailingKeyCode, flags: trailingFlags)
        }
        didExpand?()
        return true
    }
}

/// One alert sound file registered with the system sound server, so it
/// plays the way the Mac's own alert sounds do: through the sound effects
/// output device, at the alert volume, with the screen flash Accessibility
/// can ask for in place of a sound. NSSound would play it on the default
/// output device at the main volume, ignoring all three.
private final class AlertSound {
    private let soundID: SystemSoundID

    init?(name: String) {
        var soundID: SystemSoundID = 0
        let url = TextSnippetSupport.soundFileURL(for: name) as CFURL
        guard AudioServicesCreateSystemSoundID(url, &soundID) == noErr else { return nil }
        self.soundID = soundID
    }

    deinit {
        AudioServicesDisposeSystemSoundID(soundID)
    }

    func play() {
        // The completion holds this instance until playback ends, so a
        // preview that resolved its own sound is not disposed mid-note.
        AudioServicesPlayAlertSoundWithCompletion(soundID) { withExtendedLifetime(self) {} }
    }
}
