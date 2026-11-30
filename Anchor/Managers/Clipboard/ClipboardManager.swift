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
import SwiftUI
import Combine
import Foundation
import UniformTypeIdentifiers
import Defaults
import os

// Clipboard item data structure
struct ClipboardItem: Identifiable, Codable {
    /// `var`, not `let`, so it survives a round trip.
    ///
    /// A `let` with an initial value is encoded but never decoded — Swift
    /// cannot overwrite it — so every launch minted a fresh UUID. Pinning
    /// matches with `$0.id == item.id` across `clipboardHistory` and
    /// `pinnedItems`, and both are persisted, so after a restart the same item
    /// held two different ids in the two arrays and the match never succeeded.
    var id = UUID()
    let type: ClipboardItemType
    let timestamp: Date
    let preview: String
    var isPinned: Bool = false
    var sourceAppName: String?
    var sourceBundleIdentifier: String?
    var collectionName: String?
    
    // Store different types of data - avoid large binary data in UserDefaults
    let stringData: String?
    var imageFileName: String? // Store filename instead of data
    let fileURLs: [String]?
    let rtfData: Data? // RTF is typically small, so we can keep this
    
    init(stringData: String, type: ClipboardItemType) {
        self.stringData = stringData
        self.imageFileName = nil
        self.fileURLs = nil
        self.rtfData = nil
        self.type = type
        self.timestamp = Date()
        self.preview = ClipboardItem.generatePreview(stringData: stringData, type: type)
    }
    
    init(imageData: Data) {
        self.stringData = nil
        self.fileURLs = nil
        self.rtfData = nil
        self.type = .image
        self.timestamp = Date()
        
        // Save image data to temporary file instead of storing in UserDefaults
        let fileName = "clipboard_image_\(UUID().uuidString).png"
        let fileURL = ClipboardManager.clipboardDataDirectory.appendingPathComponent(fileName)
        
        do {
            try imageData.write(to: fileURL)
            self.imageFileName = fileName
            self.preview = "Image (\(ByteCountFormatter.string(fromByteCount: Int64(imageData.count), countStyle: .file)))"
        } catch {
            print("Failed to save image data: \(error)")
            self.imageFileName = nil
            self.preview = "Image (failed to save)"
        }
    }
    
    init(fileURLs: [String]) {
        self.stringData = nil
        self.imageFileName = nil
        self.fileURLs = fileURLs
        self.rtfData = nil
        self.type = .file
        self.timestamp = Date()
        
        if fileURLs.count == 1, let url = URL(string: fileURLs.first!) {
            self.preview = url.lastPathComponent
        } else {
            self.preview = "\(fileURLs.count) files"
        }
    }
    
    init(rtfData: Data, plainText: String) {
        // RTF data is typically small, so we can keep it in UserDefaults
        self.stringData = plainText
        self.imageFileName = nil
        self.fileURLs = nil
        self.rtfData = rtfData.count > 100000 ? nil : rtfData // Skip very large RTF files
        self.type = .rtf
        self.timestamp = Date()
        self.preview = String(plainText.prefix(50))
    }
    
    // Helper to get image data from file
    func getImageData() -> Data? {
        guard let fileName = imageFileName, ClipboardCapturePolicy.safeImageName(fileName) else { return nil }
        let fileURL = ClipboardManager.clipboardDataDirectory.appendingPathComponent(fileName)
        return try? Data(contentsOf: fileURL)
    }
    
    // Helper to check if this item has the same content as another
    func isSameContent(as other: ClipboardItem) -> Bool {
        return stringData == other.stringData &&
               imageFileName == other.imageFileName &&
               fileURLs == other.fileURLs &&
               type == other.type
    }
    
    static func generatePreview(stringData: String, type: ClipboardItemType) -> String {
        switch type {
        case .text:
            return String(stringData.prefix(50))
        case .url:
            if let url = URL(string: stringData) {
                return url.lastPathComponent.isEmpty ? url.host ?? stringData : url.lastPathComponent
            }
            return String(stringData.prefix(50))
        case .file:
            if let url = URL(string: stringData) {
                return url.lastPathComponent
            }
            return "File"
        case .image:
            return "Image"
        case .rtf:
            return String(stringData.prefix(50))
        case .unknown:
            return String(stringData.prefix(50))
        }
    }
}

