// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI

/// Shared sRGB colours for Anchor's interface. Feature data and user-picked
/// colours belong to the views that display them.
public enum AnchorPalette {
    private struct RGB {
        let red: Double
        let green: Double
        let blue: Double

        init(_ hex: UInt32) {
            red = Double((hex >> 16) & 0xff) / 255
            green = Double((hex >> 8) & 0xff) / 255
            blue = Double(hex & 0xff) / 255
        }

        private init(red: Double, green: Double, blue: Double) {
            self.red = red
            self.green = green
            self.blue = blue
        }

        func mixed(with other: Self, fraction: Double) -> Self {
            Self(red: red + (other.red - red) * fraction,
                 green: green + (other.green - green) * fraction,
                 blue: blue + (other.blue - blue) * fraction)
        }

        var color: Color { Color(.sRGB, red: red, green: green, blue: blue) }
        var nsColor: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: 1) }
    }

    private static let charcoalRGB = RGB(0x1E1E1E)
    private static let whiteRGB = RGB(0xFFFFFF)
    private static let accentRGB = RGB(0x305CDE)
    private static let darkAccentRGB = accentRGB.mixed(with: whiteRGB, fraction: 0.60)

    public static let charcoal = charcoalRGB.color
    public static let white = whiteRGB.color
    public static let accent = accentRGB.color
    public static let accentNSColor = accentRGB.nsColor
    public static let onAccent = white
    public static let accentOnDark = darkAccentRGB.color

    /// Royal blue is a fill on dark surfaces. Thin strokes and accent text use a
    /// lighter shade so they are still distinguishable against charcoal.
    public static let accentInk = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? darkAccentRGB.nsColor : accentRGB.nsColor
    })

    public static func accentInk(for scheme: ColorScheme) -> Color {
        scheme == .dark ? accentOnDark : accent
    }

    public static func canvas(for scheme: ColorScheme) -> Color {
        scheme == .dark ? charcoal : white
    }

    public static func text(for scheme: ColorScheme) -> Color {
        scheme == .dark ? white : charcoal
    }

    public static func surface(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? charcoalRGB.mixed(with: whiteRGB, fraction: 0.07).color
            : whiteRGB.mixed(with: charcoalRGB, fraction: 0.04).color
    }

    public static func raised(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? charcoalRGB.mixed(with: whiteRGB, fraction: 0.12).color
            : white
    }

    public static func inset(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? charcoalRGB.mixed(with: RGB(0x000000), fraction: 0.16).color
            : whiteRGB.mixed(with: charcoalRGB, fraction: 0.07).color
    }

    public static func muted(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? whiteRGB.mixed(with: charcoalRGB, fraction: 0.27).color
            : charcoalRGB.mixed(with: whiteRGB, fraction: 0.27).color
    }

    /// A neutral fill for routine selection in lists, tabs, and navigation.
    public static func selection(for scheme: ColorScheme) -> Color {
        scheme == .dark ? raised(for: scheme) : whiteRGB.mixed(with: charcoalRGB, fraction: 0.10).color
    }

    public static func selectionBorder(for scheme: ColorScheme, increasedContrast: Bool) -> Color {
        text(for: scheme).opacity(increasedContrast ? 0.60 : 0.28)
    }
}
