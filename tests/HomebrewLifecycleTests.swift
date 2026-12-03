import Foundation

enum AppFeature: Hashable {
  case homebrew, appUpdates, uninstaller
  static var enabled: Set<Self> = [.homebrew]
  var isAvailable: Bool { Self.enabled.contains(self) }
}
final class FeatureRuntime {
  static let shared = FeatureRuntime()
  var canStartProtectedOperation = true
}
enum AppleScriptRunner {
  static func run(_ source: String) -> (ok: Bool, output: String) {
    fatalError("Unexpected automation")
  }
}

@main struct HomebrewLifecycleTests {
  @MainActor static func main() async throws {
    var checks = 0
    func check(_ value: @autoclosure () -> Bool, _ message: String) {
      checks += 1
      precondition(value(), message)
    }
    func settle() async { try? await Task.sleep(nanoseconds: 100_000_000) }
    let manager = HomebrewManager.shared
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let cache = HomebrewEnvironment.Cache()
    let queuedProbe = BoundedProcessCancellation()
    queuedProbe.cancel()
    check(cache.resolve(cancellation: queuedProbe) { fatalError("Cancelled work launched a shell") } == nil,
          "cancelled cold request skips shell setup")
    let probe = root.appendingPathComponent("login-shell")
    let probeStarted = root.appendingPathComponent("probe-started")
    let fallbackStarted = root.appendingPathComponent("fallback-started")
    let descendantSurvived = root.appendingPathComponent("descendant-survived")
    let probeBody = """
      #!/bin/sh
      if [ "$2" != "-i" ]; then
        /usr/bin/touch '\(fallbackStarted.path)'
        exit 1
      fi
      (trap '' TERM; /bin/sleep 1.5; /usr/bin/touch '\(descendantSurvived.path)') &
      /usr/bin/touch '\(probeStarted.path)'
      while :; do /bin/sleep 0.05; done
      """
    try probeBody.write(to: probe, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: probe.path)
    let activeProbe = BoundedProcessCancellation()
    let retired = Task.detached {
      cache.resolve(cancellation: activeProbe) {
        HomebrewEnvironment.loginShellExports(shellPath: probe.path, timeout: 3, cancellation: activeProbe)
      }
    }
    for _ in 0..<30 {
      if FileManager.default.fileExists(atPath: probeStarted.path) { break }
      await settle()
    }
    check(FileManager.default.fileExists(atPath: probeStarted.path), "active login shell started")
    let cancelledAt = Date()
    activeProbe.cancel()
    let survivingOwner = Task.detached {
      cache.resolve(cancellation: nil) { ["HOMEBREW_FIXTURE": "available"] }
    }
    let retiredResult = await retired.value
    let survivingResult = await survivingOwner.value
    check(retiredResult == nil && Date().timeIntervalSince(cancelledAt) < 2,
          "cancellation retires the running login shell before its timeout")
    check(!FileManager.default.fileExists(atPath: fallbackStarted.path),
          "cancelled login shell cannot launch its fallback")
    check(survivingResult == ["HOMEBREW_FIXTURE": "available"],
          "a surviving caller can resolve the environment after cancellation")
    check(cache.resolve(cancellation: nil) { fatalError("Resolved environment was not shared") } == survivingResult,
          "later callers reuse the resolved environment")
    try await Task.sleep(nanoseconds: 1_500_000_000)
    check(!FileManager.default.fileExists(atPath: descendantSurvived.path),
          "cancelled shell escalates to retire TERM-ignoring descendants")
    HomebrewEnvironment.fixtureEnvironment(ProcessInfo.processInfo.environment)
    var completed = 0
    manager.fixtureRun(
      HomebrewCommand(executable: "/bin/sh", arguments: ["-c", "sleep 0.2; printf complete"])
    ) { status, _ in if status == 0 { completed += 1 } }
    AppFeature.enabled = [.appUpdates]
    FeatureServicePool.shared.releaseUnused()
    for _ in 0..<30 {
      if completed == 1 { break }
      await settle()
    }
    check(completed == 1, "remaining shared consumer keeps its read")
    let marker = root.appendingPathComponent("unexpected")
    manager.fixtureRun(HomebrewCommand(executable: "/bin/sleep", arguments: ["30"])) { _, _ in
      completed += 100
    }
    manager.fixtureRun(HomebrewCommand(executable: "/usr/bin/touch", arguments: [marker.path])) {
      _, _ in completed += 100
    }
    await settle()
    AppFeature.enabled = []
    FeatureServicePool.shared.releaseUnused()
    AppFeature.enabled = [.homebrew]
    let again = HomebrewManager.shared
    check(again === manager, "retained view can reuse the released manager")
    again.fixtureRun(HomebrewCommand(executable: "/usr/bin/true", arguments: [])) { status, _ in
      if status == 0 { completed += 1 }
    }
    for _ in 0..<30 {
      if completed == 2 { break }
      await settle()
    }
    check(completed == 2, "stale completions do not update the new enable period")
    check(
      !FileManager.default.fileExists(atPath: marker.path),
      "cancelled queued command does not launch")
    let fixture = root.appendingPathComponent("brew-fixture")
    let started = root.appendingPathComponent("started")
    let released = root.appendingPathComponent("released")
    let body =
      "#!/bin/sh\n/usr/bin/touch '\(started.path)'\nwhile [ ! -e '\(released.path)' ]; do /bin/sleep 0.05; done\nexit 0\n"
    try body.write(to: fixture, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.path)
    var retries = 0
    manager.fixtureTrust(brewPath: fixture.path) { retries += 1 }
    for _ in 0..<30 {
      if FileManager.default.fileExists(atPath: started.path) { break }
      await settle()
    }
    check(FileManager.default.fileExists(atPath: started.path), "fixture trust command started")
    AppFeature.enabled = []
    FeatureServicePool.shared.releaseUnused()
    check(manager.isTrustingTap, "accepted trust remains alive through disable")
    AppFeature.enabled = [.homebrew]
    try Data().write(to: released)
    for _ in 0..<30 {
      if !manager.isTrustingTap { break }
      await settle()
    }
    check(!manager.isTrustingTap, "accepted trust reports completion")
    check(retries == 0, "off/on invalidates the old trust retry")
    let ownershipStarted = root.appendingPathComponent("ownership-started")
    let ownershipReleased = root.appendingPathComponent("ownership-released")
    let ownershipBody =
      "#!/bin/sh\n/usr/bin/touch '\(ownershipStarted.path)'\nwhile [ ! -e '\(ownershipReleased.path)' ]; do /bin/sleep 0.05; done\nprintf '{}'\n"
    try ownershipBody.write(to: fixture, atomically: true, encoding: .utf8)
    manager.fixtureBrewPath(fixture.path)
    var oldOwnership = 0
    var newOwnership = 0
    let appURL = root.appendingPathComponent("Fixture.app")
    manager.packageManagingApplication(at: appURL) { _ in oldOwnership += 1 }
    for _ in 0..<30 {
      if FileManager.default.fileExists(atPath: ownershipStarted.path) { break }
      await settle()
    }
    check(FileManager.default.fileExists(atPath: ownershipStarted.path), "ownership read starts")
    AppFeature.enabled = []
    FeatureServicePool.shared.releaseUnused()
    check(oldOwnership == 1, "last-owner release resolves the abandoned ownership request")
    AppFeature.enabled = [.uninstaller]
    _ = HomebrewManager.shared
    manager.packageManagingApplication(at: appURL) { _ in newOwnership += 1 }
    try Data().write(to: ownershipReleased)
    for _ in 0..<30 {
      if newOwnership > 0 { break }
      await settle()
    }
    check(
      newOwnership == 1 && oldOwnership == 1,
      "old completion cannot consume a replacement ownership callback")

    let mutation = root.appendingPathComponent("mutation-started")
    let mutationBody = "#!/bin/sh\n/usr/bin/touch '\(mutation.path)'\nexit 0\n"
    try mutationBody.write(to: fixture, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.path)
    AppFeature.enabled = [.homebrew]
    manager.fixtureBrewPath(fixture.path)
    FeatureRuntime.shared.canStartProtectedOperation = false
    manager.updateHomebrew()
    check(manager.operation == nil, "exit admission refuses a new package mutation")
    check(!FileManager.default.fileExists(atPath: mutation.path), "refused command never launches")
    FeatureRuntime.shared.canStartProtectedOperation = true
    manager.updateHomebrew()
    for _ in 0..<30 {
      if manager.operation == nil { break }
      await settle()
    }
    check(FileManager.default.fileExists(atPath: mutation.path), "aborted exit admits a fresh package mutation")
    print("Homebrew manager: \(checks) lifecycle checks passed")
  }
}
enum MetricFormat { static let locale = Locale(identifier: "en_US_POSIX") }