enum ClipboardItemType: String, CaseIterable, Codable {
    case text = "text"
    case url = "url"
    case file = "file"
    case image = "image"
    case rtf = "rtf"
    case unknown = "unknown"
    
    var icon: String {
        switch self {
        case .text: return "doc.text"
        case .url: return "link"
        case .file: return "doc"
        case .image: return "photo"
        case .rtf: return "doc.richtext"
        case .unknown: return "questionmark.circle"
        }
    }
    
    var displayName: String {
        switch self {
        case .text: return String(localized: "Text")
        case .url: return String(localized: "URL")
        case .file: return String(localized: "File")
        case .image: return String(localized: "Image")
        case .rtf: return String(localized: "Rich Text")
        case .unknown: return String(localized: "Unknown")
        }
    }
}

class ClipboardManager: ObservableObject {
    static let shared = ClipboardManager()
    // Retire scheduled callbacks at the preference edge, before main-queue
    // reconciliation can coalesce a quick off/on into an enabled state.
    private static let historyGeneration = OSAllocatedUnfairLock(initialState: UUID())

    static func noteHistoryPreferenceChange() {
        historyGeneration.withLock { $0 = UUID() }
    }
    
    @Published var clipboardHistory: [ClipboardItem] = []
    @Published var pinnedItems: [ClipboardItem] = []
    @Published var isMonitoring: Bool = false
    @Published private(set) var isCapturePaused = false
    @Published var workflowMessage: String?
    private var expiryWorkItem: DispatchWorkItem?
    private var activeHistoryGeneration: UUID?
    private var historyLoaded = false
    private var historyBaseline = 0
    private var watchesWhileHistoryPaused = false
    @Published private(set) var lastCopiedItemDate: Date?
    
    private var timer: Timer?
    private var lastChangeCount: Int = 0
    
    // Use configurable history size from settings
    private var maxHistoryItems: Int {
        return min(500, max(1, Defaults[.clipboardHistorySize]))
    }
    
    // Computed properties for filtered lists
    var regularHistory: [ClipboardItem] {
        clipboardHistory.filter { !$0.isPinned }
    }
    
    var pinnedHistory: [ClipboardItem] {
        pinnedItems
    }
    
    // Directory for storing clipboard data files
    static let clipboardDataDirectory: URL = {
        #if DEBUG
        if ProcessInfo.processInfo.environment["ANCHOR_TEST_SUPPORT_DIRECTORY"] != nil {
            return AppSupportDirectory.subdirectory("ClipboardData")
        }
        #endif
        let documentsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let clipboardDir = documentsPath.appendingPathComponent("ClipboardData")
        
        // Create directory if it doesn't exist
        try? FileManager.default.createDirectory(at: clipboardDir, withIntermediateDirectories: true)
        
        return clipboardDir
    }()
    
    private init() {}
    
    deinit {
        expiryWorkItem?.cancel()
        stopMonitoring()
    }

    func syncHistoryDemand(enabled: Bool) {
        let generation = enabled ? Self.historyGeneration.withLock { $0 } : nil
        guard generation != activeHistoryGeneration else { return }
        expiryWorkItem?.cancel()
        expiryWorkItem = nil
        activeHistoryGeneration = generation
        if generation != nil {
            historyBaseline = NSPasteboard.general.changeCount
            if !historyLoaded { historyLoaded = loadHistoryFromDefaults() }
            refreshRetention()
        } else {
            historyLoaded = false
            clipboardHistory = []
            pinnedItems = []
            lastCopiedItemDate = nil
            workflowMessage = nil
        }
    }

    func historyTicket() -> UUID? {
        guard historyLoaded, Defaults[.enableClipboardManager],
              let activeHistoryGeneration,
              activeHistoryGeneration == Self.historyGeneration.withLock({ $0 }) else { return nil }
        return activeHistoryGeneration
    }

