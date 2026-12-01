import XCTest
@testable import AnchorUtilities

final class SelfUninstallTests: XCTestCase {
    private struct Fixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("Anchor Uninstall Fixture " + UUID().uuidString)
        let identifier = "com.arronlingham.Anchor.uninstall-fixture." + UUID().uuidString
        var app: URL { root.appendingPathComponent("Example.app") }
        var trash: URL { root.appendingPathComponent(".Trash") }
        var history: URL {
            root.appendingPathComponent("Library/Application Support/\(identifier)/Utilities/ClipboardHistory.json")
        }

        func create() throws {
            let contents = app.appendingPathComponent("Contents")
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            let plist = try PropertyListSerialization.data(
                fromPropertyList: ["CFBundleIdentifier": identifier], format: .xml, options: 0)
            try plist.write(to: contents.appendingPathComponent("Info.plist"))
            try FileManager.default.createDirectory(at: history.deletingLastPathComponent(),
                                                   withIntermediateDirectories: true)
        }

        func runHelper(waitingFor pid: Int32, script: String = SelfUninstallSupport.script) throws -> Process {
            let stage = root.appendingPathComponent("stage")
            try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
            let scriptURL = stage.appendingPathComponent("uninstall.sh")
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = [scriptURL.path, app.path, String(pid), identifier, root.path]
            try process.run()
            return process
        }

        func cleanup() { try? FileManager.default.removeItem(at: root) }
    }

    func testRemovalWaitsForExitAndClearsTheFinalClipboardSave() throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try fixture.create()
        let fm = FileManager.default
        let existingTrashEntry = fixture.trash.appendingPathComponent("Example.app")
        try fm.createDirectory(at: existingTrashEntry, withIntermediateDirectories: true)
        let neighbor = fixture.history.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Unrelated.txt")
        try Data("keep".utf8).write(to: neighbor)

        let entry = ClipboardHistoryEntry(text: "Before shutdown")
        try JSONEncoder().encode([entry]).write(to: fixture.history)
        let preferences = try XCTUnwrap(UserDefaults(suiteName: fixture.identifier + ".utilities"))
        defer { preferences.removePersistentDomain(forName: fixture.identifier + ".utilities") }
        preferences.set("temporary fixture", forKey: "uninstallFixture")
        let nativePreferences = try XCTUnwrap(UserDefaults(suiteName: fixture.identifier))
        defer { nativePreferences.removePersistentDomain(forName: fixture.identifier) }
        nativePreferences.set("temporary fixture", forKey: "uninstallFixture")
        let clipboard = ClipboardHistoryService(historyURL: fixture.history, preferences: preferences)
        XCTAssertTrue(clipboard.updateText(entry, to: "Flushed on shutdown"))

        let release = fixture.root.appendingPathComponent("quit")
        let exiting = Process()
        exiting.executableURL = URL(fileURLWithPath: "/bin/sh")
        exiting.arguments = ["-c", #"while [ ! -f "$1" ]; do /bin/sleep 0.05; done"#, "fixture", release.path]
        try exiting.run()
        defer { if exiting.isRunning { exiting.terminate() } }
        let helper = try fixture.runHelper(waitingFor: exiting.processIdentifier)
        defer { if helper.isRunning { helper.terminate() } }
        clipboard.flushBeforeTermination()
        let final = try JSONDecoder().decode([ClipboardHistoryEntry].self, from: Data(contentsOf: fixture.history))
        XCTAssertEqual(final.first?.text, "Flushed on shutdown")
        XCTAssertTrue(fm.fileExists(atPath: fixture.app.path))

        try Data().write(to: release)
        exiting.waitUntilExit()
        helper.waitUntilExit()
        XCTAssertEqual(helper.terminationStatus, 0)
        XCTAssertFalse(fm.fileExists(atPath: fixture.app.path))
        XCTAssertTrue(fm.fileExists(atPath: existingTrashEntry.path))
        XCTAssertTrue(fm.fileExists(atPath: fixture.trash.appendingPathComponent("Example 2.app").path))
        XCTAssertFalse(fm.fileExists(atPath: fixture.history.path))
        XCTAssertTrue(fm.fileExists(atPath: neighbor.path))
        XCTAssertNil(UserDefaults(suiteName: fixture.identifier + ".utilities")?.object(forKey: "uninstallFixture"))
        XCTAssertNil(UserDefaults(suiteName: fixture.identifier)?.object(forKey: "uninstallFixture"))
    }

    func testFailedTrashKeepsSavedHistoryAndPreferences() throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try fixture.create()
        try Data().write(to: fixture.trash)
        try Data("private fixture data".utf8).write(to: fixture.history)
        let preferences = try XCTUnwrap(UserDefaults(suiteName: fixture.identifier + ".utilities"))
        defer { preferences.removePersistentDomain(forName: fixture.identifier + ".utilities") }
        preferences.set("keep", forKey: "uninstallFixture")
        // Block the direct move with a regular file above, then simulate a
        // refused Finder move without launching Finder or reopening any app.
        let refused = SelfUninstallSupport.script
            .replacingOccurrences(of: "/usr/bin/osascript", with: "/usr/bin/false")
            .replacingOccurrences(of: "/usr/bin/open", with: "/usr/bin/true")
        let exited = Process()
        exited.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try exited.run()
        exited.waitUntilExit()
        let helper = try fixture.runHelper(waitingFor: exited.processIdentifier, script: refused)
        helper.waitUntilExit()
        XCTAssertNotEqual(helper.terminationStatus, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.app.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.history.path))
        XCTAssertEqual(preferences.string(forKey: "uninstallFixture"), "keep")
    }
}
