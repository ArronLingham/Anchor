import XCTest
@testable import AnchorUtilities

final class ShelfTerminationPersistenceTests: XCTestCase {
    func testPendingRestoreMergesLiveAcceptedItemsIntoReadableStore() throws {
        let existing = ShelfPersistedItem(id: UUID(), kind: .text, title: "Saved", text: "saved")
        let accepted = ShelfPersistedItem(id: UUID(), kind: .text, title: "Accepted", text: "accepted", pinned: true)
        let data = try JSONEncoder().encode([existing])

        let flushed = try XCTUnwrap(ShelfPersistenceSupport.terminationData(
            existingData: data, liveItems: [accepted], restoreCompleted: false
        ))
        guard case let .items(restored) = ShelfPersistenceSupport.load(flushed) else {
            return XCTFail("The merged shelf should remain readable")
        }
        XCTAssertEqual(restored, [accepted, existing])
    }

    func testPendingRestoreDoesNotOverwritePartiallyReadableOrUnreadableStore() throws {
        let partial = Data(#"[{"kind":"text","title":"kept","text":"ok"},{"kind":"futureKind","title":"unknown"}]"#.utf8)
        let unreadable = Data("not-json".utf8)
        let accepted = ShelfPersistedItem(id: UUID(), kind: .text, title: "Accepted", text: "accepted")

        XCTAssertNil(ShelfPersistenceSupport.terminationData(
            existingData: partial, liveItems: [accepted], restoreCompleted: false
        ))
        XCTAssertNil(ShelfPersistenceSupport.terminationData(
            existingData: unreadable, liveItems: [accepted], restoreCompleted: false
        ))
    }

    func testPendingRestoreDoesNotDuplicateSameIdentity() throws {
        let sharedID = UUID()
        let saved = ShelfPersistedItem(id: sharedID, kind: .text, title: "Saved", text: "before")
        let live = ShelfPersistedItem(id: sharedID, kind: .text, title: "Accepted", text: "after")
        let data = try JSONEncoder().encode([saved])

        let flushed = try XCTUnwrap(ShelfPersistenceSupport.terminationData(
            existingData: data, liveItems: [live], restoreCompleted: false
        ))
        guard case let .items(restored) = ShelfPersistenceSupport.load(flushed) else {
            return XCTFail("The live replacement should remain readable")
        }
        XCTAssertEqual(restored, [live])
    }

    func testCompletedRestoreSnapshotIncludesEarlierAndLatestAcceptedItems() throws {
        let earlier = ShelfPersistedItem(id: UUID(), kind: .text, title: "Earlier", text: "one")
        let latest = ShelfPersistedItem(id: UUID(), kind: .text, title: "Latest", text: "two")
        let staleStore = try JSONEncoder().encode([ShelfPersistedItem(id: UUID(), kind: .text,
                                                                        title: "Stale", text: "old")])

        let flushed = try XCTUnwrap(ShelfPersistenceSupport.terminationData(
            existingData: staleStore, liveItems: [earlier, latest], restoreCompleted: true
        ))
        guard case let .items(restored) = ShelfPersistenceSupport.load(flushed) else {
            return XCTFail("The live snapshot should remain readable")
        }
        XCTAssertEqual(restored, [earlier, latest])
    }

    func testColdMergeKeepsAcceptedItemsAheadOfRestoreLimit() throws {
        let saved = (0..<ShelfPersistenceSupport.maxLeaves).map { index in
            ShelfPersistedItem(id: UUID(), kind: .text, title: "Saved \(index)", text: "saved")
        }
        let accepted = ShelfPersistedItem(id: UUID(), kind: .text, title: "Accepted", text: "new")
        let data = try JSONEncoder().encode(saved)

        let flushed = try XCTUnwrap(ShelfPersistenceSupport.terminationData(
            existingData: data, liveItems: [accepted], restoreCompleted: false
        ))
        guard case let .items(restored) = ShelfPersistenceSupport.load(flushed) else {
            return XCTFail("The merged shelf should remain readable")
        }
        XCTAssertEqual(restored.first, accepted)
        XCTAssertEqual(restored.count, ShelfPersistenceSupport.maxLeaves + 1)
    }
}