    func acceptsHistoryTicket(_ ticket: UUID) -> Bool {
        historyTicket() == ticket
    }
    
    // MARK: - Public Methods
    
    // AppKit exposes no pasteboard-change notification, so changeCount must be
    // polled. Poll briskly just after a copy (when another is likely), and back
    // off while the clipboard is idle — which is almost all of the time.
    private static let activePollInterval: TimeInterval = 0.5
    private static let idlePollInterval: TimeInterval = 2.0
    private static let idleThreshold: TimeInterval = 30.0
    private var lastClipboardChange = Date.distantPast
    private var activityGateCancellable: AnyCancellable?
    private var activitySuspended = false

    private var pollingAllowed: Bool {
        ClipboardCapturePolicy.shouldPoll(isMonitoring: isMonitoring,
                                          isPaused: isCapturePaused && !watchesWhileHistoryPaused,
                                          isSuspended: activitySuspended)
    }

    func startMonitoring(whileHistoryPaused: Bool) {
        watchesWhileHistoryPaused = whileHistoryPaused
        if !isMonitoring {
            lastChangeCount = NSPasteboard.general.changeCount
            isMonitoring = true
            observeActivityGate()
        }
        guard pollingAllowed else { timer?.invalidate(); timer = nil; return }
        if timer == nil { scheduleClipboardTimer(interval: Self.activePollInterval) }
    }

    /// Nothing can reach the pasteboard while the screen is locked or asleep,
    /// so stop polling entirely rather than sampling a clipboard that cannot change.
    private func observeActivityGate() {
        guard activityGateCancellable == nil else { return }
        activityGateCancellable = SystemActivityGate.shared.$shouldSuspendBackgroundWork
            .removeDuplicates()
            .sink { [weak self] suspend in
                guard let self, self.isMonitoring else { return }
                // @Published sends before its property changes. Use the value
                // delivered here rather than rereading the gate during wake.
                self.activitySuspended = suspend
                if suspend {
                    self.timer?.invalidate()
                    self.timer = nil
                } else if self.timer == nil && self.pollingAllowed {
                    self.lastChangeCount = NSPasteboard.general.changeCount
                    self.scheduleClipboardTimer(interval: Self.activePollInterval)
                }
            }
    }

