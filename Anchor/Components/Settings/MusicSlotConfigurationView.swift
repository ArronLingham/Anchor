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

import Defaults
import SwiftUI

struct MusicSlotConfigurationView: View {
    @Default(.musicControlSlots) private var slots
    @Default(.showMediaOutputControl) private var allowsOutput
    @ObservedObject private var music = MusicManager.shared

    private var isAppleMusic: Bool { music.bundleIdentifier == "com.apple.Music" }

    var body: some View {
        Picker("Left accessory", selection: selection(at: 0)) { options }
        Picker("Right accessory", selection: selection(at: 4)) { options }
        Text("Previous, Play/Pause, and Next stay together in the middle of the notch player.")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private var options: some View {
        ForEach(MusicControlButton.auxiliaryOptions.filter {
            ($0 != .mediaOutput || allowsOutput) && (!$0.isAppleMusicExclusive || isAppleMusic)
        }) { button in
            Text(button.label).tag(button)
        }
    }

    private func selection(at index: Int) -> Binding<MusicControlButton> {
        Binding {
            slots.notchLayout(allowingMediaOutput: allowsOutput, isAppleMusicActive: isAppleMusic)[index]
        } set: { value in
            var updated = slots.notchLayout(allowingMediaOutput: allowsOutput, isAppleMusicActive: isAppleMusic)
            updated[index] = value
            slots = updated
        }
    }
}
