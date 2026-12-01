// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Combine
import CoreGraphics

/// Rewrites mouse wheel events only, leaving the trackpad on macOS natural
/// scrolling: a modifying tap at the HID level (before the window server
/// derives pixel deltas from the wheel ticks), appended at the tail. It caps
/// every event at one notch for linear scrolling, redirects modifier-held
/// vertical ticks when requested and flips the selected axis deltas; any of
/// those features keeps the tap alive.
///
/// Wheel detection: discrete events (`isContinuous == 0`) are wheels; events
/// flagged continuous are wheels only when they carry no gesture phase at all.
/// Toggling takes effect immediately. Requires Accessibility.
///
/// Apps on this feature's own exception list (issue #358) keep the direction
/// macOS gives them. The list is separate from the smooth scrolling one on
/// purpose, so excepting an app from the glide never leaves it scrolling
/// backwards; when both features are on, the flip happens inside the smooth
/// scrolling tap and honors this same list. Linear scrolling keeps a list of
/// its own, honored the same way in both taps, so a game or a 3D tool that
/// counts the notches itself can be left out of the cap alone.
final class ScrollInverter: ObservableObject {
    static let shared: ScrollInverter = {
        let service = ScrollInverter()
        existing = service
        return service
    }()
    // Main-thread sibling lookups must not create a scroll service.
    private(set) static weak var existing: ScrollInverter?

    /// True while the wheel tap is installed, for any feature it serves.
    @Published private(set) var isRunning = false

    /// This process's own id, compared against the one every event carries.
    private static let ownProcessID = Int64(getpid())

    private var tap: PointerTapRunLoop.Registration?
    /// Orders event mutations against retirement without covering preference
    /// reads or exception matching on the pointer thread.
    private let tapStateLock = NSLock()
    /// Timestamp (ns, event clock) of the last event carrying a gesture phase —
    /// only touch devices emit those. Guarded by tapStateLock.
    private var lastGesturePhaseTimestamp: UInt64?
    private let linearCarry = LinearScrollCarry()
    private var linearPreferenceObserver: ScrollDisablePreferenceObserver?
    private var sessionObservation: UUID?
    private var tapCreationRetryUsed = false
    private var tapCreationRetryWork: DispatchWorkItem?

    private init() {}

    /// Applies the persisted preference; safe to call repeatedly.
    func syncWithPreferences() {
        UtilityWorkspace.shared.prepareOwnership()
        SmoothScrollService.existing?.retireUnavailableScrollOptions()
        let direction = ScrollDirectionPreferences()
        let linearWanted = Self.linearScrollWanted
        let needsTap = (direction.isEnabled || linearWanted) && Permissions.shared.accessibility
        observeSession(whileRequested: needsTap)
        if needsTap && SessionActivity.shared.isActive {
            ScrollWheelTarget.shared.setEnabled(direction.horizontalModifier != nil)
            start(linearWanted: linearWanted)
        } else {
            stop()
        }
    }

    /// Force-stops the tap regardless of the preference. Used before the app
    /// resets its own permissions, so a revoked Accessibility grant can never
    /// leave a live tap behind.
    func suspend() {
        observeSession(whileRequested: false)
        stop()
    }

    private func observeSession(whileRequested requested: Bool) {
        if requested, sessionObservation == nil {
            sessionObservation = SessionActivity.shared.onChange { [weak self] _ in
                self?.syncWithPreferences()
            }
        } else if !requested, let sessionObservation {
            SessionActivity.shared.removeChangeHandler(sessionObservation)
            self.sessionObservation = nil
        }
    }

    private func observeLinearPreference(whileInstalled wanted: Bool) {
        if wanted, linearPreferenceObserver == nil {
            linearPreferenceObserver = ScrollDisablePreferenceObserver(
                defaults: UtilityPreferences.standard, key: DefaultsKey.linearScrollEnabled
            ) { [linearCarry] in linearCarry.reset() }
        } else if !wanted {
            linearPreferenceObserver = nil
            linearCarry.reset()
        }
    }

    /// Linear scrolling keeps the tap alive on its own, next to the direction
    /// features; its keys survive the hub uninstalling it.
    private static var linearScrollWanted: Bool {
        AppFeature.linearScroll.isAvailable
            && UtilityPreferences.standard.bool(forKey: DefaultsKey.linearScrollEnabled)
    }

