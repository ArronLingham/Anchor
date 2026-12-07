/*
 * Anchor
 * Derived from Atoll (DynamicIsland), itself derived from boring.notch.
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * Originally from boring.notch project
 * Modified and adapted for Atoll (DynamicIsland)
 * See NOTICE for details.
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

struct NotchShape: Shape {
    // A negative curve rounds inside the outline. A positive one flares toward the bezel.
    private var topCurve: CGFloat
    private var bottomCornerRadius: CGFloat

    init(
        topCornerRadius: CGFloat? = nil,
        bottomCornerRadius: CGFloat? = nil,
        roundsTopInward: Bool = false
    ) {
        let topRadius = max(0, topCornerRadius ?? 6)
        self.topCurve = roundsTopInward ? -topRadius : topRadius
        self.bottomCornerRadius = bottomCornerRadius ?? 14
    }

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get {
            .init(
                topCurve,
                bottomCornerRadius
            )
        }
        set {
            topCurve = newValue.first
            bottomCornerRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let topRadius = min(abs(topCurve), rect.width / 2, rect.height)
        let topInset = topCurve < 0 ? topRadius : 0
        let sideInset = topCurve > 0 ? topRadius : 0
        let leftEdge = rect.minX + sideInset
        let rightEdge = rect.maxX - sideInset
        let bottomRadius = max(0, min(bottomCornerRadius, (rightEdge - leftEdge) / 2, rect.height - topRadius))
        var path = Path()

        path.move(
            to: CGPoint(
                x: rect.minX + topInset,
                y: rect.minY
            )
        )

        path.addQuadCurve(
            to: CGPoint(
                x: leftEdge,
                y: rect.minY + topRadius
            ),
            control: CGPoint(
                x: leftEdge,
                y: rect.minY
            )
        )

        path.addLine(
            to: CGPoint(
                x: leftEdge,
                y: rect.maxY - bottomRadius
            )
        )

        path.addQuadCurve(
            to: CGPoint(
                x: leftEdge + bottomRadius,
                y: rect.maxY
            ),
            control: CGPoint(
                x: leftEdge,
                y: rect.maxY
            )
        )

        path.addLine(
            to: CGPoint(
                x: rightEdge - bottomRadius,
                y: rect.maxY
            )
        )

        path.addQuadCurve(
            to: CGPoint(
                x: rightEdge,
                y: rect.maxY - bottomRadius
            ),
            control: CGPoint(
                x: rightEdge,
                y: rect.maxY
            )
        )

        path.addLine(
            to: CGPoint(
                x: rightEdge,
                y: rect.minY + topRadius
            )
        )

        path.addQuadCurve(
            to: CGPoint(
                x: rect.maxX - topInset,
                y: rect.minY
            ),
            control: CGPoint(
                x: rightEdge,
                y: rect.minY
            )
        )

        path.closeSubpath()

        return path
    }
}

#Preview {
    NotchShape(topCornerRadius: 6, bottomCornerRadius: 14)
        .frame(width: 200, height: 32)
        .padding(10)
}


// The camera band and a narrow footer share hit testing without making the
// invisible space below the wings interactive.
struct PhysicalClosedNotchShape: Shape {
    let bandHeight: CGFloat
    let footerWidth: CGFloat

    func path(in rect: CGRect) -> Path {
        let band = CGRect(x: rect.minX, y: rect.minY, width: rect.width,
                          height: min(rect.height, bandHeight))
        var path = NotchShape(topCornerRadius: 0, bottomCornerRadius: 10).path(in: band)
        let extraHeight = max(0, rect.height - band.height)
        if footerWidth > 0, extraHeight > 0 {
            let width = min(rect.width, footerWidth)
            let footer = CGRect(x: rect.midX - width / 2, y: band.maxY, width: width, height: extraHeight)
            path.addPath(NotchShape(topCornerRadius: 0, bottomCornerRadius: 10).path(in: footer))
        }
        return path
    }
}
