// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import IOKit

/// Middle-click emulation for trackpads: a three-finger PHYSICAL click (four
/// while macOS three-finger drag owns three fingers) becomes a middle click
/// (mouse wheel click), and an opt-in tap mode fires
/// it from a light three or four finger tap (issue #161). By default taps,
/// swipes and resting fingers never click. Contact data comes from the
/// MultitouchSupport private framework (the only source; every middle-click
/// utility uses it), loaded via dlopen/dlsym so a macOS that changes it
/// degrades to the feature simply staying off. Requires Accessibility for
/// the event tap. The same tap recognizer also opens the radial menu from a
/// four-finger tap, so the service runs for either feature.
final class MiddleClickService: ObservableObject {
    static let shared = MiddleClickService()

    @Published private(set) var isRunning = false
    /// The system's own three-finger drag gesture (Accessibility) is enabled:
    /// it owns three-finger touches and synthesizes clicks from unpressed
    /// contact, so the press moves to four fingers and Settings shows why.
    @Published private(set) var systemDragGestureConflict = false
    /// Middle click started but MultitouchSupport gave it no touch device, so
    /// no contact can ever arrive. A pause or session switch clears it.
    @Published private(set) var touchDeviceMissing = false

    private var tap: PointerTapRunLoop.Registration?
    /// Guards the installed tap and the press state below: the callback runs
    /// on the pointer thread while the main thread arms and tears the feature
    /// down.
    private let tapStateLock = NSLock()
    /// Guards the cached system gesture setting, read on the tap callback and
    /// written on the main thread.
    private let dragLock = NSLock()
    private var dragGestureRefreshScheduled = false
    /// Retains the MTDeviceRefs while listening; the framework hands out
    /// CF objects owned by this array.
    private var deviceList: CFArray?
    private var observers: [Any] = []
    private var hotplugPort: IONotificationPortRef?
    private var hotplugIterators: [io_iterator_t] = []
    /// Whether presses are turned into middle clicks. Off while the service
    /// runs only for the radial menu's tap. Guarded by `tapStateLock`.
    private var middleClickOn = false
    /// A physical primary or secondary press is currently being relayed as a
    /// middle button, so its drag and release must transform too.
    private var middleButtonHeld = false
    /// A duplicate native down was dropped; its drag and up must be dropped as
    /// well instead of leaking an orphan event or ending the real held click.
    private var suppressedButtonSequence = false
    /// The process that received the transformed down. A recovery up targets
    /// the same process even while this app is terminating.
    private var middleButtonTargetPID: pid_t?
    private var pendingReleases: [MiddleRelease] = []
    /// When the hold began; a hold without its release for far too long means
    /// the up was lost (tap briefly disabled), and the flag must not keep
    /// swallowing clicks forever.
    private var middleButtonHeldSince: TimeInterval = 0
    /// When the last transformed click finished, for the bounce guard.
    private var lastTransformEnd: TimeInterval?
    /// Cached three-finger drag system setting; re-read at most every 2 s,
    /// always on the main thread, never from the event path.
    private var dragGestureCache: (enabled: Bool, readAt: TimeInterval) = (false, -10)

    /// Contact state shared between the multitouch callback thread and the
    /// main thread; every access goes through `stateLock`.
    private let stateLock = NSLock()
    private var fingerCount = 0
    private var lastFrameUptime: TimeInterval = 0
    /// When the contact count last changed, for the press settle guard.
    private var fingerCountSince: TimeInterval = 0

    // Tap-to-middle-click (issue #161), all under `stateLock`. A candidate
    // starts when the chosen finger count lands, collects movement, and is
    // judged when every finger lifts.
    private var tapFingers = 0
    private var radialMenuTapFingers = 0
    /// The finger count the current candidate started with: the larger count
    /// takes over when both taps are on and a fourth finger lands.
    private var tapCandidateFingers = 0
    private var tapDragConflict = false
    private var tapStartUptime: TimeInterval?
    private var tapStartPosition: (x: Float, y: Float)?
    private var tapStartSpread: Float?
    private var tapMaxMovement: Float = 0
    private var tapMaxSpreadChange: Float = 0
    private var tapExceededCount = false
    private var tapSawButton = false
    private var tapPositionUnavailable = false
    private var tapConfiguration = UUID()

