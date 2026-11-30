import AppKit
import Foundation

enum AppSupportDirectory {
    static func subdirectory(_ name: String) -> URL {
        preconditionFailure("Use the fixture's explicit storage URL")
    }
}

@MainActor final class ClipboardManager {
    static let shared = ClipboardManager()
    func ignoreChangeCount(_ count: Int) {}
}

@main
struct NativeShelfTests {
    @MainActor
    static func main() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("AnchorNativeShelf-" + UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }

        let original = root.appendingPathComponent("Pinned.txt")
        let added = root.appendingPathComponent("Added.txt")
        let store = root.appendingPathComponent("items.json")
        let previous = store.appendingPathExtension("previous")
        try Data("original".utf8).write(to: original)
        try Data("new".utf8).write(to: added)
        let pinned = ShelfManager.Item(id: UUID(),
            bookmark: try original.bookmarkData(options: .withSecurityScope,
                                               includingResourceValuesForKeys: nil, relativeTo: nil),
            name: original.lastPathComponent, isPinned: true, addedAt: .now)
        try JSONEncoder().encode([pinned]).write(to: store)

        let shelf = ShelfManager(storeURL: store)
        shelf.add(urls: [added])
        let saved = try JSONDecoder().decode([ShelfManager.Item].self, from: Data(contentsOf: store))
        precondition(saved.map(\.name) == ["Pinned.txt", "Added.txt"] && saved.first?.isPinned == true)
        precondition(shelf.thumbnails.isEmpty, "Hidden Shelf should have no thumbnails")

        let notch = UUID()
        let dashboard = UUID()
        shelf.shelfDidAppear(notch)
        shelf.shelfDidAppear(dashboard)
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        while shelf.thumbnails.isEmpty && clock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        precondition(!shelf.thumbnails.isEmpty, "A visible Shelf should load its thumbnails")
        shelf.shelfDidDisappear(notch)
        precondition(!shelf.thumbnails.isEmpty, "The Dashboard still needs its thumbnails")
        shelf.shelfDidDisappear(dashboard)
        precondition(shelf.thumbnails.isEmpty, "The last close releases thumbnails")
        shelf.shelfDidAppear(notch)
        shelf.shelfDidDisappear(notch)
        try await Task.sleep(for: .milliseconds(100))
        precondition(shelf.thumbnails.isEmpty, "Late thumbnail replies must stay retired")

        let damaged = Data("unreadable".utf8)
        try damaged.write(to: store)
        let recovered = ShelfManager(storeURL: store)
        recovered.add(urls: [added])
        precondition(recovered.items.map(\.name) == ["Pinned.txt", "Added.txt"])
        let backup = try JSONDecoder().decode([ShelfManager.Item].self, from: Data(contentsOf: previous))
        precondition(backup.map(\.id) == [pinned.id], "Recovery must retain the last readable backup")

        try damaged.write(to: store)
        try damaged.write(to: previous)
        let unreadable = ShelfManager(storeURL: store)
        unreadable.add(urls: [added])
        let activeBytes = try Data(contentsOf: store)
        let backupBytes = try Data(contentsOf: previous)
        precondition(unreadable.storageError != nil && activeBytes == damaged && backupBytes == damaged)

        try files.removeItem(at: store)
        try JSONEncoder().encode([pinned]).write(to: previous)
        let missingPrimary = ShelfManager(storeURL: store)
        missingPrimary.add(urls: [added])
        precondition(missingPrimary.items.map(\.name) == ["Pinned.txt", "Added.txt"])

        let fresh = ShelfManager(storeURL: root.appendingPathComponent("fresh.json"))
        fresh.add(urls: [added])
        precondition(fresh.items.map(\.name) == ["Added.txt"] && fresh.storageError == nil)
        print("Native Shelf cold add, recovery, saved-file preservation, shared thumbnail demand and teardown passed.")
    }
}
