// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Combine
import CoreGraphics
import UniformTypeIdentifiers

/// Turns the standard Back and Forward side buttons into the matching app
/// commands. File managers and browsers expose those commands as Command-[ and
/// Command-], or wherever the current keyboard puts them (see
/// `MouseNavigationKeys`); other apps keep working when they provide the same
/// menu command.
/// Apps that handle the side buttons themselves (some browsers, virtual
/// machines, remote screens) receive the untouched events instead. The tap
/// can briefly outlive the feature to finish a consumed press. Requires
/// Accessibility for the modifying event tap and menu action.
final class MouseNavigationService: ObservableObject {
    static let shared = MouseNavigationService()

    @Published private(set) var isRunning = false

    private final class TapRegistration {
        weak var service: MouseNavigationService?

        init(service: MouseNavigationService) { self.service = service }
    }

    private final class WebHandlerRefresh {
        private let lock = NSLock()
        private var cancelled = false

        var isCurrent: Bool { lock.withLock { !cancelled } }

        func cancel() { lock.withLock { cancelled = true } }
    }

    private var tap: CFMachPort?
    private var registration: TapRegistration?
    private var sessionObserver: UUID?
    private var drainTimer: Timer?
    private var releasedButtons: Set<Int64> = []
    private var runLoopSource: CFRunLoopSource?
    /// Buttons whose Down was replaced with navigation. Keep the tap alive
    /// after disable until their Up arrives, so an unmatched release cannot
    /// leak to the app underneath.
    private var consumedButtons: Set<Int64> = []
    private var isDraining = false
    /// Revokes accessibility work queued by an earlier tap lifetime.
    private var actionGeneration: UInt = 0
    /// These observers follow active routing and are removed during drain.
    private var keyboardObserver: NSObjectProtocol?
    /// Registered web handlers that should keep their native side-button events.
    /// Resolved outside the tap callback so its hot path only reads memory.
    private var webURLHandlers: Set<String> = []
    private var webHandlerObservers: [NSObjectProtocol] = []
    private var webHandlerRefreshWork: DispatchWorkItem?
    private var webHandlerRefresh: WebHandlerRefresh?

    private init() {}

    private var isRequested: Bool {
        AppFeature.mouseNavigation.isAvailable
            && UtilityPreferences.standard.bool(forKey: DefaultsKey.mouseNavigationEnabled)
    }

    private var canHandleInput: Bool {
        SessionActivity.shared.isActive && AXIsProcessTrusted()
    }

    func syncWithPreferences() {
        UtilityWorkspace.shared.prepareOwnership()
        let requested = isRequested
        if requested || registration != nil {
            if !canHandleInput {
                tearDownTap()
            } else if requested {
                start()
            } else {
                stop()
            }
        }
        observeSession(whileRequested: requested || isDraining)
    }

    func suspend() {
        tearDownTap()
        observeSession(whileRequested: false)
    }

    private func observeSession(whileRequested requested: Bool) {
        if requested {
            guard sessionObserver == nil else { return }
            sessionObserver = SessionActivity.shared.onChange { [weak self] _ in
                self?.syncWithPreferences()
            }
        } else if let sessionObserver {
            SessionActivity.shared.removeChangeHandler(sessionObserver)
            self.sessionObserver = nil
        }
    }

    private func start() {
        guard !isDraining, tap == nil else { return }
        let registration = TapRegistration(service: self)
        let mask = CGEventMask(1 << CGEventType.otherMouseDown.rawValue)
            | CGEventMask(1 << CGEventType.otherMouseUp.rawValue)
            | CGEventMask(1 << CGEventType.otherMouseDragged.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let registration = Unmanaged<TapRegistration>.fromOpaque(userInfo).takeUnretainedValue()
                guard let service = registration.service else { return Unmanaged.passUnretained(event) }
                return service.handle(type: type, event: event, registration: registration)
            },
            userInfo: Unmanaged.passUnretained(registration).toOpaque()
        ) else {
            webURLHandlers.removeAll()
            isRunning = false
            return
        }