    private init() {
        // Multitouch callbacks and the filter tap belong only to the login
        // session on screen. A switched-away process must own neither.
        SessionActivity.shared.onChange { [weak self] _ in
            self?.syncWithPreferences()
        }
    }

    func syncWithPreferences() {
        UtilityWorkspace.shared.prepareOwnership()
        let defaults = UtilityPreferences.standard
        let enabled = AppFeature.middleClick.isAvailable
            && defaults.bool(forKey: DefaultsKey.middleClickEnabled)
        let tap = enabled ? Defaults.sanitizedMiddleClickTapFingers(
            defaults.integer(forKey: DefaultsKey.middleClickTapFingers)) : 0
        let radialMenuTap = MiddleClickSupport.radialMenuTapFingers(
            radialMenuWantsTap: AppFeature.radialMenu.isAvailable
                && defaults.bool(forKey: DefaultsKey.radialMenuEnabled)
                && RadialMenuSupport.decodeProfiles(defaults.data(forKey: DefaultsKey.radialMenuProfiles),
                                                    defaults: defaults).contains(where: \.trackpadTap),
            middleClickTapFingers: tap)
        tapStateLock.withLock { middleClickOn = enabled }
        stateLock.lock()
        tapFingers = tap
        radialMenuTapFingers = radialMenuTap
        tapConfiguration = UUID()
        resetTapCandidateLocked()
        stateLock.unlock()
        refreshDragGestureConflict()
        if SessionActivitySupport.tapShouldRun(
            featureWanted: enabled || radialMenuTap > 0,
            accessibilityGranted: AXIsProcessTrusted(),
            sessionIsActive: SessionActivity.shared.isActive
        ) {
            start()
        } else {
            stop()
        }
    }

    /// Re-reads the conflicting system gesture; Settings calls this when the
    /// Mouse tab appears so the warning reflects reality.
    func refreshDragGestureConflict() {
        let enabled = Self.systemThreeFingerDragEnabled()
        dragLock.lock()
        dragGestureCache = (enabled, ProcessInfo.processInfo.systemUptime)
        dragGestureRefreshScheduled = false
        dragLock.unlock()
        if systemDragGestureConflict != enabled {
            systemDragGestureConflict = enabled
        }
        stateLock.lock()
        tapDragConflict = enabled
        stateLock.unlock()
    }

    /// Answers from the cache: reading a system preference and publishing the
    /// conflict belong on the main thread, never in the path of a click. A
    /// stale answer refreshes behind the press and applies to the next one.
    private func dragGestureEnabled(now: TimeInterval) -> Bool {
        dragLock.lock()
        let cache = dragGestureCache
        let needsRefresh = now - cache.readAt > 2 && !dragGestureRefreshScheduled
        if needsRefresh { dragGestureRefreshScheduled = true }
        dragLock.unlock()
        if needsRefresh {
            DispatchQueue.main.async { [weak self] in self?.refreshDragGestureConflict() }
        }
        return cache.enabled
    }

    private static func systemThreeFingerDragEnabled() -> Bool {
        boolPreference("TrackpadThreeFingerDrag", domain: "com.apple.AppleMultitouchTrackpad")
            || boolPreference("TrackpadThreeFingerDrag",
                              domain: "com.apple.driver.AppleBluetoothMultitouch.trackpad")
    }

    private static func boolPreference(_ key: String, domain: String) -> Bool {
        guard let value = CFPreferencesCopyAppValue(key as CFString, domain as CFString) else {
            return false
        }
        return (value as? NSNumber)?.boolValue ?? false
    }

