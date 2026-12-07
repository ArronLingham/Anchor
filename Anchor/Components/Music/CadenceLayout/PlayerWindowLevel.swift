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

import AppKit
import Combine
import Defaults
import SwiftUI

/// Where the desktop player sits in the window stack.
public enum PlayerWindowLevel: String, Codable, CaseIterable, Defaults.Serializable {
    /// Pinned to the desktop, behind everything. This is "sent to the back".
    case desktop
    /// An ordinary window.
    case normal
    /// Above ordinary windows.
    case floating

    var windowLevel: NSWindow.Level {
        switch self {
        case .desktop: return NSWindow.Level(Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        case .normal: return .normal
        case .floating: return .floating
        }
    }

    var label: String {
        switch self {
        case .desktop: return String(localized: "On the desktop")
        case .normal: return String(localized: "With other windows")
        case .floating: return String(localized: "Above other windows")
        }
    }
}
