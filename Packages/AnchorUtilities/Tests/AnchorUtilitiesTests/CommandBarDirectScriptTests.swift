import Foundation
import XCTest
@testable import AnchorUtilities

final class CommandBarDirectScriptTests: XCTestCase {
    func testDirectScriptRetiresAtDisableAndExitButSurvivesClosingTheBar() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("direct")
        let calls = executable.appendingPathExtension("calls")
        try "#!/bin/sh\nprintf '%s' \"$#\" >> \"$0.calls\"\n".write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)

        var link = CommandBarLink()
        link.kind = .script
        link.runsDirectly = true
        link.destination = executable.path
        let exitGate = SystemActionExitGate()
        let worker = DispatchQueue(label: "CommandBarDirectScriptTests")
        let runner = CommandBarScriptRunner(exitGate: exitGate, worker: worker) { true }

        func queueShortcut() {
            runner.runDirectly(link: link) {
                XCTFail("A retired or successful shortcut must not beep")
            }
        }

        func drainWorker() {
            let drained = expectation(description: "Direct script worker and completion drained")
            worker.async { DispatchQueue.main.async { drained.fulfill() } }
            wait(for: [drained], timeout: 5)
        }

        worker.suspend()
        queueShortcut()
        runner.reset()
        runner.cancelForFeatureDisable()
        queueShortcut()
        worker.resume()
        drainWorker()
        XCTAssertFalse(FileManager.default.fileExists(atPath: calls.path))

        worker.suspend()
        queueShortcut()
        let reserved = exitGate.reserveExit()
        queueShortcut()
        exitGate.cancelExit()
        worker.resume()
        XCTAssertTrue(reserved)
        drainWorker()
        XCTAssertFalse(FileManager.default.fileExists(atPath: calls.path))

        worker.suspend()
        queueShortcut()
        runner.reset()
        worker.resume()
        drainWorker()
        XCTAssertEqual(try String(contentsOf: calls, encoding: .utf8), "0")
    }
    func testQueryScriptRetiresBeforeLaunchBasedOnExitAndCurrentSettings() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("query")
        let calls = executable.appendingPathExtension("calls")
        try "#!/bin/sh\nprintf '%s' \"$1\" >> \"$0.calls\"\nprintf '%s' \"$1\"\n".write(
            to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)

        let domain = UUID().uuidString
        let settings = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { settings.removePersistentDomain(forName: domain) }
        settings.set(true, forKey: "linksEnabled")

        var link = CommandBarLink()
        link.kind = .script
        link.destination = executable.path
        let gate = SystemActionExitGate()
        let worker = DispatchQueue(label: "CommandBarQueryScriptTests")
        let runner = CommandBarScriptRunner(exitGate: gate, worker: worker) {
            settings.bool(forKey: "linksEnabled")
        }

        let oldDebounce = expectation(description: "Debounced query retired on the main queue")
        runner.onRetired = { oldDebounce.fulfill() }
        runner.schedule(link: link, argument: "old debounce")
        XCTAssertTrue(gate.reserveExit())
        gate.cancelExit()
        wait(for: [oldDebounce], timeout: 5)

        worker.suspend()
        let oldWorker = expectation(description: "Queued query retired at worker admission")
        runner.onRetired = { oldWorker.fulfill() }
        runner.runNow(link: link, argument: "old worker")
        settings.set(false, forKey: "linksEnabled")
        worker.resume()
        wait(for: [oldWorker], timeout: 5)
        XCTAssertFalse(runner.isAwaiting)
        XCTAssertFalse(FileManager.default.fileExists(atPath: calls.path))

        settings.set(true, forKey: "linksEnabled")
        let fresh = expectation(description: "Fresh query finished")
        runner.onResult = { fresh.fulfill() }
        runner.runNow(link: link, argument: "fresh query")
        wait(for: [fresh], timeout: 5)
        XCTAssertEqual(runner.cachedResult(linkID: link.id, argument: "fresh query")?.text, "fresh query")
        XCTAssertEqual(try String(contentsOf: calls, encoding: .utf8), "fresh query")
    }

    func testActiveQueryFinishesAcrossOrdinaryCloseAndRefusesExit() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("query")
        let started = executable.appendingPathExtension("started")
        let release = executable.appendingPathExtension("release")
        let result = executable.appendingPathExtension("result")
        try """
        #!/bin/sh
        touch "$0.started"
        while [ ! -f "$0.release" ]; do sleep 0.02; done
        printf '%s' "$1" > "$0.result"
        """.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)

        var link = CommandBarLink()
        link.kind = .script
        link.destination = executable.path
        let gate = SystemActionExitGate()
        let worker = DispatchQueue(label: "CommandBarActiveQueryScriptTests")
        let runner = CommandBarScriptRunner(exitGate: gate, worker: worker) { true }
        runner.runNow(link: link, argument: "complete work")
        let timeout = Date().addingTimeInterval(3)
        while Date() < timeout && !FileManager.default.fileExists(atPath: started.path) {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: started.path))
        runner.reset()
        XCTAssertFalse(gate.reserveExit())
        try Data().write(to: release)
        let done = expectation(description: "Accepted query exited")
        worker.async { DispatchQueue.main.async { done.fulfill() } }
        wait(for: [done], timeout: 5)
        XCTAssertEqual(try String(contentsOf: result, encoding: .utf8), "complete work")
        XCTAssertNil(runner.cachedResult(linkID: link.id, argument: "complete work"))
        XCTAssertTrue(gate.reserveExit())
        gate.cancelExit()
    }

}
