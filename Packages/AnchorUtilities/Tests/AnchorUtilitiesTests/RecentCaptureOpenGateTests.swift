import Foundation
import XCTest
@testable import AnchorUtilities

final class RecentCaptureOpenGateTests: XCTestCase {
    func testRecordingOpenRemainsValidWhileEitherOwnerRemainsAvailable() throws {
        let gate = ClipboardPresentationGate()
        gate.update(available: true) // Screenshot and Screen Recorder are both owners.
        let ticket = try XCTUnwrap(gate.capture(currentlyAvailable: true))
        var queued: (() -> Void)?
        var openCount = 0

        RecentCaptureRecordingOpen.schedule(whileAllowed: { gate.accepts(ticket, currentlyAvailable: true) },
            schedule: { queued = $0 }, open: { openCount += 1 })

        gate.update(available: true) // One owner turns off; the other still owns history.
        let action = try XCTUnwrap(queued)
        action()

        XCTAssertEqual(openCount, 1)
    }

    func testRecordingOpenIsRejectedAfterLastOwnerTurnsOffOrOffOn() throws {
        let gate = ClipboardPresentationGate()
        gate.update(available: true)
        var openCount = 0
        var queued: (() -> Void)?

        let lastOwnerTicket = try XCTUnwrap(gate.capture(currentlyAvailable: true))
        RecentCaptureRecordingOpen.schedule(whileAllowed: { gate.accepts(lastOwnerTicket, currentlyAvailable: true) },
            schedule: { queued = $0 }, open: { openCount += 1 })
        gate.update(available: false)
        let lastOwnerAction = try XCTUnwrap(queued)
        lastOwnerAction()
        XCTAssertEqual(openCount, 0, "A queued open must stop when the last owner leaves")

        gate.update(available: true)
        let oldTicket = try XCTUnwrap(gate.capture(currentlyAvailable: true))
        queued = nil
        RecentCaptureRecordingOpen.schedule(whileAllowed: { gate.accepts(oldTicket, currentlyAvailable: true) },
            schedule: { queued = $0 }, open: { openCount += 1 })
        gate.update(available: false)
        gate.update(available: true)
        let staleAction = try XCTUnwrap(queued)
        staleAction()
        XCTAssertEqual(openCount, 0, "Re-enabling must not revive a pre-disable open")

        let currentTicket = try XCTUnwrap(gate.capture(currentlyAvailable: true))
        queued = nil
        RecentCaptureRecordingOpen.schedule(whileAllowed: { gate.accepts(currentTicket, currentlyAvailable: true) },
            schedule: { queued = $0 }, open: { openCount += 1 })
        let currentAction = try XCTUnwrap(queued)
        currentAction()
        XCTAssertEqual(openCount, 1, "A fresh request from the active owner must still open")
    }
}
