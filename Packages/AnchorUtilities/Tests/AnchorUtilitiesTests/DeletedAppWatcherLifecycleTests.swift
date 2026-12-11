import XCTest
@testable import AnchorUtilities

final class DeletedAppWatcherLifecycleTests: XCTestCase {
    @MainActor
    func testRetiredWatchAndReviewCannotEnterReplacementSession() throws {
        let fm = FileManager.default
        let trash = fm.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: trash) }
        let suite = "AnchorTests.DeletedAppWatcher.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = AppFeature.uninstaller.availabilityKey
        let queue = DispatchQueue(label: suite)
        var callbacks: [() -> Void] = []
        var stops = 0
        var notifications = 0
        var selected: [URL] = []
        let watcher = DeletedAppWatcher(
            trash: trash,
            isAvailable: { AppFeature.uninstaller.isAvailable(in: defaults) },
            observe: { _, _, callback in
                callbacks.append(callback)
                return { stops += 1 }
            },
            notify: { notifications += 1 },
            select: { selected.append($0); return true },
            queue: queue
        )

        queue.suspend()
        defaults.set(true, forKey: key)
        watcher.sync()
        defaults.set(false, forKey: key)
        watcher.sync()
        defaults.set(true, forKey: key)
        watcher.sync()
        queue.resume()
        XCTAssertEqual(queue.sync { callbacks.count }, 1, "Retired startup must never watch Trash")
        let firstCallback = try XCTUnwrap(queue.sync { callbacks.first })

        let app = trash.appendingPathComponent("Fixture.app")
        let contents = app.appendingPathComponent("Contents")
        let info = ["CFBundleIdentifier": "com.anchor.tests.\(UUID().uuidString)",
                    "CFBundlePackageType": "APPL"]
        let metadata = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        func createApp() throws {
            try fm.createDirectory(at: contents, withIntermediateDirectories: true)
            try metadata.write(to: contents.appendingPathComponent("Info.plist"))
        }

        try createApp()
        queue.sync(execute: firstCallback)
        defaults.set(false, forKey: key)
        drainMainQueue()
        XCTAssertTrue(watcher.candidates.isEmpty)
        XCTAssertEqual(notifications, 0, "Off rejects pending publication before reconciliation")

        watcher.sync()
        try fm.removeItem(at: app)
        defaults.set(true, forKey: key)
        watcher.sync()
        XCTAssertEqual(queue.sync { callbacks.count }, 2)
        XCTAssertEqual(queue.sync { stops }, 1)
        let currentCallback = try XCTUnwrap(queue.sync { callbacks.last })

        try createApp()
        queue.sync(execute: firstCallback)
        drainMainQueue()
        XCTAssertTrue(watcher.candidates.isEmpty, "Retired callback must leave the new baseline intact")
        queue.sync(execute: currentCallback)
        drainMainQueue()
        let first = try XCTUnwrap(watcher.candidates.first)
        XCTAssertEqual(notifications, 1)

        defaults.set(false, forKey: key)
        watcher.review(first)
        XCTAssertTrue(selected.isEmpty, "Off rejects Review before reconciliation")
        watcher.sync()
        try fm.removeItem(at: app)
        defaults.set(true, forKey: key)
        watcher.sync()
        XCTAssertEqual(queue.sync { callbacks.count }, 3)
        let replacementCallback = try XCTUnwrap(queue.sync { callbacks.last })
        try createApp()
        queue.sync(execute: replacementCallback)
        drainMainQueue()
        let replacement = try XCTUnwrap(watcher.candidates.first)
        XCTAssertEqual(first.id, replacement.id)
        watcher.review(first)
        XCTAssertTrue(selected.isEmpty, "The same path must not revive an old Review action")
        watcher.review(replacement)
        XCTAssertEqual(selected.count, 1)
        let selectedApp = try XCTUnwrap(selected.first)
        XCTAssertEqual(try XCTUnwrap(UninstallerSupport.fileIdentity(at: selectedApp)),
                       try XCTUnwrap(UninstallerSupport.fileIdentity(at: app)))
        XCTAssertTrue(watcher.candidates.isEmpty)

        defaults.set(false, forKey: key)
        watcher.sync()
        queue.sync {}
    }

    private func drainMainQueue() {
        let drained = expectation(description: "queued publications completed")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 2)
    }
}