    /// Force-stops everything regardless of the preference. Used by Cleaning
    /// Mode (wiping the trackpad is nothing but stray contacts) and before
    /// the app resets its own permissions.
    func suspend() { stop(forShutdown: true) }

    // MARK: - Lifecycle

    private func start() {
        guard tapStateLock.withLock({ tap }) == nil else { return }
        guard Multitouch.available else {
            touchDeviceMissing = true
            return
        }

        guard let tap = PointerTapRunLoop.Registration(
            at: .cgSessionEventTap,
            place: .headInsertEventTap,
            events: CGEventMask(1 << CGEventType.leftMouseDown.rawValue)
                | CGEventMask(1 << CGEventType.leftMouseUp.rawValue)
                | CGEventMask(1 << CGEventType.leftMouseDragged.rawValue)
                | CGEventMask(1 << CGEventType.rightMouseDown.rawValue)
                | CGEventMask(1 << CGEventType.rightMouseUp.rawValue)
                | CGEventMask(1 << CGEventType.rightMouseDragged.rawValue),
            callback: { [weak self] tap, type, event in
                guard let self else { return Unmanaged.passUnretained(event) }
                return self.handle(tap: tap, type: type, event: event)
            }
        ) else { return }

        tapStateLock.withLock { self.tap = tap }
        tap.attach()

        startMultitouch()
        installObservers(for: tap)
        isRunning = true
    }

    private func stop(forShutdown: Bool = false) {
        let (registration, release) = tapStateLock.withLock {
            let current = tap
            tap = nil
            let release = takeHeldMiddleButton()
            lastTransformEnd = nil
            return (current, release)
        }
        if let registration {
            registration.retire { [weak self] in
                guard let release else { return }
                self?.deliver(release)
            }
        }
        // During application teardown, flush any up still waiting behind
        // the pointer callback before WindowServer loses our process.
        if forShutdown { flushPendingReleases() }
        stopMultitouch()
        removeObservers()
        stateLock.lock()
        fingerCount = 0
        lastFrameUptime = 0
        fingerCountSince = 0
        tapConfiguration = UUID()
        resetTapCandidateLocked()
        stateLock.unlock()
        isRunning = false
        touchDeviceMissing = false
    }

    /// Trackpads come and go across sleep and Bluetooth: drop every contact
    /// registration and rebuild from the current device list.
    private func restartMultitouch() {
        guard tapStateLock.withLock({ tap }) != nil else { return }
        stopMultitouch()
        startMultitouch()
    }

    private func startMultitouch() {
        guard deviceList == nil else { return }
        guard let list = Multitouch.deviceList() else {
            touchDeviceMissing = true
            return
        }
        touchDeviceMissing = false
        deviceList = list
        for index in 0..<CFArrayGetCount(list) {
            guard let device = CFArrayGetValueAtIndex(list, index) else { continue }
            Multitouch.register(UnsafeMutableRawPointer(mutating: device), middleClickContactCallback)
            Multitouch.start(UnsafeMutableRawPointer(mutating: device))
        }
    }

    private func stopMultitouch() {
        guard let list = deviceList else { return }
        for index in 0..<CFArrayGetCount(list) {
            guard let device = CFArrayGetValueAtIndex(list, index) else { continue }
            Multitouch.stop(UnsafeMutableRawPointer(mutating: device))
            Multitouch.register(UnsafeMutableRawPointer(mutating: device), nil)
        }
        deviceList = nil
    }

