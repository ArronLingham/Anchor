import AppKit
import XCTest
@testable import AnchorUtilities

/// Runs upstream's behavioral inputs against the integrated production module.
/// Assertions are collected so one failure does not hide the rest of a workflow.
final class TestSuite {
    private(set) var checks = 0
    private(set) var failures: [String] = []

    func expect(_ value: Bool, _ message: @autoclosure () -> String,
                file: StaticString = #filePath, line: UInt = #line) {
        checks += 1
        if !value { failures.append("\(file):\(line): \(message())") }
    }

    func expectClose(_ actual: Double, _ expected: Double, _ label: String,
                     tol: Double = 0.0001, file: StaticString = #filePath, line: UInt = #line) {
        expect(actual.isFinite && expected.isFinite && tol.isFinite && tol >= 0 && abs(actual - expected) <= tol,
               "\(label): got \(actual), expected \(expected)", file: file, line: line)
    }
}

final class NativeBehaviorTests: XCTestCase {
    private func verify(_ body: (TestSuite) -> Void) {
        let suite = TestSuite()
        body(suite)
        XCTAssertGreaterThan(suite.checks, 0)
        for failure in suite.failures { XCTFail(failure) }
        print("Native utility behaviors: \(suite.checks) checks, \(suite.failures.count) failures")
    }
    func testMediaConversionAndOriginalPreservation() { verify(MediaFeatureTests.run) }
    func testMetricsFormattingAndSamplingPolicy() { verify(MetricsFeatureTests.run) }
    func testAudioDevicePriorityAndFallbacks() { verify(AudioPriorityTests.run) }
    func testCapsuleSizingAndSymbolAlignment() { verify(NotchCapsuleTests.run) }
    func testCompanionAnimationAndGeometry() { verify(NotchMascotTests.run) }
    func testAnchorMenuBarSymbolAndStatusBadges() throws {
        let anchor = AnchorMenuBarGlyph.mark()
        XCTAssertEqual(anchor.size, CGSize(width: 18, height: 18))
        XCTAssertTrue(anchor.isTemplate)
        XCTAssertEqual(anchor.accessibilityDescription, "Anchor")
        XCTAssertTrue(AnchorMenuBarGlyph.mark() === anchor)

        for scale in [1, 2] {
            let pixels = 18 * scale
            let bitmap = try XCTUnwrap(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            anchor.draw(in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
            NSGraphicsContext.restoreGraphicsState()
            func alpha(_ x: Int, _ y: Int) -> CGFloat {
                bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0
            }
            XCTAssertGreaterThan(alpha(pixels / 2, pixels / 2), 0.5)
            for point in 0..<pixels {
                XCTAssertLessThan(alpha(point, 0), 0.4)
                XCTAssertLessThan(alpha(point, pixels - 1), 0.4)
                XCTAssertLessThan(alpha(0, point), 0.4)
                XCTAssertLessThan(alpha(pixels - 1, point), 0.4)
            }
        }

        let muted = try XCTUnwrap(AnchorMenuBarGlyph.micMutedImage(over: anchor))
        XCTAssertFalse(muted.isTemplate)
        XCTAssertGreaterThan(muted.size.width, anchor.size.width)
        let awake = try XCTUnwrap(AnchorMenuBarGlyph.activeImage(style: .coffee))
        XCTAssertEqual(awake.size.height, anchor.size.height)
        XCTAssertGreaterThan(awake.size.width, anchor.size.width)
    }

    func testControlCentrePlacementAndIconVisibility() {
        let menuBarDisplay = CGRect(x: -1920, y: 0, width: 1920, height: 1056)
        let size = CGSize(width: 332, height: 440)
        let pinned = StatusItemAnchorSupport.pinnedPanelFrame(
            size: size, anchorMidX: -200, anchorTop: 1056, visibleFrame: menuBarDisplay)
        XCTAssertTrue(menuBarDisplay.contains(pinned))
        XCTAssertEqual(pinned.midX, -200)
        XCTAssertEqual(pinned.maxY, 1056)

        let crowded = StatusItemAnchorSupport.pinnedPanelFrame(
            size: size, anchorMidX: -3, anchorTop: 1056, visibleFrame: menuBarDisplay)
        XCTAssertEqual(crowded.maxX, -StatusItemAnchorSupport.panelEdgeMargin)
        XCTAssertFalse(MenuBarSpacingSupport.hidesAnchorSymbol(explicitlyVisible: true, islandTakesOver: false, hasSignal: false))
        XCTAssertTrue(MenuBarSpacingSupport.hidesAnchorSymbol(explicitlyVisible: false, islandTakesOver: false, hasSignal: false))
        XCTAssertTrue(MenuBarSpacingSupport.hidesAnchorSymbol(explicitlyVisible: true, islandTakesOver: true, hasSignal: false))
        XCTAssertFalse(MenuBarSpacingSupport.hidesAnchorSymbol(explicitlyVisible: false, islandTakesOver: true, hasSignal: true))
    }

    func testWindowFocusHistory() {
        verify { suite in WindowFocusHistoryTests.run { suite.expect($0, $1) } }
    }
    func testDormantSpacesBindingDoesNotClaimAConflictingButton() {
        let storedButton: Int64 = 3
        func bound(_ enabled: Bool, _ shortcut: Bool, _ wheel: Bool) -> Int64? {
            MouseSpacesGestureSupport.boundButton(isAvailable: true, isEnabled: enabled,
                button: storedButton, hasShortcut: { _ in shortcut }, claimedByWheel: { _ in wheel })
        }
        XCTAssertNil(bound(false, false, false))
        XCTAssertEqual(bound(true, false, false), storedButton)
        XCTAssertNil(bound(true, true, false))
        XCTAssertNil(bound(true, false, true))
        XCTAssertEqual(bound(true, false, false), storedButton)
    }
    func testRecordingExportWithSyntheticAudioCutsBlurAndGIF() {
        verify(RecorderExportRenderingTests.run)
    }
}
