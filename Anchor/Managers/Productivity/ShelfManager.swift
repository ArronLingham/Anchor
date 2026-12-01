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

import AppKit
import Combine
import Foundation
import QuickLookThumbnailing

/// The drag-and-drop file shelf. Category 10.
///
/// Entirely event-driven: it does work when something is dropped, dragged out or
/// removed, and nothing whatsoever in between. There is no timer here and there
/// should never be one — the shelf's contents cannot change unless the user
/// changes them.
///
/// Files are referenced, not copied. The shelf holds bookmarks so an item
/// survives the file being moved or renamed, and so dropping a 4 GB video costs
/// a bookmark rather than 4 GB of duplication.
@MainActor
final class ShelfManager: ObservableObject {
    static let shared = ShelfManager(
        storeURL: AppSupportDirectory.subdirectory("Shelf").appendingPathComponent("items.json"),
        isEnabled: NativeShelfPreference.isEnabled,
        changes: NativeShelfPreference.changes
    )

    struct Item: Identifiable, Codable, Equatable {
        let id: UUID
        /// Security-scoped bookmark. Resolved lazily, because a volume that is
        /// no longer mounted should not block launch.
        var bookmark: Data
        var name: String
        var isPinned: Bool? = nil
        let addedAt: Date

        static func == (a: Item, b: Item) -> Bool { a.id == b.id }
    }

    @Published private(set) var items: [Item] = []
    @Published private(set) var storageError: String?
    /// Thumbnails are shared by visible Shelf surfaces.
    @Published private(set) var thumbnails: [UUID: NSImage] = [:]

    private let storeURL: URL
    private var loaded = false
    private(set) var isEnabled: Bool
    private var changes: AnyCancellable?
    private var pendingDrops: [UUID: Progress] = [:]
    private var openPanel: NSOpenPanel?
    var onDisable: (() -> Void)?
    @Published private(set) var generation = UUID()
    private var visibleShelves: Set<UUID> = []
    private var thumbnailRequests: [UUID: (id: UUID, request: QLThumbnailGenerator.Request)] = [:]

