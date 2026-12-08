/*
 * Cadence
 * Copyright (C) 2026 Cadence Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program. If not, see <https://www.gnu.org/licenses/>.
 */

import SwiftUI

struct PlayerFullscreenBackdrop: View {
    let artwork: NSImage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                AnchorDesign.canvas.zIndex(0)
                if let artwork {
                    Image(nsImage: artwork)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                        .saturation(0.88)
                        .id(ObjectIdentifier(artwork))
                        .transition(.opacity)
                        .zIndex(1)
                    LinearGradient(colors: [.black.opacity(0.55), .black.opacity(0.58), .black.opacity(0.80)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                        .transition(.opacity)
                        .zIndex(2)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: artwork.map(ObjectIdentifier.init))
        }
        .accessibilityHidden(true)
    }
}

enum MusicArtworkColor {
    static func vivid(_ color: NSColor) -> NSColor {
        guard let rgb = color.usingColorSpace(.sRGB) else { return .white }
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        rgb.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        return NSColor(
            hue: hue, saturation: max(saturation, 0.55),
            brightness: max(brightness, 0.85), alpha: alpha)
    }
}