    private func scheduleClipboardTimer(interval: TimeInterval) {
        timer?.invalidate()
        timer = nil
        guard pollingAllowed else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            self?.pollClipboard()
        }
        // Lets macOS coalesce this wakeup with other timers instead of waking
        // the CPU on its own schedule.
        timer.tolerance = interval * 0.5
        self.timer = timer
    }

    private func pollClipboard() {
        guard pollingAllowed else { timer?.invalidate(); timer = nil; return }
        let previousChangeCount = lastChangeCount
        checkClipboard()
        if lastChangeCount != previousChangeCount {
            lastClipboardChange = Date()
        }

        let idle = Date().timeIntervalSince(lastClipboardChange) > Self.idleThreshold
        let wanted = idle ? Self.idlePollInterval : Self.activePollInterval
        if let current = timer?.timeInterval, abs(current - wanted) > 0.01 {
            scheduleClipboardTimer(interval: wanted)
        }
    }
    
    func setCapturePaused(_ paused: Bool) {
        guard historyTicket() != nil else { return }
        isCapturePaused = paused
        // Resume history from here without consuming a pending copy for tools
        // that were still watching the pasteboard.
        historyBaseline = NSPasteboard.general.changeCount
        guard pollingAllowed else { timer?.invalidate(); timer = nil; return }
        if timer == nil { scheduleClipboardTimer(interval: Self.activePollInterval) }
    }

    func refreshRetention() {
        guard historyTicket() != nil else { return }
        let now = Date(), days = Defaults[.clipboardRetentionDays]
        let previousCount = clipboardHistory.count
        clipboardHistory.removeAll { ClipboardCapturePolicy.isExpired(timestamp: $0.timestamp, retentionDays: days, now: now) }
        if clipboardHistory.count == previousCount { scheduleExpiry() }
        else { saveHistoryToDefaults() }
        cleanupOldFiles()
    }

    private func scheduleExpiry() {
        expiryWorkItem?.cancel(); expiryWorkItem = nil
        let days = Defaults[.clipboardRetentionDays]
        guard let ticket = historyTicket(), days > 0,
              let oldest = clipboardHistory.map(\.timestamp).min() else { return }
        let delay = max(0.1, oldest.addingTimeInterval(Double(days) * 86_400).timeIntervalSinceNow)
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.acceptsHistoryTicket(ticket) else { return }
            self.refreshRetention()
        }
        expiryWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func stopMonitoring() {
        isMonitoring = false
        activityGateCancellable?.cancel()
        activityGateCancellable = nil
        timer?.invalidate()
        timer = nil
    }

    // MARK: - Suppressing Anchor's own pasteboard writes

    /// Change counts produced by Anchor itself rather than by the user.
    ///
    /// Dictation parks the transcript on the pasteboard for ~250 ms so it can
    /// synthesize ⌘V. The poller runs every 500 ms, so without this it has
    /// roughly an even chance of landing inside that window and filing the
    /// transcript into clipboard history — and history is persisted to
    /// `UserDefaults`, so a dictated password would outlive the dictation.
    ///
    /// Matching on the exact change count rather than suppressing a time window
    /// matters: if the user copies something of their own during those 250 ms it
    /// gets a *different* count and is still recorded normally.
    private var selfGeneratedChangeCounts: Set<Int> = []

    /// Tells the monitor that `count` came from Anchor and should not be filed.
    /// Call after each write, passing `NSPasteboard.general.changeCount`.
    func ignoreChangeCount(_ count: Int) {
        selfGeneratedChangeCounts.insert(count)

        // A count is normally consumed by the next poll, but a write that is
        // reverted before the poller ever sees it leaves its entry behind.
        // Change counts only increase, so the smallest are the stale ones.
        while selfGeneratedChangeCounts.count > 16 {
            guard let oldest = selfGeneratedChangeCounts.min() else { break }
            selfGeneratedChangeCounts.remove(oldest)
        }
    }
    
    func copyToClipboard(_ item: ClipboardItem) {
        guard historyTicket() != nil else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        
        switch item.type {
        case .text, .url:
            if let stringData = item.stringData {
                pasteboard.setString(stringData, forType: .string)
            }
        case .image:
            if let imageData = item.getImageData() {
                pasteboard.setData(imageData, forType: .png)
            }
        case .file:
            if let fileURLs = item.fileURLs {
                let urls = fileURLs.compactMap { URL(string: $0) }
                pasteboard.writeObjects(urls as [NSPasteboardWriting])
            }
        case .rtf:
            if let rtfData = item.rtfData {
                pasteboard.setData(rtfData, forType: .rtf)
            }
            // Also set plain text as fallback
            if let stringData = item.stringData {
                pasteboard.setString(stringData, forType: .string)
            }
        case .unknown:
            if let stringData = item.stringData {
                pasteboard.setString(stringData, forType: .string)
            }
        }
        ignoreChangeCount(pasteboard.changeCount)
    }
    
    func deleteItem(_ item: ClipboardItem) {
        guard historyTicket() != nil else { return }
        // Clean up associated files
        if let fileName = item.imageFileName, ClipboardCapturePolicy.safeImageName(fileName) {
            let fileURL = ClipboardManager.clipboardDataDirectory.appendingPathComponent(fileName)
            try? FileManager.default.removeItem(at: fileURL)
        }
        
        clipboardHistory.removeAll { $0.id == item.id }
        pinnedItems.removeAll { $0.id == item.id }
        saveHistoryToDefaults(); savePinnedItemsToDefaults()
    }
    
    func clearPinnedItems() {
        guard historyTicket() != nil else { return }
        pinnedItems.removeAll()
        savePinnedItemsToDefaults(); cleanupOldFiles()
    }

    func clearHistory() {
        guard historyTicket() != nil else { return }
        // Clean up all associated files
        for item in clipboardHistory {
            if let fileName = item.imageFileName, ClipboardCapturePolicy.safeImageName(fileName) {
                let fileURL = ClipboardManager.clipboardDataDirectory.appendingPathComponent(fileName)
                try? FileManager.default.removeItem(at: fileURL)
            }
        }
        
        clipboardHistory.removeAll()
        saveHistoryToDefaults()
    }
    
    func pinItem(_ item: ClipboardItem) {
        guard historyTicket() != nil else { return }
        // Update the item to be pinned
        var pinnedItem = item
        pinnedItem.isPinned = true
        
        // Remove from regular history if it exists there
        clipboardHistory.removeAll { $0.id == item.id }
        
        // Add to pinned items if not already there
        if !pinnedItems.contains(where: { $0.id == item.id }) {
            pinnedItems.append(pinnedItem)
        }
        
        saveHistoryToDefaults()
        savePinnedItemsToDefaults()
    }
    
    func unpinItem(_ item: ClipboardItem) {
        guard historyTicket() != nil else { return }
        // Remove from pinned items
        pinnedItems.removeAll { $0.id == item.id }
        
        // Update the item to be unpinned and add back to regular history
        var unpinnedItem = item
        unpinnedItem.isPinned = false
        
        // Add back to regular history at the top
        clipboardHistory.insert(unpinnedItem, at: 0)
        
        // Maintain history size limit
        if clipboardHistory.count > maxHistoryItems {
            let itemsToDelete = Array(clipboardHistory.dropFirst(maxHistoryItems))
            for oldItem in itemsToDelete {
                if let fileName = oldItem.imageFileName, ClipboardCapturePolicy.safeImageName(fileName) {
                    let fileURL = ClipboardManager.clipboardDataDirectory.appendingPathComponent(fileName)
                    try? FileManager.default.removeItem(at: fileURL)
                }
            }
            clipboardHistory = Array(clipboardHistory.prefix(maxHistoryItems))
        }
        
        saveHistoryToDefaults()
        savePinnedItemsToDefaults()
    }
    
    func togglePin(for item: ClipboardItem) {
        if item.isPinned || pinnedItems.contains(where: { $0.id == item.id }) {
            unpinItem(item)
        } else {
            pinItem(item)
        }
    }
    
    // MARK: - Private Methods
    
    private func checkClipboard() {
        let currentChangeCount = NSPasteboard.general.changeCount

        guard currentChangeCount != lastChangeCount else { return }
        lastChangeCount = currentChangeCount

        // A write Anchor made itself. Advance past it without filing it.
        if selfGeneratedChangeCounts.remove(currentChangeCount) != nil { return }

        let source = NSWorkspace.shared.frontmostApplication
        guard ClipboardCapturePolicy.permits(
                types: Set((NSPasteboard.general.types ?? []).map(\.rawValue)),
                source: source?.bundleIdentifier,
                ignoredApps: Defaults[.clipboardIgnoredApps],
                skipSensitive: Defaults[.clipboardSkipSensitive]) else { return }

        // Clean tracking parameters before the item is filed, so history stores
        // the cleaned link rather than the original. Rewriting the pasteboard
        // bumps the change count, and the rewrite registers that new count as
        // self-generated — so this poll files the cleaned value and the next
        // poll ignores the write.
        // `checkClipboard` is driven by `scheduleClipboardTimer`'s
        // `Timer.scheduledTimer`, which schedules on the current run loop —
        // the main one. `assumeIsolated` states that rather than assuming it
        // silently, and traps at this line if it ever stops holding.
        MainActor.assumeIsolated {
            let tools = ClipboardToolsManager.shared
            if let raw = NSPasteboard.general.string(forType: .string) {
                // Rewriting bumps the change count and registers the new one as
                // self-generated, so this poll files the cleaned value and the
                // next poll ignores the write.
                _ = tools.cleanURLIfNeeded(raw)
            }
            // Arms the auto-clear countdown. No-op unless that feature is on.
            tools.noteClipboardChanged()
        }

        // URL cleaning and auto-clear can need the watcher independently of
        // history, including while the utility clipboard owns history.
        guard !isCapturePaused, currentChangeCount != historyBaseline,
              let ticket = historyTicket(),
              var clipboardItem = getCurrentClipboardItem() else { return }
        guard acceptsHistoryTicket(ticket) else {
            if let name = clipboardItem.imageFileName {
                try? FileManager.default.removeItem(at: Self.clipboardDataDirectory.appendingPathComponent(name))
            }
            return
        }
        clipboardItem.sourceAppName = source?.localizedName
        clipboardItem.sourceBundleIdentifier = source?.bundleIdentifier
        if !(clipboardHistory + pinnedItems).contains(where: { isSameContent($0, clipboardItem) }) {
            addToHistory(clipboardItem)
        } else if let name = clipboardItem.imageFileName {
            try? FileManager.default.removeItem(at: Self.clipboardDataDirectory.appendingPathComponent(name))
        }
    }
    
    private func getCurrentClipboardItem() -> ClipboardItem? {
        let pasteboard = NSPasteboard.general
        
        // Step 1: Check what types are available
        let hasFileURLs = pasteboard.canReadObject(forClasses: [NSURL.self], options: nil)
        let hasImageData = pasteboard.data(forType: .png) != nil || 
                          pasteboard.data(forType: .tiff) != nil || 
                          pasteboard.data(forType: NSPasteboard.PasteboardType("public.jpeg")) != nil
        
        // Step 2: Smart detection based on context
        
        // Priority 1: If there are file URLs AND the files are actual image files, treat as image files (from Finder)
        if hasFileURLs {
            if let fileURLs = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] {
                let realFileURLs = fileURLs.filter { url in
                    return url.isFileURL && 
                           !url.path.contains("/.file/id=") && 
                           !url.path.contains("/tmp/") && 
                           !url.path.hasPrefix("/private/var/") && 
                           !url.path.contains("/ClipboardViewer") && 
                           FileManager.default.fileExists(atPath: url.path)
                }
                
                if !realFileURLs.isEmpty {
                    // Check if these are image files - if so, try to load the actual image data
                    let imageExtensions = ["jpg", "jpeg", "png", "gif", "bmp", "tiff", "tif", "webp", "heic", "heif"]
                    let imageFiles = realFileURLs.filter { url in
                        imageExtensions.contains(url.pathExtension.lowercased())
                    }
                    
                    // If we have image files from Finder, load the actual image data
                    if !imageFiles.isEmpty, let firstImageURL = imageFiles.first {
                        if let imageData = try? Data(contentsOf: firstImageURL) {
                            return ClipboardItem(imageData: imageData)
                        }
                    }
                    
                    // Otherwise, treat as file(s)
                    let urlStrings = realFileURLs.map { $0.absoluteString }
                    return ClipboardItem(fileURLs: urlStrings)
                }
            }
        }
        
        // Priority 2: If there's ONLY image data without file URLs (screenshots, direct image paste)
        if hasImageData && !hasFileURLs {
            if let imageData = pasteboard.data(forType: .png) {
                return ClipboardItem(imageData: imageData)
            } else if let imageData = pasteboard.data(forType: .tiff) {
                return ClipboardItem(imageData: imageData)
            } else if let imageData = pasteboard.data(forType: NSPasteboard.PasteboardType("public.jpeg")) {
                return ClipboardItem(imageData: imageData)
            }
        }
        
        // Priority 3: Plain text (including copied text)
        if let string = pasteboard.string(forType: .string), !string.isEmpty {
            // Determine if it's a URL
            if string.hasPrefix("http://") || string.hasPrefix("https://") {
                return ClipboardItem(stringData: string, type: .url)
            }
            return ClipboardItem(stringData: string, type: .text)
        }
        
        // Priority 4: RTF
        if let rtfData = pasteboard.data(forType: .rtf),
           let rtfString = NSAttributedString(rtf: rtfData, documentAttributes: nil)?.string, !rtfString.isEmpty {
            return ClipboardItem(rtfData: rtfData, plainText: rtfString)
        }
        
        // Priority 5: If we have image data WITH file URLs (document thumbnails), 
        // this is likely a document with a preview - ignore the thumbnail and treat as unknown
        if hasImageData && hasFileURLs {
            // This is likely a document with a thumbnail preview - we don't want the thumbnail
            return nil
        }
        
        // Priority 6: URL strings
        if let url = pasteboard.string(forType: .URL) {
            return ClipboardItem(stringData: url, type: .url)
        }
        
        return nil
    }
    
    private func addToHistory(_ item: ClipboardItem) {
        // The poll already runs on main. Commit within this poll so a queued
        // insertion cannot outlive the history session that read the item.
        clipboardHistory.insert(item, at: 0)
        lastCopiedItemDate = item.timestamp
        let limit = maxHistoryItems
        for oldItem in clipboardHistory.dropFirst(limit) {
            if let fileName = oldItem.imageFileName, ClipboardCapturePolicy.safeImageName(fileName) {
                let fileURL = Self.clipboardDataDirectory.appendingPathComponent(fileName)
                try? FileManager.default.removeItem(at: fileURL)
            }
        }
        if clipboardHistory.count > limit {
            clipboardHistory = Array(clipboardHistory.prefix(limit))
        }
        saveHistoryToDefaults()
    }
    
    // Helper to compare clipboard items for duplicates
    func isSameContent(_ item1: ClipboardItem, _ item2: ClipboardItem) -> Bool {
        if item1.type != item2.type { return false }
        
        switch item1.type {
        case .text, .url, .unknown:
            return item1.stringData == item2.stringData
        case .image:
            // For images, compare the actual data if both are available
            let data1 = item1.getImageData()
            let data2 = item2.getImageData()
            return data1 == data2
        case .file:
            return item1.fileURLs == item2.fileURLs
        case .rtf:
            return item1.stringData == item2.stringData && item1.rtfData == item2.rtfData
        }
    }
    
    // Clean up old image files that are no longer referenced
    func cleanupOldFiles() {
        guard historyTicket() != nil else { return }
        guard let files = try? FileManager.default.contentsOfDirectory(at: ClipboardManager.clipboardDataDirectory, includingPropertiesForKeys: nil) else { return }
        
        let referencedFiles = Set((clipboardHistory + pinnedItems).compactMap { $0.imageFileName })
        
        for file in files where file.lastPathComponent.hasPrefix("clipboard_image_")
            && file.pathExtension == "png" && !referencedFiles.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }
    
    // MARK: - Persistence
    
    func saveHistoryToDefaults() {
        guard historyTicket() != nil else { return }
        if let encoded = try? JSONEncoder().encode(clipboardHistory) {
            UserDefaults.standard.set(encoded, forKey: "ClipboardHistory")
        }
        scheduleExpiry()
    }
    
    func savePinnedItemsToDefaults() {
        guard historyTicket() != nil else { return }
        if let encoded = try? JSONEncoder().encode(pinnedItems) {
            UserDefaults.standard.set(encoded, forKey: "ClipboardPinnedItems")
        }
    }
    
    private func loadHistoryFromDefaults() -> Bool {
        func read(_ key: String) throws -> [ClipboardItem] {
            guard let stored = UserDefaults.standard.object(forKey: key) else { return [] }
            guard let data = stored as? Data else { throw CocoaError(.fileReadCorruptFile) }
            return try JSONDecoder().decode([ClipboardItem].self, from: data)
        }
        do {
            let history = try read("ClipboardHistory")
            let pins = try read("ClipboardPinnedItems")
            clipboardHistory = history
            pinnedItems = pins
            workflowMessage = nil
            return true
        } catch {
            workflowMessage = "Saved clipboard history could not be loaded. Its files were kept."
            return false
        }
    }
}
