// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// Places status capsules beside the cutout without giving either one layout height.
struct PhysicalNotchStatusBand<Leading: View, Trailing: View>: View {
    let cutoutWidth: CGFloat
    let bandHeight: CGFloat
    let occupiedWingWidth: CGFloat
    @Environment(\.layoutDirection) private var layoutDirection
    @ViewBuilder var leading: () -> Leading
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        Color.clear
            .frame(width: cutoutWidth, height: bandHeight)
            .overlay(alignment: .leading) {
                leading()
                    .environment(\.layoutDirection, layoutDirection)
                    .fixedSize()
                    .alignmentGuide(.leading) { $0.width + gap }
            }
            .overlay(alignment: .trailing) {
                trailing()
                    .environment(\.layoutDirection, layoutDirection)
                    .fixedSize()
                    .alignmentGuide(.trailing) { _ in -gap }
            }
            .environment(\.layoutDirection, .leftToRight)
            .allowsHitTesting(false)
    }

    private var gap: CGFloat { 4 + occupiedWingWidth }
}

extension View {
    func physicalNotchStatusCapsule(height: CGFloat, backdrop: Color) -> some View {
        frame(height: min(26, height))
            .background(backdrop, in: Capsule())
    }
}
