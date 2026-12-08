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

import CoreGraphics

/// The shared player's existing two-column geometry, fitted to its display.
/// The fixed allowance below the cover keeps it clear of the song information
/// and transport, regardless of whether the right column is present.
enum FullScreenPlayerLayout {
    static func frames(in available: CGSize, lyricsVisible: Bool) -> (artwork: CGRect, lyrics: CGRect?) {
        let margin: CGFloat = 14
        let columnGap: CGFloat = 8
        let bottomAllowance: CGFloat = 205.6
        let lyricsTopInset: CGFloat = 37.6
        let width = max(0, (available.width - 2 * margin - columnGap) / 2)
        let side = max(0, min(width, available.height - bottomAllowance))
        let centerX = available.width / 2
        let top = margin + max(0, available.height - side - bottomAllowance) / 2
        let artwork = CGRect(x: lyricsVisible ? centerX - columnGap / 2 - side : centerX - side / 2,
                             y: top, width: side, height: side)
        let lyrics = lyricsVisible
            ? CGRect(x: centerX + columnGap / 2, y: top + lyricsTopInset, width: side, height: side)
            : nil
        return (artwork, lyrics)
    }
}
