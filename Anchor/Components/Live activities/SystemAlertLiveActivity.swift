/*
 * Anchor
 * Derived from Atoll (DynamicIsland), itself derived from boring.notch.
 * Copyright (C) 2024-2026 Atoll Contributors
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

struct NotchStatusNotice: Equatable {
    let title: String
    let detail: String
    let icon: String
    var tint: Color = AnchorDesign.text
    var isSystemAlert = false

    init(title: String, detail: String, icon: String, tint: Color = AnchorDesign.text, isSystemAlert: Bool = false) {
        self.title = title
        self.detail = detail
        self.icon = icon
        self.tint = tint
        self.isSystemAlert = isSystemAlert
    }

    init(alert: SystemAlertManager.VisibleAlert) {
        self.init(title: alert.title, detail: alert.detail, icon: alert.icon,
                  tint: alert.tint, isSystemAlert: true)
    }
}

struct NotchStatusNoticeView: View {
    let notice: NotchStatusNotice
    var onDismiss: (() -> Void)?
    @Environment(\.physicalNotchActivityBand) private var physicalBand

    private var compact: Bool { physicalBand != nil }

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: notice.icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(notice.tint)
                .frame(width: compact ? 18 : 28, height: compact ? 18 : 28)
                .background(AnchorDesign.raised, in: Circle())
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text(notice.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AnchorDesign.text)
                if !notice.detail.isEmpty {
                    Text(notice.detail)
                        .font(.system(size: 11))
                        .foregroundStyle(AnchorDesign.muted)
                }
            }
            .lineLimit(1)
            .accessibilityElement(children: .combine)

            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(AnchorDesign.text)
                        .frame(width: compact ? 18 : 23, height: compact ? 18 : 23)
                        .background(AnchorDesign.raised, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss notification")
                .help("Dismiss notification")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, compact ? 2 : 6)
        .background(AnchorDesign.surface, in: Capsule())
        .overlay { Capsule().strokeBorder(AnchorDesign.edge) }
        .allowsHitTesting(onDismiss != nil)
    }
}

struct NotchStatusNoticeOverlay: View {
    let notice: NotchStatusNotice?
    let dismissSystemAlert: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var transition: AnyTransition {
        reduceMotion ? .opacity : AnyTransition.offset(x: 0, y: 5).combined(with: .opacity)
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if let notice {
                NotchStatusNoticeView(notice: notice, onDismiss: notice.isSystemAlert ? dismissSystemAlert : nil)
                    .id(notice.isSystemAlert ? "system-alert" : notice.title)
                    .transition(transition)
            }
        }
        .frame(maxWidth: SystemAlertLiveActivity.noticeWidth, alignment: .trailing)
        .padding(12)
        .animation(.easeOut(duration: reduceMotion ? 0.12 : 0.18), value: notice?.title)
    }
}

struct SystemAlertLiveActivity: View {
    static let noticeHeight: CGFloat = 42
    static let noticeWidth: CGFloat = 296
    @ObservedObject private var manager = SystemAlertManager.shared

    var body: some View {
        if let alert = manager.visibleAlert {
            NotchStatusNoticeView(notice: .init(alert: alert), onDismiss: manager.dismissVisibleAlert)
                .frame(width: Self.noticeWidth, height: Self.noticeHeight, alignment: .center)
        }
    }
}
