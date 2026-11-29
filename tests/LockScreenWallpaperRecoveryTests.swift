import Foundation

@main
struct LockScreenWallpaperRecoveryTests {
    static func main() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }

        let destination = root.appendingPathComponent("asset.mov")
        let backup = root.appendingPathComponent("backup.mov")
        let marker = backup.appendingPathExtension("absent")
        let original = Data("Original asset".utf8)
        let replacement = Data("Anchor asset".utf8)
        let recovery = WallpaperRecovery()

        try original.write(to: destination)
        try WallpaperRecovery.backupItemIfNeeded(at: destination, backupURL: backup)
        try replacement.write(to: destination)
        try WallpaperRecovery.backupItemIfNeeded(at: destination, backupURL: backup)
        recovery.restoreLiveWallpaperResource(destination, from: backup)
        let restored = try Data(contentsOf: destination)
        precondition(restored == original && !files.fileExists(atPath: backup.path))

        try files.removeItem(at: destination)
        try WallpaperRecovery.backupItemIfNeeded(at: destination, backupURL: backup)
        precondition(files.fileExists(atPath: marker.path))
        try replacement.write(to: destination)
        try WallpaperRecovery.backupItemIfNeeded(at: destination, backupURL: backup)
        precondition(!files.fileExists(atPath: backup.path))
        recovery.restoreLiveWallpaperResource(destination, from: backup)
        precondition(!files.fileExists(atPath: destination.path) && !files.fileExists(atPath: marker.path))

        try WallpaperRecovery.backupItemIfNeeded(at: destination, backupURL: backup)
        recovery.restoreLiveWallpaperResource(destination, from: backup)
        precondition(!files.fileExists(atPath: marker.path))

        try original.write(to: destination)
        recovery.restoreLiveWallpaperResource(destination, from: backup)
        let untouched = try Data(contentsOf: destination)
        precondition(untouched == original)

        let unavailableBackup = root.appendingPathComponent("missing/backup.mov")
        do {
            try WallpaperRecovery.backupItemIfNeeded(at: destination, backupURL: unavailableBackup)
            preconditionFailure("Expected backup failure to prevent installation")
        } catch {
            let preserved = try Data(contentsOf: destination)
            precondition(preserved == original)
        }
        print("Lock-screen wallpaper restore, absence, repeat backup, and backup failure checks passed")
    }
}