    private func installObservers(for registration: PointerTapRunLoop.Registration) {
        guard observers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.didWakeNotification,
                                            object: nil,
                                            queue: .main) { [weak self, weak registration] _ in
            guard let self, let registration,
                  self.tapStateLock.withLock({ self.tap === registration }) else { return }
            self.restartMultitouch()
        })
        installHotplugObserver()
    }

    /// Rebuild on both arrivals and removals, so unplugging the last trackpad
    /// releases its contacts and shows the same warning as starting without one.
    /// If notification registration fails, the current trackpad still works.
    private func installHotplugObserver() {
        guard hotplugPort == nil else { return }
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        IONotificationPortSetDispatchQueue(port, DispatchQueue.main)
        let context = Unmanaged.passUnretained(self).toOpaque()
        var iterators: [io_iterator_t] = []
        for notification in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var iterator: io_iterator_t = 0
            let result = IOServiceAddMatchingNotification(
                port,
                notification,
                IOServiceMatching("AppleMultitouchDevice"),
                { context, iterator in
                    guard let context else { return }
                    let service = Unmanaged<MiddleClickService>.fromOpaque(context).takeUnretainedValue()
                    guard service.hotplugIterators.contains(iterator) else { return }
                    while case let entry = IOIteratorNext(iterator), entry != 0 {
                        IOObjectRelease(entry)
                    }
                    service.restartMultitouch()
                },
                context,
                &iterator
            )
            guard result == KERN_SUCCESS else {
                if iterator != 0 { IOObjectRelease(iterator) }
                for registered in iterators { IOObjectRelease(registered) }
                IONotificationPortDestroy(port)
                return
            }
            // Drain the existing devices or the notification never arms.
            while case let entry = IOIteratorNext(iterator), entry != 0 {
                IOObjectRelease(entry)
            }
            iterators.append(iterator)
        }
        hotplugPort = port
        hotplugIterators = iterators
    }

    private func removeObservers() {
        let center = NSWorkspace.shared.notificationCenter
        for observer in observers {
            center.removeObserver(observer)
        }
        observers = []
        for iterator in hotplugIterators { IOObjectRelease(iterator) }
        hotplugIterators.removeAll()
        if let hotplugPort {
            IONotificationPortDestroy(hotplugPort)
            self.hotplugPort = nil
        }
    }

    // MARK: - Contact frames (multitouch callback thread)

    fileprivate func contactFrame(fingerCount count: Int,
                                  touches: UnsafeMutableRawPointer?) {
        guard let registration = tapStateLock.withLock({ tap }) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        var firedFingers: Int?
        stateLock.lock()
        if count != fingerCount { fingerCountSince = now }
        fingerCount = count
        lastFrameUptime = now
        if tapFingers > 0 || radialMenuTapFingers > 0 {
            // Touch geometry is read only while a tap option is on: with them
            // off (the default) the per-frame cost stays what it always was.
            let geometry = Multitouch.touchGeometry(touches: touches, count: count)
            firedFingers = trackTapLocked(count: count, geometry: geometry, now: now)
        }
        let radialMenuFingers = radialMenuTapFingers
        let configuration = tapConfiguration
        stateLock.unlock()
        if let firedFingers {
            let isRadial = firedFingers == radialMenuFingers
            DispatchQueue.main.async { [weak self, weak registration] in
                guard let self, let registration,
                      SessionActivity.shared.isActive,
                      self.tapStateLock.withLock({ self.tap === registration && (isRadial || self.middleClickOn) }),
                      self.stateLock.withLock({ self.tapConfiguration == configuration }) else { return }
                if isRadial {
                    RadialMenuService.shared.toggleFromTrackpad()
                } else if AppFeature.middleClick.isAvailable,
                          UtilityPreferences.standard.bool(forKey: DefaultsKey.middleClickEnabled) {
                    self.postMiddleTap()
                }
            }
        }
    }

    /// The tap candidate's life, under `stateLock`: born when the chosen
    /// finger count lands, cancelled by extra fingers, movement (a swipe), a
    /// physical click or unreadable positions, judged when the pad empties.
    /// Returns the finger count of a finished touch that should fire.
    private func trackTapLocked(count: Int,
                                geometry: (center: (x: Float, y: Float), spread: Float)?,
                                now: TimeInterval) -> Int? {
        if count == 0 {
            defer { resetTapCandidateLocked() }
            guard let startedAt = tapStartUptime else { return nil }
            let secondsSinceLastKeyDown = CGEventSource.secondsSinceLastEventType(
                .combinedSessionState,
                eventType: .keyDown
            )
            let fires = MiddleClickSupport.tapShouldFire(duration: now - startedAt,
                                                         maxMovement: tapMaxMovement,
                                                         maxSpreadChange: tapMaxSpreadChange,
                                                         exceededFingerCount: tapExceededCount,
                                                         buttonPressedDuring: tapSawButton,
                                                         positionUnavailable: tapPositionUnavailable,
                                                         systemDragGestureEnabled: tapDragConflict,
                                                         tapFingers: tapCandidateFingers,
                                                         secondsSinceLastKeyDown: secondsSinceLastKeyDown)
            return fires ? tapCandidateFingers : nil
        }
        if count > max(tapFingers, radialMenuTapFingers) {
            tapExceededCount = true
            return nil
        }
        if count == tapFingers || count == radialMenuTapFingers {
            if tapStartUptime == nil || count > tapCandidateFingers {
                guard !tapExceededCount else { return nil }
                tapCandidateFingers = count
                tapStartUptime = now
                tapStartPosition = geometry?.center
                tapStartSpread = geometry?.spread
                tapMaxMovement = 0
                tapMaxSpreadChange = 0
                tapSawButton = false
                tapPositionUnavailable = geometry == nil
            } else if count < tapCandidateFingers {
                // A finger lifting from a larger tap leaves the candidate alone.
            } else if let start = tapStartPosition, let geometry {
                tapMaxMovement = max(tapMaxMovement,
                                     max(abs(geometry.center.x - start.x),
                                         abs(geometry.center.y - start.y)))
                if let startSpread = tapStartSpread {
                    tapMaxSpreadChange = max(tapMaxSpreadChange,
                                             abs(geometry.spread - startSpread))
                }
            } else if geometry == nil {
                tapPositionUnavailable = true
            }
        }
        // Counts between 1 and tapFingers - 1 are fingers landing or lifting
        // mid-touch; the candidate stays as it is until the pad empties.
        return nil
    }

    private func resetTapCandidateLocked() {
        tapCandidateFingers = 0
        tapStartUptime = nil
        tapStartPosition = nil
        tapStartSpread = nil
        tapMaxMovement = 0
        tapMaxSpreadChange = 0
        tapExceededCount = false
        tapSawButton = false
        tapPositionUnavailable = false
    }

    /// A judged tap becomes a full middle click at the current pointer. Runs
    /// on the main thread, away from the tap callback; also arms the bounce
    /// guard so a system-synthesized click right behind the tap is not
    /// transformed into a second one.
    private func postMiddleTap() {
        let position = CGEvent(source: nil)?.location ?? .zero
        // Nothing is synthesized over an app on the exception list.
        guard !MouseAppExceptions.shared.excludesPointerTarget(.middleClick, at: position) else { return }
        let source = CGEventSource(stateID: .hidSystemState)
        guard let down = CGEvent(mouseEventSource: source,
                                 mouseType: .otherMouseDown,
                                 mouseCursorPosition: position,
                                 mouseButton: .center),
              let up = CGEvent(mouseEventSource: source,
                               mouseType: .otherMouseUp,
                               mouseCursorPosition: position,
                               mouseButton: .center) else { return }
        down.setIntegerValueField(.mouseEventClickState, value: 1)
        up.setIntegerValueField(.mouseEventClickState, value: 1)
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        tapStateLock.withLock {
            lastTransformEnd = ProcessInfo.processInfo.systemUptime
        }
    }

    // MARK: - Event tap (pointer thread)

    private func handle(tap registration: PointerTapRunLoop.Registration,
                        type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            guard tapStateLock.withLock({ tap === registration }) else { return Unmanaged.passUnretained(event) }
            releaseHeldMiddleButton(for: registration)
            let enabled = AppFeature.middleClick.isAvailable
                && UtilityPreferences.standard.bool(forKey: DefaultsKey.middleClickEnabled)
                || stateLock.withLock { radialMenuTapFingers > 0 }
            let shouldRearm = SessionActivitySupport.tapShouldRun(
                featureWanted: enabled,
                accessibilityGranted: AXIsProcessTrusted(),
                sessionIsActive: SessionActivity.shared.isActive
            )
            if shouldRearm {
                tapStateLock.withLock {
                    if tap === registration { registration.reenable() }
                }
            } else {
                // The matching middle-up was sent above. Tear the disabled tap
                // down after its callback returns instead of resurrecting it.
                DispatchQueue.main.async { [weak self, weak registration] in
                    guard let self, let registration,
                          self.tapStateLock.withLock({ self.tap === registration }) else { return }
                    self.stop()
                    self.syncWithPreferences()
                }
            }
            return Unmanaged.passUnretained(event)
        }

        let now = ProcessInfo.processInfo.systemUptime
        switch type {
        case .leftMouseDown, .rightMouseDown:
            tapStateLock.lock()
            guard tap === registration else {
                tapStateLock.unlock()
                return Unmanaged.passUnretained(event)
            }
            stateLock.lock()
            if tapStartUptime != nil { tapSawButton = true }
            stateLock.unlock()
            if suppressedButtonSequence {
                tapStateLock.unlock()
                return nil
            }
            guard middleClickOn || middleButtonHeld else {
                tapStateLock.unlock()
                return Unmanaged.passUnretained(event)
            }
            var releaseLostHold = false
            if middleButtonHeld {
                // A lost release must not swallow the user's clicks forever.
                if now - middleButtonHeldSince > 10 {
                    releaseLostHold = true
                } else {
                    // Duplicate synthesized press while the middle button is
                    // already being relayed: drop its whole sequence without
                    // ending the real held click.
                    suppressedButtonSequence = true
                    tapStateLock.unlock()
                    return nil
                }
            }
            tapStateLock.unlock()
            // Deliver recovery before judging the next click. Posting happens
            // outside the tap state lock, and the bounce guard sees the end
            // of the recovered hold.
            if releaseLostHold { releaseHeldMiddleButton(for: registration) }
            // An app on the exception list keeps the plain native click, so a
            // three-finger click means to it what it always meant (issue #358).
            if MouseAppExceptions.shared.excludesPointerTarget(.middleClick, at: event.location) {
                return Unmanaged.passUnretained(event)
            }
            stateLock.lock()
            let count = fingerCount
            let age = now - lastFrameUptime
            let settledFor = now - fingerCountSince
            stateLock.unlock()
            let sinceLastTransformEnd = tapStateLock.withLock { lastTransformEnd }
            let action = MiddleClickSupport.actionForClick(
                fingerCount: count,
                frameAge: age,
                settledFor: settledFor,
                sinceLastTransformEnd: sinceLastTransformEnd.map { now - $0 },
                systemDragGestureEnabled: dragGestureEnabled(now: now)
            )
            return tapStateLock.withLock {
                guard tap === registration, middleClickOn else { return Unmanaged.passUnretained(event) }
                switch action {
                case .passThrough:
                    return Unmanaged.passUnretained(event)
                case .swallow:
                    suppressedButtonSequence = true
                    return nil
                case .transform:
                    let targetPID = event.getIntegerValueField(.eventTargetUnixProcessID)
                    middleButtonHeld = true
                    middleButtonHeldSince = now
                    middleButtonTargetPID = targetPID > 0 ? pid_t(targetPID) : nil
                    return Unmanaged.passUnretained(asMiddle(event, type: .otherMouseDown))
                }
            }
        case .leftMouseDragged, .rightMouseDragged:
            return tapStateLock.withLock {
                guard tap === registration else { return Unmanaged.passUnretained(event) }
                if suppressedButtonSequence { return nil }
                return middleButtonHeld
                    ? Unmanaged.passUnretained(asMiddle(event, type: .otherMouseDragged))
                    : Unmanaged.passUnretained(event)
            }
        case .leftMouseUp, .rightMouseUp:
            return tapStateLock.withLock {
                guard tap === registration else { return Unmanaged.passUnretained(event) }
                if suppressedButtonSequence {
                    suppressedButtonSequence = false
                    return nil
                }
                guard middleButtonHeld else { return Unmanaged.passUnretained(event) }
                middleButtonHeld = false
                middleButtonTargetPID = nil
                lastTransformEnd = now
                return Unmanaged.passUnretained(asMiddle(event, type: .otherMouseUp))
            }
        default:
            return Unmanaged.passUnretained(event)
        }
    }

    private func releaseHeldMiddleButton(for registration: PointerTapRunLoop.Registration) {
        let release: MiddleRelease? = tapStateLock.withLock {
            guard tap === registration else { return nil }
            return takeHeldMiddleButton()
        }
        if let release { deliver(release) }
    }

    /// Called with tapStateLock held, so recovery can claim a press only once.
    private func takeHeldMiddleButton() -> MiddleRelease? {
        suppressedButtonSequence = false
        guard middleButtonHeld else { return nil }
        middleButtonHeld = false
        let release = MiddleRelease(targetPID: middleButtonTargetPID)
        middleButtonTargetPID = nil
        lastTransformEnd = ProcessInfo.processInfo.systemUptime
        pendingReleases.append(release)
        return release
    }

    private func deliver(_ release: MiddleRelease) {
        release.post()
        tapStateLock.withLock { pendingReleases.removeAll { $0 === release } }
    }

    private func flushPendingReleases() {
        let releases = tapStateLock.withLock {
            let releases = pendingReleases
            pendingReleases.removeAll()
            return releases
        }
        releases.forEach { $0.post() }
        // WindowServer delivery is asynchronous. Keep the process alive
        // briefly during termination when a recovery up was owed.
        if !releases.isEmpty { Thread.sleep(forTimeInterval: 0.02) }
    }

    private final class MiddleRelease {
        let targetPID: pid_t?
        private let lock = NSLock()
        private var posted = false

        init(targetPID: pid_t?) {
            self.targetPID = targetPID
        }

        func post() {
            lock.withLock {
                guard !posted else { return }
                posted = true
                let position = CGEvent(source: nil)?.location ?? .zero
                let event = CGEvent(mouseEventSource: CGEventSource(stateID: .hidSystemState),
                                    mouseType: .otherMouseUp,
                                    mouseCursorPosition: position,
                                    mouseButton: .center)
                if let targetPID {
                    event?.postToPid(targetPID)
                } else {
                    event?.post(tap: .cghidEventTap)
                }
            }
        }
    }

    /// Rewrites the event in place: same position, timestamp and modifiers,
    /// but a middle-button event instead of its native button.
    private func asMiddle(_ event: CGEvent, type: CGEventType) -> CGEvent {
        event.type = type
        event.setIntegerValueField(.mouseEventButtonNumber, value: 2)
        return event
    }
}

