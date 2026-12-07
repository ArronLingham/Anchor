import AppKit
import SwiftUI
import XCTest
@testable import AnchorUtilities

final class AnchorPaletteTests: XCTestCase {
    func testCoreColoursMatchTheBrand() throws {
        try assertRGB(AnchorPalette.charcoal, red: 30, green: 30, blue: 30)
        try assertRGB(AnchorPalette.white, red: 255, green: 255, blue: 255)
        try assertRGB(AnchorPalette.accent, red: 48, green: 92, blue: 222)
    }

    func testPrimaryActionsAndSelectedRowsHaveReadableText() throws {
        XCTAssertGreaterThanOrEqual(try contrast(AnchorPalette.onAccent, AnchorPalette.accent), 4.5)

        for scheme: ColorScheme in [.dark, .light] {
            let ink = AnchorPalette.text(for: scheme)
            let surface = AnchorPalette.surface(for: scheme)
            let selected = AnchorPalette.selection(for: scheme)
            let rgb = try XCTUnwrap(NSColor(selected).usingColorSpace(.sRGB))
            XCTAssertEqual(rgb.redComponent, rgb.greenComponent, accuracy: 0.001)
            XCTAssertEqual(rgb.greenComponent, rgb.blueComponent, accuracy: 0.001)
            let focus = AnchorPalette.accentInk(for: scheme)
            XCTAssertGreaterThanOrEqual(try contrast(ink, selected), 4.5)
            XCTAssertGreaterThanOrEqual(try contrast(AnchorPalette.muted(for: scheme), surface), 4.5)
            XCTAssertGreaterThanOrEqual(try contrast(focus, surface), 4.5)
        }
    }

    private func assertRGB(_ color: Color, red: Int, green: Int, blue: Int) throws {
        let rgb = try XCTUnwrap(NSColor(color).usingColorSpace(.sRGB))
        XCTAssertEqual(rgb.redComponent * 255, Double(red), accuracy: 0.01)
        XCTAssertEqual(rgb.greenComponent * 255, Double(green), accuracy: 0.01)
        XCTAssertEqual(rgb.blueComponent * 255, Double(blue), accuracy: 0.01)
    }

    private func contrast(_ first: Color, _ second: Color) throws -> Double {
        let a = try luminance(first)
        let b = try luminance(second)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    private func luminance(_ color: Color) throws -> Double {
        let rgb = try XCTUnwrap(NSColor(color).usingColorSpace(.sRGB))
        func linear(_ channel: CGFloat) -> Double {
            let value = Double(channel)
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb.redComponent)
            + 0.7152 * linear(rgb.greenComponent)
            + 0.0722 * linear(rgb.blueComponent)
    }
}