    init(storeURL: URL, isEnabled: Bool = true, changes: AnyPublisher<Bool, Never>? = nil) {
        self.storeURL = storeURL
        self.isEnabled = isEnabled
        self.changes = changes?.sink { [weak self] enabled in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.setEnabled(enabled) }
            } else {
                DispatchQueue.main.async { [weak self] in self?.setEnabled(enabled) }
            }
        }
    }

    private func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        guard !enabled else { return }
        generation = UUID()
        visibleShelves.removeAll()
        cancelThumbnails()
        let drops = pendingDrops.values
        pendingDrops.removeAll()
        drops.forEach { $0.cancel() }
        if let openPanel, NSApp.modalWindow === openPanel {
            NSApp.abortModal()
        }
        onDisable?()
    }

    func shelfDidAppear(_ id: UUID) {
        guard isEnabled, visibleShelves.insert(id).inserted, visibleShelves.count == 1 else { return }
        if loaded {
            items.forEach(generateThumbnail)
        } else {
            _ = loadIfNeeded()
        }
    }

    func shelfDidDisappear(_ id: UUID) {
        guard visibleShelves.remove(id) != nil, visibleShelves.isEmpty else { return }
        cancelThumbnails()
    }

    // MARK: - Contents

    func add(urls: [URL]) {
        guard isEnabled, urls.contains(where: \.isFileURL), loadIfNeeded() else { return }
        var added = false
        for url in urls where url.isFileURL {
            guard let bookmark = try? url.bookmarkData(
                options: .withSecurityScope,
                includingResourceValuesForKeys: nil,
                relativeTo: nil)
            else { storageError = "Could not add \(url.lastPathComponent). Check file access."; continue }
            // Same file twice is a no-op rather than a duplicate row.
            if items.contains(where: { resolve($0)?.standardizedFileURL == url.standardizedFileURL }) {
                continue
            }
            let item = Item(id: UUID(), bookmark: bookmark,
                            name: url.lastPathComponent, addedAt: Date())
            items.append(item)
            generateThumbnail(for: item)
            added = true
        }
        if added { save() }
    }

    func remove(_ item: Item) {
        remove([item])
    }

    func remove(_ selection: [Item]) {
        guard isEnabled, loadIfNeeded() else { return }
        let removedIDs = Set(selection.map(\.id))
        guard items.contains(where: { removedIDs.contains($0.id) }) else { return }
        for id in removedIDs {
            if let pending = thumbnailRequests.removeValue(forKey: id) {
                QLThumbnailGenerator.shared.cancel(pending.request)
            }
        }
        thumbnails = thumbnails.filter { !removedIDs.contains($0.key) }
        items.removeAll { removedIDs.contains($0.id) }
        save()
    }

    func togglePin(_ item: Item) {
        guard isEnabled, loadIfNeeded(), let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[index].isPinned = !(items[index].isPinned ?? false)
        save()
    }

    func clearUnpinned() {
        guard isEnabled, loadIfNeeded() else { return }
        remove(items.filter { $0.isPinned != true })
    }

    func acceptDrop(_ providers: [NSItemProvider]) -> Bool {
        guard isEnabled else { return false }
        for provider in providers {
            let requestID = UUID()
            pendingDrops[requestID] = provider.loadObject(ofClass: URL.self) { [weak self] url, _ in
                Task { @MainActor [weak self] in
                    guard let self, self.pendingDrops.removeValue(forKey: requestID) != nil, let url else { return }
                    self.add(urls: [url])
                }
            }
        }
        return !providers.isEmpty
    }

    func pasteFiles() {
        guard isEnabled else { return }
        let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if urls.isEmpty { storageError = "Copy files in Finder, then paste them here." }
        else { add(urls: urls) }
    }

    func chooseFiles() {
        guard isEnabled, openPanel == nil else { return }
        let acceptedGeneration = generation
        let panel = NSOpenPanel()
        openPanel = panel
        defer { openPanel = nil }
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.prompt = "Add to shelf"
        guard panel.runModal() == .OK, acceptedGeneration == generation else { return }
        add(urls: panel.urls)
    }

    func copyFiles(_ selected: [Item]) {
        let urls = selected.compactMap { resolve($0) }
        guard !urls.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(urls as [NSPasteboardWriting])
        ClipboardManager.shared.ignoreChangeCount(NSPasteboard.general.changeCount)
    }

    func clear() {
        guard isEnabled, loadIfNeeded() else { return }
        cancelThumbnails()
        items.removeAll()
        save()
    }

    /// Resolves the bookmark back to a URL, or nil if the file is gone.
    func resolve(_ item: Item) -> URL? {
        guard isEnabled else { return nil }
        var stale = false
        guard let url = try? URL(
            resolvingBookmarkData: item.bookmark,
            options: .withSecurityScope,
            relativeTo: nil,
            bookmarkDataIsStale: &stale)
        else { return nil }
        return url
    }

    func revealInFinder(_ item: Item) {
        guard let url = resolve(item) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func open(_ item: Item) {
        guard let url = resolve(item) else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Thumbnails

    private func generateThumbnail(for item: Item) {
        let itemID = item.id
        guard !visibleShelves.isEmpty, thumbnails[itemID] == nil, thumbnailRequests[itemID] == nil,
              let url = resolve(item) else { return }
        let requestID = UUID()
        let request = QLThumbnailGenerator.Request(
            fileAt: url, size: CGSize(width: 64, height: 64),
            scale: 2, representationTypes: .thumbnail)
        thumbnailRequests[itemID] = (requestID, request)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] representation, _ in
            let image = representation?.nsImage
            Task { @MainActor [weak self] in
                guard let self, self.thumbnailRequests[itemID]?.id == requestID else { return }
                self.thumbnailRequests[itemID] = nil
                // Fall back to the file's icon rather than leaving a blank tile.
                self.thumbnails[itemID] = image ?? NSWorkspace.shared.icon(forFile: url.path)
            }
        }
    }

    private func cancelThumbnails() {
        let requests = thumbnailRequests.values
        thumbnailRequests.removeAll()
        for pending in requests {
            QLThumbnailGenerator.shared.cancel(pending.request)
        }
        thumbnails.removeAll()
    }

    // MARK: - Persistence

    private func loadIfNeeded() -> Bool {
        guard !loaded else { return true }
        let previous = storeURL.appendingPathExtension("previous")
        do {
            items = try JSONDecoder().decode([Item].self, from: Data(contentsOf: storeURL))
        } catch {
            let missingPrimary = (error as? CocoaError)?.code == .fileReadNoSuchFile
            do {
                items = try JSONDecoder().decode([Item].self, from: Data(contentsOf: previous))
                storageError = "Recovered the previous shelf."
            } catch {
                // An empty shelf is writable only if neither saved copy exists.
                guard missingPrimary, (error as? CocoaError)?.code == .fileReadNoSuchFile else {
                    storageError = "The shelf could not be loaded. Its saved files have been preserved."
                    return false
                }
            }
        }
        loaded = true
        items.forEach { generateThumbnail(for: $0) }
        return true
    }

    private func save() {
        do {
            let data = try JSONEncoder().encode(items)
            if let prior = try? Data(contentsOf: storeURL), (try? JSONDecoder().decode([Item].self, from: prior)) != nil {
                try prior.write(to: storeURL.appendingPathExtension("previous"), options: .atomic)
            }
            try data.write(to: storeURL, options: .atomic)
            storageError = nil
        } catch { storageError = "Could not save the shelf: " + error.localizedDescription }
    }
}
