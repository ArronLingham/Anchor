// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// Places status capsules beside the cutout without giving either one layout height.
struct PhysicalNotchStatusBand<Leading: View, Trailing: View>: View {
    let cutoutWidth: CGFloat
    let bandHeight: CGFloat
    let occupiedWingWidth: CGFloat
    let leadingWidth: CGFloat
    let trailingWidth: CGFloat
    let backdrop: Color
    @ViewBuilder var leading: () -> Leading
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        Color.clear
            .frame(width: cutoutWidth, height: bandHeight)
            .overlay {
                if leadingWidth > 0 {
                    wing(leading(), width: leadingWidth)
                        .offset(x: -wingOffset(width: leadingWidth))
                }
                if trailingWidth > 0 {
                    wing(trailing(), width: trailingWidth)
                        .offset(x: wingOffset(width: trailingWidth))
                }
            }
            .allowsHitTesting(false)
    }

    private func wing<Content: View>(_ content: Content, width: CGFloat) -> some View {
        content
            .frame(width: width, height: min(26, bandHeight))
            .background(backdrop, in: Capsule())
    }

    private func wingOffset(width: CGFloat) -> CGFloat {
        (cutoutWidth + width) / 2 + 4 + occupiedWingWidth
    }
}
