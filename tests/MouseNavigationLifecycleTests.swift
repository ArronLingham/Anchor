// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import CoreGraphics

enum MouseNavigationFixture {
    static let notifications = NotificationCenter()
    static var trusted = true
    static var held: Set<UInt32> = []
    static var lookupCount = 0
    static var webHandler = "fixture.first"
    static var frontmost: String? = "fixture.target"
    static var foregroundPID: pid_t? = nil
    static var rearmCount = 0
    static var actions: [MouseNavigationDirection] = []
    static var workers: [() -> Void] = []
    static func queue(_ worker: @escaping () -> Void) { workers.append(worker) }
}

final class UtilityWorkspace {
    static let shared = UtilityWorkspace()
    func prepareOwnership() {}
}

enum AppFeature { case mouseNavigation; var isAvailable: Bool { true } }
enum DefaultsKey { static let mouseNavigationEnabled = "enabled" }
enum UtilityPreferences { static let standard = UserDefaults(suiteName: UUID().uuidString)! }

enum RadialMenuSupport {
    static var claimed: Int64?
    static func claimsMouseButton(_ button: Int64) -> Bool { button == claimed }
}

enum MouseButtonShortcutSupport { static func claimsButton(_ button: Int64) -> Bool { false } }
enum MouseButtonShortcutService { static var isCaptureActive = false }
final class MouseAppExceptions {
    static let shared = MouseAppExceptions()
    enum Action { case navigation }
    func excludesActionTarget(_ action: Action, at location: CGPoint) -> Bool { false }
}

enum SettingsWindow {
    static func navigationItem(for direction: MouseNavigationDirection, in menu: NSMenu) -> NSMenuItem? { nil }
}

@main
struct MouseNavigationLifecycleTests {
    static func main() {
        let service = MouseNavigationService.shared
        let fixture = MouseNavigationFixture.self
        let workspace = fixture.notifications
        func request(_ enabled: Bool) {
            UtilityPreferences.standard.set(enabled, forKey: DefaultsKey.mouseNavigationEnabled)
            service.syncWithPreferences()
        }
        func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        func queueRefresh() {
            workspace.post(name: NSWorkspace.didMountNotification, object: nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.40))
        }

        NSApplication.shared.mainMenu = NSMenu()
        request(false)
        assert(!service.fixtureObservesSession && !service.fixtureHasObservers)
        workspace.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        request(true)
        assert(service.fixtureObservesSession && !service.isRunning)
        workspace.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        assert(service.isRunning && service.fixtureHasObservers)
        assert(NSApp.mainMenu?.items.count == 1, "Startup inserted a keyboard-layout probe")
        let first = service.fixtureDelivery()
        assert(first(.otherMouseDown, 3))
        assert(first(.otherMouseDown, 4))
        request(false)
        assert(NSApp.mainMenu?.items.isEmpty == true, "Disable immediately retired the keyboard-layout probe")
        assert(service.fixtureDraining && service.fixtureObservesSession && !service.fixtureHasObservers)
        assert(first(.otherMouseDragged, 3) && first(.otherMouseUp, 3))
        fixture.held = [4]
        service.fixtureDrainTick()
        service.fixtureDrainTick()
        assert(service.fixtureDraining)
        fixture.held = []
        service.fixtureDrainTick()
        assert(service.fixtureDraining, "One physical sample cannot retire a drain")
        fixture.held = [4]
        service.fixtureDrainTick()
        fixture.held = []
        service.fixtureDrainTick()
        assert(service.fixtureDraining, "A held sample resets release confirmation")
        service.fixtureDrainTick()
        settle()
        assert(!service.fixtureObservesSession && !service.fixtureDraining && fixture.actions.isEmpty)

        request(true)
        queueRefresh()
        assert(fixture.workers.count == 1)
        let beforeRetirement = fixture.lookupCount
        let second = service.fixtureDelivery()
        fixture.held = [3]
        assert(second(.otherMouseDown, 3))
        request(false)
        fixture.workers.removeFirst()()
        assert(fixture.lookupCount == beforeRetirement, "A queued retired lookup did no resolver work")
        queueRefresh()
        assert(fixture.workers.isEmpty, "Drain observes no workspace changes")
        request(true)
        assert(!service.isRunning && second(.otherMouseUp, 3))
        fixture.held = []
        service.suspend()
        request(true)
        let beforeStaleTimeout = fixture.rearmCount
        _ = second(.tapDisabledByTimeout, 0)
        settle()
        assert(service.isRunning && fixture.rearmCount == beforeStaleTimeout, "Old callback and release cannot disturb a replacement")
        let third = service.fixtureDelivery()
        assert(!third(.otherMouseDown, 2), "Unrelated buttons pass through")
        RadialMenuSupport.claimed = 3
        assert(!third(.otherMouseDown, 3) && !third(.otherMouseUp, 3))
        assert(third(.otherMouseDown, 4) && third(.otherMouseUp, 4))
        settle()
        assert(fixture.actions == [.forward], "Sibling ownership leaves the other side button usable")
        RadialMenuSupport.claimed = nil

        UtilityPreferences.standard.set(false, forKey: DefaultsKey.mouseNavigationEnabled)
        assert(!third(.otherMouseDown, 3) && !third(.otherMouseUp, 3),
               "A new press passes through before deferred preference reconciliation")
        queueRefresh()
        assert(fixture.workers.isEmpty, "An observer queued before reconciliation cannot start new work")
        request(true)

        queueRefresh()
        fixture.webHandler = "fixture.stale"
        fixture.workers.removeFirst()()
        request(false)
        fixture.webHandler = "fixture.current"
        request(true)
        settle()
        assert(service.fixtureHandlers == ["fixture.current"], "Retired refresh cannot publish to a replacement")
        let fourth = service.fixtureDelivery()
        assert(fourth(.otherMouseDown, 3))
        request(false)
        assert(!fourth(.otherMouseDown, 3) && !fourth(.otherMouseUp, 3), "A new press after a missed Up passes through")
        settle()
        assert(!service.fixtureDraining && !service.fixtureObservesSession)

        request(true)
        let fifth = service.fixtureDelivery()
        assert(fifth(.otherMouseDown, 3))
        request(false)
        workspace.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        assert(!service.fixtureDraining && !service.fixtureObservesSession && !fifth(.otherMouseUp, 3))
        workspace.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)

        request(true)
        let retired = service.fixtureDelivery()
        fixture.trusted = false
        _ = retired(.tapDisabledByUserInput, 0)
        service.suspend()
        fixture.trusted = true
        request(true)
        settle()
        assert(service.isRunning, "Deferred timeout cleanup cannot retire a newer tap")

        let sixth = service.fixtureDelivery()
        assert(sixth(.otherMouseDown, 3))
        request(false)
        fixture.trusted = false
        service.syncWithPreferences()
        assert(!service.fixtureDraining && !service.fixtureObservesSession && !sixth(.otherMouseUp, 3))
        print("Mouse Navigation lifecycle checks passed")
    }
}