        self.registration = registration
        self.tap = tap
        webURLHandlers = Self.registeredWebURLHandlers() ?? []
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        observeWebHandlerChanges(for: registration)
        // Which keys carry Back and Forward depends on the keyboard in use.
        // The Go menu answers on every click; without it the answer is asked
        // for now and again on every keyboard change.
        MouseNavigationKeys.refresh()
        keyboardObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil,
            queue: .main
        ) { [weak self, weak registration] _ in
            guard let self, let registration, self.isRouting(registration) else { return }
            MouseNavigationKeys.refresh()
        }
        isRunning = true
    }

    private func stop() {
        guard let registration else { return }
        guard !isDraining else { return }
        guard !consumedButtons.isEmpty else {
            tearDownTap()
            return
        }
        isDraining = true
        retireRouting()
        armDrainWatchdog(for: registration)
        isRunning = false
    }

    private func tearDownTap() {
        // Keep the callback context alive through port invalidation.
        guard let retiredRegistration = registration else { return }
        registration = nil
        retiredRegistration.service = nil
        drainTimer?.invalidate()
        drainTimer = nil
        releasedButtons.removeAll()
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        if let tap { CFMachPortInvalidate(tap) }
        withExtendedLifetime(retiredRegistration) {}
        retireRouting()
        tap = nil
        runLoopSource = nil
        consumedButtons.removeAll()
        isDraining = false
        isRunning = false
    }

    private func retireRouting() {
        actionGeneration &+= 1
        if let keyboardObserver {
            DistributedNotificationCenter.default().removeObserver(keyboardObserver)
        }
        keyboardObserver = nil
        webHandlerRefresh?.cancel()
        webHandlerRefresh = nil
        webHandlerRefreshWork?.cancel()
        webHandlerRefreshWork = nil
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for observer in webHandlerObservers { workspaceCenter.removeObserver(observer) }
        webHandlerObservers.removeAll()
        MouseNavigationKeys.reset()
        webURLHandlers.removeAll()
    }

    private func isRouting(_ registration: TapRegistration) -> Bool {
        self.registration === registration && !isDraining && isRequested && canHandleInput
    }

    private func armDrainWatchdog(for registration: TapRegistration) {
        let timer = Timer(timeInterval: 0.15, repeats: true) { [weak self, weak registration] _ in
            guard let self, let registration else { return }
            self.reconcileDrain(for: registration)
        }
        timer.tolerance = 0.03
        drainTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func reconcileDrain(for registration: TapRegistration) {
        guard self.registration === registration, isDraining else { return }
        guard canHandleInput else {
            tearDownTap()
            syncWithPreferences()
            return
        }
        // Two consecutive released HID samples let queued events reach the tap
        // before declaring an Up missing. A held side button keeps its debt.
        let released = consumedButtons.filter { number in
            guard let button = CGMouseButton(rawValue: UInt32(number)) else { return false }
            return !CGEventSource.buttonState(.hidSystemState, button: button)
        }
        consumedButtons.subtract(releasedButtons.intersection(released))
        releasedButtons = released.intersection(consumedButtons)
        finishDrain(for: registration)
    }

    private func finishDrain(for registration: TapRegistration) {
        guard self.registration === registration, isDraining, consumedButtons.isEmpty else { return }
        tearDownTap()
        syncWithPreferences()
    }

    private func observeWebHandlerChanges(for registration: TapRegistration) {
        let center = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didMountNotification,
            NSWorkspace.didUnmountNotification,
        ]
        webHandlerObservers = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self, weak registration] notification in
                guard let self, let registration, self.isRouting(registration) else { return }
                let activatedPID = (notification.userInfo?[NSWorkspace.applicationUserInfoKey]
                    as? NSRunningApplication)?.processIdentifier
                guard MouseNavigationSupport.shouldRefreshWebHandlers(
                    isApplicationActivation: notification.name
                        == NSWorkspace.didActivateApplicationNotification,
                    activatedPID: activatedPID,
                    ownPID: ProcessInfo.processInfo.processIdentifier
                ) else { return }
                self.scheduleWebHandlerRefresh(for: registration)
            }
        }
    }

    private func scheduleWebHandlerRefresh(for registration: TapRegistration) {
        webHandlerRefresh?.cancel()
        webHandlerRefreshWork?.cancel()
        let refresh = WebHandlerRefresh()
        webHandlerRefresh = refresh
        let work = DispatchWorkItem { [weak self, weak registration] in
            guard let self, let registration, self.isRouting(registration),
                  self.webHandlerRefresh === refresh else { return }
            self.webHandlerRefreshWork = nil
            DispatchQueue.global(qos: .utility).async { [weak self, weak registration] in
                guard let handlers = MouseNavigationService.registeredWebURLHandlers(whileCurrent: {
                    refresh.isCurrent
                }) else { return }
                DispatchQueue.main.async { [weak self, weak registration] in
                    guard let self, let registration, self.isRouting(registration),
                          self.webHandlerRefresh === refresh else { return }
                    self.webHandlerRefresh = nil
                    self.webURLHandlers = handlers
                }
            }
        }
        webHandlerRefreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func handle(type: CGEventType, event: CGEvent, registration: TapRegistration) -> Unmanaged<CGEvent>? {
        guard self.registration === registration else { return Unmanaged.passUnretained(event) }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            actionGeneration &+= 1
            let requested = isRequested
            if canHandleInput, requested || !consumedButtons.isEmpty, let tap {
                if !requested { stop() }
                if self.registration === registration { CGEvent.tapEnable(tap: tap, enable: true) }
            } else {
                // Invalidating the port from its own callback stack is unsafe.
                DispatchQueue.main.async { [weak self, weak registration] in
                    guard let self, let registration, self.registration === registration else { return }
                    self.tearDownTap()
                    self.syncWithPreferences()
                }
            }
            return Unmanaged.passUnretained(event)
        }
        let buttonNumber = event.getIntegerValueField(.mouseEventButtonNumber)
        guard type == .otherMouseDown || type == .otherMouseUp || type == .otherMouseDragged,
              let direction = MouseNavigationSupport.direction(forButtonNumber: buttonNumber) else {
            return Unmanaged.passUnretained(event)
        }

        if type == .otherMouseDown && !isRouting(registration) {
            // A fresh Down proves an earlier Up was missed. Give the new
            // press and all of its follow-up events to downstream owners.
            if consumedButtons.remove(buttonNumber) != nil {
                releasedButtons.remove(buttonNumber)
                if isDraining { scheduleDrainCompletion(for: registration) }
            }
            return Unmanaged.passUnretained(event)
        }

        // A side button claimed as the radial menu's summoner, or carrying a
        // mouse button shortcut, belongs to that feature. This tap runs at
        // the HID level, before those session taps, so the whole gesture
        // passes through untouched for the owner to take downstream; the
        // other side button keeps navigating. While the shortcut capture row
        // is listening, every press belongs to it, including a button with no
        // mapping yet, or the capture could never see the button it is asked
        // to watch for. Record the decision on Down so the rest of that
        // gesture follows it even if another feature's preferences change.
        if type == .otherMouseDown && (RadialMenuSupport.claimsMouseButton(buttonNumber)
            || MouseButtonShortcutSupport.claimsButton(buttonNumber)
            || MouseButtonShortcutService.isCaptureActive) {
            return Unmanaged.passUnretained(event)
        }

        if type == .otherMouseDown {
            // Apps that consume the side buttons themselves keep the raw
            // event; replacing it would drop navigation the user already had,
            // and none of them has a menu command the AX path could press.
            // The same goes for an app the user put on the exception list.
            // Checked only on Down (never per Drag), and both answers come
            // from cached state, so the tap callback stays cheap.
            // Our Settings window handles raw side buttons without Accessibility.
            // Do not replace them with an AX command (or swallow them) here.
            if NSWorkspace.shared.frontmostApplication?.processIdentifier
                == ProcessInfo.processInfo.processIdentifier
                || MouseNavigationSupport.shouldPassThrough(
                bundleIdentifier: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
                webURLHandlers: webURLHandlers)
                || MouseAppExceptions.shared.excludesActionTarget(.navigation, at: event.location) {
                return Unmanaged.passUnretained(event)
            }
            consumedButtons.insert(buttonNumber)
            // Leave the event-tap callback immediately; AX menu traversal can
            // take a few milliseconds and must never let the tap time out.
            let generation = actionGeneration
            DispatchQueue.main.async { [weak self, weak registration] in
                guard let self, let registration, self.isRouting(registration),
                      self.actionGeneration == generation else { return }
                self.perform(direction)
            }
            return nil
        }

        if consumedButtons.contains(buttonNumber) {
            if type == .otherMouseUp {
                consumedButtons.remove(buttonNumber)
                releasedButtons.remove(buttonNumber)
                if isDraining { scheduleDrainCompletion(for: registration) }
            }
            return nil
        }
        return Unmanaged.passUnretained(event)
    }

    private func scheduleDrainCompletion(for registration: TapRegistration) {
        guard consumedButtons.isEmpty else { return }
        DispatchQueue.main.async { [weak self, weak registration] in
            guard let registration else { return }
            self?.finishDrain(for: registration)
        }
    }

    private static func registeredWebURLHandlers(whileCurrent isCurrent: () -> Bool = { true }) -> Set<String>? {
        guard isCurrent(), let url = URL(string: "https://example.invalid") else { return nil }
        let urlHandlers = Set(NSWorkspace.shared.urlsForApplications(toOpen: url).compactMap {
            Bundle(url: $0)?.bundleIdentifier
        })
        guard isCurrent() else { return nil }
        let documentHandlers = Set(NSWorkspace.shared.urlsForApplications(toOpen: UTType.html).compactMap {
            Bundle(url: $0)?.bundleIdentifier
        })
        return MouseNavigationSupport.nativeWebHandlers(
            urlHandlers: urlHandlers, documentHandlers: documentHandlers)
    }

    private enum MenuPressOutcome {
        case pressed
        case pressFailed
        case noNavigationCommand
    }

    private func perform(_ direction: MouseNavigationDirection) {
        for shortcut in MouseNavigationKeys.candidates(for: direction) {
            switch pressMenuItem(shortcut: shortcut) {
            case .pressed:
                return
            case .pressFailed:
                postCommand(shortcut)
                return
            case .noNavigationCommand:
                continue
            }
        }
        // No verified Back or Forward in this app. Posting the shortcut
        // blindly is not an option: the same keys deeper in other menus are
        // editing commands (shift code left, rearrange layers) and a stray
        // side click must never touch the document.
    }

    /// Prefer the app's actual enabled menu item. This preserves app-specific
    /// behavior, and the shortcut looked for is the one this keyboard carries.
    /// The synthetic shortcut below is only a fallback when the found item
    /// refuses AXPress.
    private func pressMenuItem(shortcut: MouseNavigationKeys.Shortcut) -> MenuPressOutcome {
        guard let app = NSWorkspace.shared.frontmostApplication else { return .noNavigationCommand }
        let application = AXUIElementCreateApplication(app.processIdentifier)
        // A busy target must not hold Vorssaint's main thread for AX's
        // multi-second default timeout. Child menu elements get the same
        // bound as they are traversed below.
        AXUIElementSetMessagingTimeout(application, 0.35)
        guard let menuBar: AXUIElement = attribute(kAXMenuBarAttribute, from: application) else {
            return .noNavigationCommand
        }
        var visited = 0
        guard let item = findMenuItem(in: menuBar,
                                      shortcut: shortcut,
                                      depth: 0,
                                      visited: &visited) else { return .noNavigationCommand }
        return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
            ? .pressed : .pressFailed
    }

    private func findMenuItem(in element: AXUIElement,
                              shortcut: MouseNavigationKeys.Shortcut,
                              depth: Int,
                              visited: inout Int) -> AXUIElement? {
        // Depth 3 is a direct item of a top level menu (bar, bar item, menu,
        // item). Back and Forward always live there (Go, History); the same
        // key equivalents inside submenus belong to editing commands and are
        // deliberately out of reach. This also keeps the traversal short.
        guard depth <= 3, visited < 600 else { return nil }
        visited += 1
        AXUIElementSetMessagingTimeout(element, 0.35)

        let command: String? = attribute(kAXMenuItemCmdCharAttribute, from: element)
        let modifiers: NSNumber? = attribute(kAXMenuItemCmdModifiersAttribute, from: element)
        let enabled: NSNumber? = attribute(kAXEnabledAttribute, from: element)
        if MouseNavigationSupport.matchesCommand(menuCharacter: command,
                                                 menuModifiers: modifiers?.uint32Value,
                                                 character: shortcut.character,
                                                 modifiers: shortcut.menuModifiers),
           enabled?.boolValue != false {
            return element
        }

        // Items at the depth cap cannot host a match below them; skipping
        // the children copy saves one AX round trip per menu item.
        guard depth < 3 else { return nil }
        let children: [AXUIElement] = attribute(kAXChildrenAttribute, from: element) ?? []
        for child in children {
            if let match = findMenuItem(in: child,
                                        shortcut: shortcut,
                                        depth: depth + 1,
                                        visited: &visited) {
                return match
            }
        }
        return nil
    }

    private func attribute<T>(_ name: String, from element: AXUIElement) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else {
            return nil
        }
        return value as? T
    }

    private func postCommand(_ shortcut: MouseNavigationKeys.Shortcut) {
        // The key that carries the command is the one this keyboard would use,
        // which is not the bracket key on keyboards that cannot type brackets
        // without Option.
        guard let stroke = MouseNavigationKeys.keyStroke(for: shortcut.character) else { return }
        let source = CGEventSource(stateID: .hidSystemState)
        guard let down = CGEvent(keyboardEventSource: source,
                                 virtualKey: stroke.keyCode,
                                 keyDown: true),
              let up = CGEvent(keyboardEventSource: source,
                               virtualKey: stroke.keyCode,
                               keyDown: false) else { return }
        // No keyboardSetUnicodeString: a forced character string on a
        // shortcut event breaks menu key equivalent dispatch in the target
        // app, so the command would arrive and still do nothing. The virtual
        // key plus the modifier flags are all a shortcut needs.
        let flags: CGEventFlags = stroke.needsShift ? [.maskCommand, .maskShift] : .maskCommand
        down.flags = flags
        up.flags = flags
        down.post(tap: .cgSessionEventTap)
        up.post(tap: .cgSessionEventTap)
    }
}
