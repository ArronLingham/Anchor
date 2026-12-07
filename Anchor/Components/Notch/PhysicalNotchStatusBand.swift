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

/// The only envelope used for passive activities on a display with a camera.
struct PhysicalNotchActivityBand {
    let cutoutWidth: CGFloat
    let height: CGFloat
    let reservedWing: CGFloat

    static let footerHeight: CGFloat = 44

    static func windowSize(screenWidth: CGFloat, cutoutWidth: CGFloat) -> CGSize {
        CGSize(width: min(screenWidth, max(880, cutoutWidth + 800)), height: footerHeight)
    }
}

private struct PhysicalNotchActivityBandKey: EnvironmentKey {
    static let defaultValue: PhysicalNotchActivityBand? = nil
}

extension EnvironmentValues {
    var physicalNotchActivityBand: PhysicalNotchActivityBand? {
        get { self[PhysicalNotchActivityBandKey.self] }
        set { self[PhysicalNotchActivityBandKey.self] = newValue }
    }
}

/// Reuses an activity's existing wings, with the centre fixed to the camera
/// even when the wings have different widths or their readings change.
struct NotchActivityWings<Content: View>: View {
    @Environment(\.physicalNotchActivityBand) private var band
    var spacing: CGFloat? = 0
    @ViewBuilder var content: () -> Content

    var body: some View {
        if let band {
            PhysicalActivityWingLayout(band: band, spacing: spacing ?? 8) { content() }
                .environment(\.layoutDirection, .leftToRight)
        } else {
            HStack(spacing: spacing) { content() }
        }
    }
}

private struct PhysicalActivityWingLayout: Layout {
    let band: PhysicalNotchActivityBand
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = max(subviews.first?.sizeThatFits(.unspecified).width ?? 0,
                        subviews.last?.sizeThatFits(.unspecified).width ?? 0)
        return CGSize(width: band.cutoutWidth + 2 * (band.reservedWing + spacing + width), height: band.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let halfGap = band.cutoutWidth / 2 + band.reservedWing + spacing
        subviews[0].place(at: CGPoint(x: bounds.midX - halfGap, y: bounds.midY), anchor: .trailing,
                          proposal: .unspecified)
        subviews[2].place(at: CGPoint(x: bounds.midX + halfGap, y: bounds.midY), anchor: .leading,
                          proposal: .unspecified)
    }
}