// MARK: - MultitouchSupport bridge

/// The raw contact callback: (device, touches, count, timestamp, frame).
/// The finger count always feeds the press path; the touch records are read
/// (two floats per touch, range-checked) only while the opt-in tap mode is
/// on — see Multitouch.touchGeometry for the layout contract.
private func middleClickContactCallback(_ device: UnsafeMutableRawPointer?,
                                        _ touches: UnsafeMutableRawPointer?,
                                        _ count: Int32,
                                        _ timestamp: Double,
                                        _ frame: Int32) -> Int32 {
    MiddleClickService.shared.contactFrame(fingerCount: Int(count), touches: touches)
    return 0
}

/// dlopen/dlsym bridge to MultitouchSupport. Everything is optional: a macOS
/// build without the framework or its symbols makes `available` false and the
/// feature stays off instead of crashing.
private enum Multitouch {
    typealias ContactCallback = @convention(c) (
        UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int32, Double, Int32
    ) -> Int32
    private typealias CreateListFn = @convention(c) () -> Unmanaged<CFArray>?
    private typealias RegisterFn = @convention(c) (UnsafeMutableRawPointer, ContactCallback?) -> Void
    private typealias StartFn = @convention(c) (UnsafeMutableRawPointer, Int32) -> Void
    private typealias StopFn = @convention(c) (UnsafeMutableRawPointer) -> Void

