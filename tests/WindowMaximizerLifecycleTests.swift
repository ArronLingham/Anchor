import AppKit
import ApplicationServices
import Foundation
import CoreGraphics

func AXIsProcessTrusted() -> Bool { true }

final class SessionActivity {
  static let shared = SessionActivity()
  var isActive = true
  private var handlers: [UUID: (Bool) -> Void] = [:]
  var handlerCount: Int { handlers.count }
  func onChange(_ action: @escaping (Bool) -> Void) -> UUID {
    let id = UUID()
    handlers[id] = action
    return id
  }
  func removeChangeHandler(_ id: UUID) { handlers.removeValue(forKey: id) }
  func update(isActive: Bool) {
    self.isActive = isActive
    for id in Array(handlers.keys) { handlers[id]?(isActive) }
  }
}
final class UtilityWorkspace {
  static let shared = UtilityWorkspace()
  func prepareOwnership() {}
}
enum AppFeature {
  case windowMaximizer
  static var available = false
  var isAvailable: Bool { Self.available }
}
enum UtilityPreferences {
  static let standard = UtilityPreferencesFixture()
}
final class UtilityPreferencesFixture {
  func bool(forKey: String) -> Bool { true }
  func stringArray(forKey: String) -> [String]? { nil }
}
enum DefaultsKey {
  static let windowMaximizeEnabled = "enabled"
  static let windowMaximizeExcludedApps = "excluded"
}
enum Defaults { static func sanitizedBundleIdentifierList(_ list: [String]) -> [String] { list } }
final class EnhancedUserInterfaceSuspension {
  static var suspended = 0
  static func suspend(forAppOf: AXUIElement) -> EnhancedUserInterfaceSuspension? {
    suspended += 1
    return Self()
  }
  func resume() { Self.suspended -= 1 }
}
enum WindowServerTrafficLightHitTest {
  enum Button { case zoom }
  struct Candidate { let pid: pid_t }
  static func candidate(at: CGPoint, button: Button) -> Candidate? { nil }
}
enum AXWindowResolver { static func windowID(for: AXUIElement) -> CGWindowID? { nil } }
@main struct MaximizerTests {
  static func main() {
    let manager = WindowMaximizer.shared
    let session = SessionActivity.shared
    precondition(session.handlerCount == 0)
    manager.fixtureBegin()
    manager.fixtureAdvance(0.05)
    let deadline = Date().addingTimeInterval(1)
    while Date() < deadline && manager.fixtureRect.width == 200 { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    let intermediate = manager.fixtureRect
    precondition(intermediate.width > 200 && intermediate.width < 800)
    manager.stop()
    precondition(!manager.isRunning)
    precondition(manager.fixtureOriginals == 1)
    precondition(EnhancedUserInterfaceSuspension.suspended == 1)
    precondition(session.handlerCount == 1)
    manager.fixtureAdvance(0.3)
    let end = Date().addingTimeInterval(1)
    while Date() < end && manager.fixtureTimers > 0 { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    precondition(manager.fixtureRect.width == 800 && manager.fixtureRect.height == 600)
    precondition(EnhancedUserInterfaceSuspension.suspended == 0)
    precondition(manager.fixtureTimers == 0)
    precondition(manager.fixtureOriginals == 0)
    precondition(session.handlerCount == 0)
    manager.fixtureBegin()
    manager.stop(finishAcceptedChanges: false)
    precondition(manager.fixtureTimers == 0)
    precondition(manager.fixtureOriginals == 0)
    precondition(EnhancedUserInterfaceSuspension.suspended == 0)

    manager.fixtureAcceptMouseDown()
    manager.syncWithPreferences()
    precondition(!manager.isRunning && manager.fixtureDrainingClick)
    precondition(session.handlerCount == 1)
    precondition(manager.fixtureTapID != nil)
    precondition(!manager.fixtureDeliverMouseEvent(.leftMouseDown))
    precondition(manager.fixtureDeliverMouseEvent(.leftMouseUp))
    precondition(!manager.fixtureDrainingClick && manager.fixtureTimers == 0)
    precondition(session.handlerCount == 0)
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    precondition(manager.fixtureTapID == nil)

    manager.fixtureAcceptMouseDown()
    manager.syncWithPreferences()
    let resumed = manager.fixtureTapID
    manager.fixtureResume()
    precondition(manager.isRunning && manager.fixtureDrainingClick)
    precondition(manager.fixtureDeliverMouseEvent(.leftMouseUp))
    precondition(manager.isRunning && manager.fixtureTapID == resumed && !manager.fixtureDrainingClick)
    manager.stop()

    manager.fixtureAcceptMouseDown()
    manager.syncWithPreferences()
    precondition(manager.fixtureDeliverMouseEvent(.leftMouseUp))
    manager.stop()
    manager.fixtureAcceptMouseDown()
    manager.syncWithPreferences()
    let replacement = manager.fixtureTapID
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    precondition(manager.fixtureTapID == replacement && manager.fixtureDrainingClick)
    session.update(isActive: false)
    precondition(manager.fixtureTapID == nil && !manager.fixtureDrainingClick)
    precondition(session.handlerCount == 0)
    session.update(isActive: true)

    manager.fixtureAcceptMouseDown()
    manager.syncWithPreferences()
    RunLoop.main.run(until: Date().addingTimeInterval(0.55))
    precondition(manager.fixtureDrainingClick)
    manager.fixtureHoldButton(false)
    RunLoop.main.run(until: Date().addingTimeInterval(0.6))
    precondition(manager.fixtureTapID == nil && !manager.fixtureDrainingClick)
    precondition(session.handlerCount == 0)

    AppFeature.available = true
    manager.syncWithPreferences()
    precondition(manager.isRunning && session.handlerCount == 1)
    session.update(isActive: false)
    precondition(!manager.isRunning && session.handlerCount == 1)
    session.update(isActive: true)
    precondition(manager.isRunning && session.handlerCount == 1)
    AppFeature.available = false
    manager.syncWithPreferences()
    precondition(!manager.isRunning && session.handlerCount == 0)
    print("Window Maximizer animation, held release, replacement, missing release and scoped session observation checks passed")
  }
}