    /// Each list's source apps are tracked only while its feature is one the
    /// tap is up for, so a list left behind by the other feature costs nothing.
    private func setSourceTracking(_ running: Bool) {
        let exceptions = MouseAppExceptions.shared
        exceptions.setSourceTracking(running && ScrollDirectionPreferences().isEnabled, for: .scrollDirection)
        exceptions.setSourceTracking(running && Self.linearScrollWanted, for: .linearScroll)
    }

    private func start(linearWanted: Bool) {
        if let tap = tapStateLock.withLock({ tap }) {
            observeLinearPreference(whileInstalled: linearWanted)
            tap.reenable()
            setSourceTracking(true)
            isRunning = true
            return
        }
        setSourceTracking(true)
        guard let tap = PointerTapRunLoop.Registration(
            at: .cghidEventTap,
            place: .tailAppendEventTap,
            events: CGEventMask(1 << CGEventType.scrollWheel.rawValue),
            callback: { [weak self] tap, type, event in
                guard let self else { return Unmanaged.passUnretained(event) }
                return self.handle(tap: tap, type: type, event: event)
            }
        ) else {
            ScrollWheelTarget.shared.setEnabled(false)
            setSourceTracking(false)
            isRunning = false
            // A create that fails during the session handoff gets one more look once the switch settles.
            guard !tapCreationRetryUsed else { return }
            tapCreationRetryUsed = true
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.tapCreationRetryWork = nil
                self.syncWithPreferences()
            }
            tapCreationRetryWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
            return
        }