    private static let handle: UnsafeMutableRawPointer? = dlopen(
        "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport",
        RTLD_NOW
    )

    private static let createListFn: CreateListFn? = symbol("MTDeviceCreateList")
    private static let registerFn: RegisterFn? = symbol("MTRegisterContactFrameCallback")
    private static let startFn: StartFn? = symbol("MTDeviceStart")
    private static let stopFn: StopFn? = symbol("MTDeviceStop")

    static var available: Bool {
        createListFn != nil && registerFn != nil && startFn != nil && stopFn != nil
    }

    static func deviceList() -> CFArray? {
        guard let createListFn else { return nil }
        let list = createListFn()?.takeRetainedValue()
        guard let list, CFArrayGetCount(list) > 0 else { return nil }
        return list
    }

    static func register(_ device: UnsafeMutableRawPointer, _ callback: ContactCallback?) {
        registerFn?(device, callback)
    }

    static func start(_ device: UnsafeMutableRawPointer) {
        startFn?(device, 0)
    }

    static func stop(_ device: UnsafeMutableRawPointer) {
        stopFn?(device)
    }

    /// The canonical touch record layout every multitouch utility relies on
    /// (96-byte stride; normalized position floats at offsets 32/36),
    /// unchanged for over a decade. Only those two floats are read, and any
    /// value outside the pad's normalized range means the layout moved: the
    /// frame reports no position and tap detection stands down for the touch
    /// instead of misfiring.
    private static let touchStride = 96
    private static let touchPositionXOffset = 32
    private static let touchPositionYOffset = 36

