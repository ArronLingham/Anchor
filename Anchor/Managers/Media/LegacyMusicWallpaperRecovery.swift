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

import Foundation

/// Migrates only a wallpaper left active by an interrupted legacy music session.
/// The current player draws the artwork in its own window.
struct LegacyMusicWallpaperRecovery {
    private let assetID = "6D6834A4-2F0F-479A-B053-7D4DC5CB8EB7"

    func restoreIfNeeded(
        wallpaper: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/com.apple.wallpaper"),
        temporary: URL = FileManager.default.temporaryDirectory
    ) {
        let files = FileManager.default
        let backup = temporary.appendingPathComponent("atoll_wallpaper_backup.plist")
        guard files.fileExists(atPath: backup.path) else { return }
        let index = wallpaper.appendingPathComponent("Store/Index.plist")

        do {
            let active = try Data(contentsOf: index)
            guard try usesLegacyMusicWallpaper(active) else { return }
            let original = try Data(contentsOf: backup)
            guard !((try PropertyListSerialization.propertyList(from: original, options: [], format: nil) as? [String: Any])?.isEmpty ?? true),
                  try !usesLegacyMusicWallpaper(original) else { return }

            for (destination, source) in [
                ("aerials/manifest/entries.json", "atoll_aerial_manifest_backup.json"),
                ("aerials/videos/\(assetID).mov", "atoll_aerial_video_backup.mov"),
                ("aerials/thumbnails/\(assetID).png", "atoll_aerial_thumbnail_backup.png")
            ] {
                try restoreLiveWallpaperResource(wallpaper.appendingPathComponent(destination),
                                             from: temporary.appendingPathComponent(source))
            }
            // Preserve wallpaper choices made by the user since the legacy session.
            guard try Data(contentsOf: index) == active else { return }
            try original.write(to: index, options: .atomic)
            try files.removeItem(at: backup)
        } catch {
            NSLog("Legacy music wallpaper recovery: %@", error.localizedDescription)
        }
    }

    private func usesLegacyMusicWallpaper(_ data: Data) throws -> Bool {
        let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
        let allSpaces = plist?["AllSpacesAndDisplays"] as? [String: Any]
        return ["Desktop", "Idle"].allSatisfy { name in
            guard let block = allSpaces?[name] as? [String: Any],
                  let content = block["Content"] as? [String: Any],
                  let choices = content["Choices"] as? [[String: Any]],
                  let configuration = choices.first?["Configuration"] as? Data,
                  let options = try? PropertyListSerialization.propertyList(from: configuration, options: [], format: nil) as? [String: Any]
            else { return false }
            if options["assetID"] as? String == assetID { return true }
            guard let relative = (options["url"] as? [String: String])?["relative"],
                  let url = URL(string: relative), url.isFileURL else { return false }
            return url.lastPathComponent.hasPrefix("atoll_artwork_wallpaper_")
        }
    }

    private func restoreLiveWallpaperResource(_ destination: URL, from backup: URL) throws {
        let files = FileManager.default
        let absenceMarker = backup.appendingPathExtension("absent")
        if files.fileExists(atPath: absenceMarker.path) {
            if files.fileExists(atPath: destination.path) { try files.removeItem(at: destination) }
            try files.removeItem(at: absenceMarker)
            return
        }
        guard files.fileExists(atPath: backup.path) else { return }
        if files.fileExists(atPath: destination.path) {
            _ = try files.replaceItemAt(destination, withItemAt: backup)
        } else {
            try files.moveItem(at: backup, to: destination)
        }
    }
}