        tapCreationRetryUsed = false
        tapCreationRetryWork?.cancel()
        tapCreationRetryWork = nil
        observeLinearPreference(whileInstalled: linearWanted)
        tapStateLock.withLock { self.tap = tap }
        tap.attach()
        isRunning = true
    }

    private func stop() {
        ScrollWheelTarget.shared.setEnabled(false)
        tapCreationRetryWork?.cancel()
        tapCreationRetryWork = nil
        tapCreationRetryUsed = false
        setSourceTracking(false)
        tapStateLock.withLock {
            tap?.retire()
            tap = nil
            lastGesturePhaseTimestamp = nil
        }
        observeLinearPreference(whileInstalled: false)
        isRunning = false
    }

    private func handle(tap registration: PointerTapRunLoop.Registration,
                        type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // macOS disables taps that stall or when the session locks; re-arm,
        // unless this session is the one that was switched away from, where
        // the stall is the reason the tap was disabled and re-arming feeds it.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            tapStateLock.withLock {
                if tap === registration, SessionActivity.shared.isActive { registration.reenable() }
            }
            return Unmanaged.passUnretained(event)
        }
        guard type == .scrollWheel else { return Unmanaged.passUnretained(event) }
        // Smooth scrolling swallows the wheel before this tap and already
        // turned its glide around, so flipping the glide here would cancel
        // that out and inverting would look broken while both are on. The
        // process id is checked too: the only scroll events this app posts
        // are those glide frames.
        let sourceProcessID = event.getIntegerValueField(.eventSourceUnixProcessID)
        guard event.getIntegerValueField(.eventSourceUserData) != ScrollWheelSupport.syntheticTag,
              sourceProcessID != Self.ownProcessID else {
            return Unmanaged.passUnretained(event)
        }

        let traits = ScrollWheelEventTraits(
            isContinuous: event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0,
            momentumPhase: event.getIntegerValueField(.scrollWheelEventMomentumPhase),
            scrollPhase: event.getIntegerValueField(.scrollWheelEventScrollPhase),
            scrollCount: event.getIntegerValueField(.scrollWheelEventScrollCount)
        )
        let timestamp = EventTimestamp.nanoseconds(of: event)
        let gesture: (secondsSincePhase: Double?, carryGeneration: UInt64)? = tapStateLock.withLock {
            guard tap === registration else { return nil }
            let elapsed = lastGesturePhaseTimestamp.map { Double(timestamp &- $0) / 1_000_000_000.0 }
            if traits.momentumPhase != 0 || traits.scrollPhase != 0 {
                lastGesturePhaseTimestamp = timestamp
            }
            return (elapsed, linearCarry.generation)
        }

        guard let gesture, ScrollWheelSupport.isMouseWheel(traits,
                                                            secondsSinceLastGesturePhase: gesture.secondsSincePhase)
        else { return Unmanaged.passUnretained(event) }

        let defaults = UtilityPreferences.standard
        let direction = ScrollDirectionPreferences(defaults: defaults)
        let directionApplies = direction.isEnabled
            && !MouseAppExceptions.shared.excludesPointerTarget(
                .scrollDirection, at: event.location, sourceProcessID: sourceProcessID)
        // Control-wheel is native zoom. Only the explicit Control-to-horizontal
        // shortcut turns it into scrolling; a direction exception or one of
        // our own windows leaves it as zoom too.
        let targetsOwnWindow = directionApplies && direction.horizontalModifier != nil
            && ScrollWheelTarget.shared.contains(event.location)
        let controlRedirects = directionApplies
            && direction.horizontalModifier == .control
            && event.flags.intersection([.maskShift, .maskAlternate, .maskControl, .maskCommand]) == .maskControl
            && ScrollWheelSupport.isVerticalOnly(event)
            && !targetsOwnWindow
        let nativeZoom = event.flags.contains(.maskControl) && !controlRedirects
        let linesPerNotch = nativeZoom ? nil : ScrollWheelSupport.linearLinesPerNotch(
            defaults: defaults,
            isAvailable: AppFeature.linearScroll.isAvailable,
            isExcepted: {
                MouseAppExceptions.shared.excludesPointerTarget(
                    .linearScroll,
                    at: event.location,
                    sourceProcessID: sourceProcessID)
            })
        return tapStateLock.withLock {
            guard tap === registration else { return Unmanaged.passUnretained(event) }
            return adjust(event, traits: traits, linesPerNotch: linesPerNotch,
                          generation: gesture.carryGeneration, direction: direction,
                          directionApplies: directionApplies, targetsOwnWindow: targetsOwnWindow)
        }
    }

    /// Commit the carry and event edits while this registration still owns the tap.
    private func adjust(_ event: CGEvent, traits: ScrollWheelEventTraits, linesPerNotch: Int?,
                        generation: UInt64, direction: ScrollDirectionPreferences,
                        directionApplies: Bool, targetsOwnWindow: Bool) -> Unmanaged<CGEvent>? {
        if let linesPerNotch {
            // Capture both axes before any set: writing a line delta makes the
            // system rederive its point and fixed-point fields.
            let rawVertical = ScrollWheelAxisDelta(
                line: event.getIntegerValueField(.scrollWheelEventDeltaAxis1),
                point: event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1),
                fixedPoint: event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1))
            let rawHorizontal = ScrollWheelAxisDelta(
                line: event.getIntegerValueField(.scrollWheelEventDeltaAxis2),
                point: event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2),
                fixedPoint: event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2))
            if let (linearVertical, linearHorizontal) = linearCarry.reduce(
                vertical: rawVertical, horizontal: rawHorizontal,
                isContinuous: traits.isContinuous, linesPerNotch: linesPerNotch,
                generation: generation
            ) {
                // A fraction of a notch is carried into the next event rather
                // than delivered as an event that moves nothing.
                if rawVertical.hasMovement || rawHorizontal.hasMovement,
                   !linearVertical.hasMovement, !linearHorizontal.hasMovement {
                    return nil
                }
                // Every axis that moves is written back, even when the capped line
                // matches the one already there: a discrete event's line is what
                // the system rederives the other fields from, so writing it is
                // what takes a high-resolution wheel's leftover fraction out.
                ScrollWheelSupport.writeLinear(
                    vertical: rawVertical.hasMovement ? linearVertical : nil,
                    horizontal: rawHorizontal.hasMovement ? linearHorizontal : nil,
                    to: event, isContinuous: traits.isContinuous)
            }
        } else {
            // A fraction belongs to the active linear stream. Do not let it
            // reappear after an excepted app or an off/uninstalled interval.
            linearCarry.reset()
        }

        // The direction features read their own availability here: linear
        // scrolling may be what keeps this tap alive, so the tap running says
        // nothing about whether the wheel should be turned or redirected.
        if directionApplies {
            ScrollWheelSupport.applyDirection(
                to: event, isContinuous: traits.isContinuous,
                invertVertical: direction.invertVertical,
                invertHorizontal: direction.invertHorizontal,
                horizontalModifier: direction.horizontalModifier,
                targetsOwnWindow: targetsOwnWindow
            )
        }
        return Unmanaged.passUnretained(event)
    }
}
