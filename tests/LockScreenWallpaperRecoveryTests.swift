import Foundation

@main
struct LockScreenWallpaperRecoveryTests {
    static func main() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let temporary = root.appendingPathComponent("backup")
        let wallpaper = root.appendingPathComponent("wallpaper")
        defer { try? files.removeItem(at: root) }
        for directory in [temporary, wallpaper.appendingPathComponent("Store"),
                          wallpaper.appendingPathComponent("aerials/manifest")] {
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let index = wallpaper.appendingPathComponent("Store/Index.plist")
        let backup = temporary.appendingPathComponent("atoll_wallpaper_backup.plist")
        let manifest = wallpaper.appendingPathComponent("aerials/manifest/entries.json")
        let savedManifest = temporary.appendingPathComponent("atoll_aerial_manifest_backup.json")
        let original = try indexData(filename: "User Wallpaper.png")
        try original.write(to: index)
        try original.write(to: backup)
        try Data("live".utf8).write(to: manifest)
        try Data("original".utf8).write(to: savedManifest)

        let recovery = LegacyMusicWallpaperRecovery()
        recovery.restoreIfNeeded(wallpaper: wallpaper, temporary: temporary)
        let untouched = try Data(contentsOf: index)
        precondition(untouched == original && files.fileExists(atPath: backup.path))
        precondition(files.fileExists(atPath: savedManifest.path))

        let legacy = try indexData(filename: "atoll_artwork_wallpaper_track.png")
        try legacy.write(to: index)
        recovery.restoreIfNeeded(wallpaper: wallpaper, temporary: temporary)
        let restored = try Data(contentsOf: index)
        let restoredManifest = try Data(contentsOf: manifest)
        precondition(restored == original && restoredManifest == Data("original".utf8))
        precondition(!files.fileExists(atPath: backup.path) && !files.fileExists(atPath: savedManifest.path))

        // A marker denotes a resource created by the previous player.
        try legacy.write(to: index)
        try original.write(to: backup)
        let marker = savedManifest.appendingPathExtension("absent")
        try Data().write(to: marker)
        recovery.restoreIfNeeded(wallpaper: wallpaper, temporary: temporary)
        precondition(!files.fileExists(atPath: manifest.path) && !files.fileExists(atPath: marker.path))
        recovery.restoreIfNeeded(wallpaper: wallpaper, temporary: temporary)
        let final = try Data(contentsOf: index)
        precondition(final == original)
        print("Legacy wallpaper recovery preserves current user choices, restores only active legacy selections, and can safely retry.")
    }

    static func indexData(filename: String) throws -> Data {
        let url = URL(fileURLWithPath: "/tmp").appendingPathComponent(filename)
        let configuration = try PropertyListSerialization.data(fromPropertyList: ["url": ["relative": url.absoluteString]],
                                                               format: .binary, options: 0)
        let block = ["Content": ["Choices": [["Configuration": configuration]]]]
        return try PropertyListSerialization.data(fromPropertyList: ["AllSpacesAndDisplays": ["Desktop": block, "Idle": block]],
                                                  format: .binary, options: 0)
    }
}
