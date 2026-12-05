// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

private struct NotchActivityBackdropPreference: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

extension View {
    /// A visible activity that shares the notch's backdrop. Clear space
    /// reserved for pointer input and layout never requests paint.
    func requestsNotchActivityBackdrop() -> some View {
        preference(key: NotchActivityBackdropPreference.self, value: true)
    }

    func notchActivityBackdrop(_ color: Color, alwaysVisible: Bool) -> some View {
        backgroundPreferenceValue(NotchActivityBackdropPreference.self) { hasActivity in
            // Keep the backing in the same animation tree while the notch
            // closes. Only its opacity follows the presentation.
            color.opacity(alwaysVisible || hasActivity ? 1 : 0)
                .allowsHitTesting(false)
        }
    }
}
