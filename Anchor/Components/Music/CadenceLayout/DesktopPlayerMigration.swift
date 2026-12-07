// SPDX-License-Identifier: GPL-3.0-or-later

import Defaults
import Foundation

enum DesktopPlayerMigration {
    private static let completionKey = "anchorUnifiedPlayerMigrated"

    static func importIfNeeded() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: completionKey) else { return }
        defer { defaults.set(true, forKey: completionKey) }

        let hasCadencePreferences = defaults.object(forKey: "anchorCadenceDesktopPlayerEnabled") != nil
        let vinylEnabled = defaults.bool(forKey: "enableVinylWidget")
        if vinylEnabled, !hasCadencePreferences {
            if defaults.object(forKey: "anchorCadencePlayerWidth") == nil,
               let preset = preset(forLegacySize: defaults.string(forKey: "vinylWidgetSize")),
               let size = preset.windowSize {
                Defaults[.playerWidth] = size.width
                Defaults[.playerHeightBudget] = size.height
            }
            if defaults.object(forKey: "anchorCadencePlayerWindowLevel") == nil,
               let raw = defaults.string(forKey: "vinylWindowLevel"),
               let value = PlayerWindowLevel(rawValue: raw) {
                Defaults[.playerWindowLevel] = value
            }
            if defaults.object(forKey: "anchorCadencePlayerTintsWithAlbum") == nil,
               defaults.object(forKey: "vinylUseAlbumColor") != nil {
                Defaults[.playerTintsWithAlbum] = defaults.bool(forKey: "vinylUseAlbumColor")
            }
            if defaults.object(forKey: "anchorCadencePlayerBackgroundOpacity") == nil,
               defaults.object(forKey: "vinylBackgroundOpacity") != nil {
                Defaults[.playerBackgroundOpacity] = max(0.15, min(1, defaults.double(forKey: "vinylBackgroundOpacity")))
            }
        }
        if vinylEnabled { Defaults[.enablePlayerWidget] = true }

        let target = "NSWindow Frame AnchorUnifiedMusicPlayer"
        guard defaults.object(forKey: target) == nil else { return }
        let previous = defaults.string(forKey: "NSWindow Frame AnchorCadencePlayer")
            ?? (vinylEnabled ? defaults.string(forKey: "NSWindow Frame AnchorVinylWidget") : nil)
        if let previous { defaults.set(previous, forKey: target) }
    }

    private static func preset(forLegacySize raw: String?) -> DesktopPlayerPreset? {
        switch raw {
        case "small": return .small
        case "medium", "regular", nil: return .medium
        case "large", "desktop": return .large
        default: return nil
        }
    }
}
