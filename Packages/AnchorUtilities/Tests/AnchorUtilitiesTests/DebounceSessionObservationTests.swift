import AppKit
import XCTest
@testable import AnchorUtilities

final class DebounceSessionObservationTests: XCTestCase {
    func testRequestedDebounceObserversResumeOnLoginAndRetireWhenDisabled() {
        let center = NotificationCenter()
        let session = SessionActivity(center: center, initialIsActive: { false })
        var keyboardObserver: UUID?
        var mouseObserver: UUID?
        var keyboardEvents: [Bool] = []
        var mouseEvents: [Bool] = []

        session.updateChangeHandler(&keyboardObserver, whileRequested: true) {
            keyboardEvents.append($0)
        }
        session.updateChangeHandler(&mouseObserver, whileRequested: true) {
            mouseEvents.append($0)
        }
        let firstKeyboardObserver = keyboardObserver
        session.updateChangeHandler(&keyboardObserver, whileRequested: true) { _ in
            XCTFail("Reconciling an enabled setting should keep its current login observer.")
        }
        XCTAssertEqual(keyboardObserver, firstKeyboardObserver)

        center.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        XCTAssertEqual(keyboardEvents, [true])
        XCTAssertEqual(mouseEvents, [true])

        session.updateChangeHandler(&keyboardObserver, whileRequested: false) { _ in XCTFail() }
        XCTAssertNil(keyboardObserver)
        center.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        XCTAssertEqual(keyboardEvents, [true])
        XCTAssertEqual(mouseEvents, [true, false])

        session.updateChangeHandler(&mouseObserver, whileRequested: false) { _ in XCTFail() }
        session.updateChangeHandler(&keyboardObserver, whileRequested: true) {
            keyboardEvents.append($0)
        }
        XCTAssertNotEqual(keyboardObserver, firstKeyboardObserver)
        center.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        XCTAssertEqual(keyboardEvents, [true, true])
        XCTAssertEqual(mouseEvents, [true, false])
    }
}
