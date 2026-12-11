import XCTest
@testable import AnchorUtilities

final class ShelfRestoreLifecycleTests: XCTestCase {
    func testRetiredShortcutReplyCannotAddOrToggleShelf() {
        var requests = ShelfShortcutSelectionRequests()
        let oldSelection = requests.begin()
        requests.invalidate()
        let newSelection = requests.begin()

        XCTAssertEqual(requests.resolve(oldSelection,
                                        urls: [URL(fileURLWithPath: "/tmp/old-selection")],
                                        stillAllowed: true), .discard)
        XCTAssertEqual(requests.resolve(newSelection, urls: [], stillAllowed: true), .toggle)

        let disabledSelection = requests.begin()
        XCTAssertEqual(requests.resolve(disabledSelection, urls: [], stillAllowed: false), .discard)
    }

    func testDisabledOwnersPreventRestoreAndRapidTogglesRetireOldTickets() throws {
        let suite = "AnchorTests.ShelfRestore.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let master = AppFeature.shelf.availabilityKey
        let local = DefaultsKey.shelfEnabled
        let session = ShelfRestoreSession(defaults: defaults, keys: [master, local])

        XCTAssertNil(session.begin())
        defaults.set(true, forKey: master)
        XCTAssertNil(session.begin(), "Installed with Shelf off should stay unloaded")
        defaults.set(true, forKey: local)
        let first = try XCTUnwrap(session.begin())
        XCTAssertNil(session.begin(), "Only one restore can run per enabled session")

        defaults.set(false, forKey: local)
        XCTAssertFalse(session.accepts(first))
        defaults.set(true, forKey: local)
        XCTAssertFalse(session.accepts(first), "Re-enable cannot revive a queued completion")
        let second = try XCTUnwrap(session.begin())
        XCTAssertTrue(session.accepts(second))

        defaults.set(false, forKey: master)
        XCTAssertFalse(session.accepts(second))
        XCTAssertNil(session.begin(), "The child switch alone cannot start a restore")
        defaults.set(true, forKey: master)
        XCTAssertFalse(session.accepts(second), "The availability switch retires the session too")
        let third = try XCTUnwrap(session.begin())
        XCTAssertTrue(session.accepts(third))
        session.retire()
        XCTAssertFalse(session.accepts(third), "Quitting retires a pending restore")
    }

    func testFullShelfRemainsReadableAndDoesNotAdmitAnotherItem() throws {
        let saved = (0..<ShelfPersistenceSupport.maxLeaves).map { index in
            ShelfPersistedItem(id: UUID(), kind: .text, title: "Saved \(index)", text: "saved", pinned: true)
        }
        let data = try JSONEncoder().encode(saved)
        let store = ShelfPersistenceSupport.load(data)
        XCTAssertTrue(ShelfPersistenceSupport.canRewrite(store))
        guard case let .items(restored) = store else { return XCTFail("The full list must be readable") }
        XCTAssertEqual(restored, saved)
        XCTAssertFalse(ShelfPersistenceSupport.canAdd(existingLeaves: restored.count, newLeaves: 1))
    }

    func testPartialUnreadableAndOversizedStoresCannotBeRewritten() throws {
        let partial = Data(#"[{"kind":"text","title":"kept","text":"ok"},{"kind":"futureKind","title":"unknown"}]"#.utf8)
        XCTAssertFalse(ShelfPersistenceSupport.canRewrite(ShelfPersistenceSupport.load(partial)))
        XCTAssertFalse(ShelfPersistenceSupport.canRewrite(ShelfPersistenceSupport.load(Data("not-json".utf8))))

        let item = ShelfPersistedItem(id: UUID(), kind: .text, title: "Saved", text: "saved")
        let oversized = Array(repeating: item, count: ShelfPersistenceSupport.maxLeaves + 1)
        XCTAssertFalse(ShelfPersistenceSupport.canRewrite(.items(oversized)))
        let nested = (0..<ShelfPersistenceSupport.maxDepth).reduce(item) { child, _ in
            ShelfPersistedItem(id: UUID(), kind: .batch, title: "Pile", children: [child])
        }
        XCTAssertFalse(ShelfPersistenceSupport.canRewrite(.items([nested])))
    }
}
