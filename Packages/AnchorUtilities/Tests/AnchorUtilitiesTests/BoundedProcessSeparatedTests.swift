import Foundation
import XCTest
@testable import AnchorUtilities

final class BoundedProcessSeparatedTests: XCTestCase {
    func testSeparatedStreamsRemainDistinctAndBoundedWhileDrainingFlood() {
        let result = BoundedProcessRunner.runSeparatedInNewSession(
            "/bin/sh",
            ["-c", "i=0; while [ $i -lt 20000 ]; do printf o; printf e >&2; i=$((i + 1)); done"],
            timeout: 5,
            maxOutputBytes: 4096)

        XCTAssertFalse(result.timedOut)
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.standardOutput.count, 4096)
        XCTAssertEqual(result.standardError.count, 4096)
        XCTAssertTrue(result.standardOutput.allSatisfy { $0 == UInt8(ascii: "o") })
        XCTAssertTrue(result.standardError.allSatisfy { $0 == UInt8(ascii: "e") })
    }

    func testSeparatedRunnerReportsNormalExitAndBothStreams() {
        let result = BoundedProcessRunner.runSeparatedInNewSession(
            "/bin/sh", ["-c", "printf out; printf err >&2; exit 7"],
            timeout: 2, maxOutputBytes: 128)

        XCTAssertFalse(result.timedOut)
        XCTAssertEqual(result.status, 7)
        XCTAssertEqual(String(decoding: result.standardOutput, as: UTF8.self), "out")
        XCTAssertEqual(String(decoding: result.standardError, as: UTF8.self), "err")
    }

    func testTimeoutKillsTermIgnoringDescendantBeforeReturning() throws {
        let marker = FileManager.default.temporaryDirectory
            .appendingPathComponent("bounded-runner-\(UUID().uuidString).marker")
        defer { try? FileManager.default.removeItem(at: marker) }
        // The descendant ignores TERM and waits long enough to leave a marker
        // if the runner only terminates the session leader.
        let command = "(trap '' TERM; i=0; while [ \"$i\" -lt 12 ]; do /bin/sleep 0.1 || true; i=$((i + 1)); done; printf alive > '\(marker.path)') & wait"
        let started = Date()
        let result = BoundedProcessRunner.runSeparatedInNewSession(
            "/bin/sh", ["-c", command], timeout: 0.15, maxOutputBytes: 128)

        XCTAssertTrue(result.timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        let markerDeadline = Date().addingTimeInterval(1.5)
        while Date() < markerDeadline, !FileManager.default.fileExists(atPath: marker.path) {
            Thread.sleep(forTimeInterval: 0.05)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path),
                       "A descendant in the timed-out command's process group must not keep running")
    }
}