    /// Centroid plus spread (mean distance of the touches from the centroid):
    /// the spread is what separates a still tap from a pinch, whose centroid
    /// barely moves.
    static func touchGeometry(touches: UnsafeMutableRawPointer?,
                              count: Int) -> (center: (x: Float, y: Float), spread: Float)? {
        guard let touches, count > 0 else { return nil }
        var sumX: Float = 0
        var sumY: Float = 0
        for index in 0..<count {
            let base = touches.advanced(by: index * touchStride)
            let x = base.loadUnaligned(fromByteOffset: touchPositionXOffset, as: Float.self)
            let y = base.loadUnaligned(fromByteOffset: touchPositionYOffset, as: Float.self)
            guard x.isFinite, y.isFinite,
                  x >= -0.2, x <= 1.2, y >= -0.2, y <= 1.2 else { return nil }
            sumX += x
            sumY += y
        }
        let centerX = sumX / Float(count)
        let centerY = sumY / Float(count)
        var spread: Float = 0
        for index in 0..<count {
            let base = touches.advanced(by: index * touchStride)
            let x = base.loadUnaligned(fromByteOffset: touchPositionXOffset, as: Float.self)
            let y = base.loadUnaligned(fromByteOffset: touchPositionYOffset, as: Float.self)
            let dx = x - centerX
            let dy = y - centerY
            spread += (dx * dx + dy * dy).squareRoot()
        }
        spread /= Float(count)
        return ((centerX, centerY), spread)
    }

    private static func symbol<T>(_ name: String) -> T? {
        guard let handle, let raw = dlsym(handle, name) else { return nil }
        return unsafeBitCast(raw, to: T.self)
    }
}
