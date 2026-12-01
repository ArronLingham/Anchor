// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import AVFoundation
import Carbon.HIToolbox
import ImageIO
import SwiftUI

enum RecentCaptureRecordingOpen {
    /// The scheduler is injectable so a queued open can be held in a test
    /// while feature ownership changes.
    static func schedule(whileAllowed: @escaping () -> Bool,
                         schedule: (@escaping () -> Void) -> Void,
                         open: @escaping () -> Void) {
        guard whileAllowed() else { return }
        schedule {
            guard whileAllowed() else { return }
            open()
        }
    }
}

/// A bounded, on-demand list of captures. Screenshots live in this cache so
/// copy-only captures can return after their preview closes. Recordings keep
/// only their file path and a small thumbnail, never a second video copy.
final class RecentCaptureService: ObservableObject {
    private static let serviceSlot = FeatureServiceSlot<RecentCaptureService>([.screenRecorder, .screenshot], make: { RecentCaptureService() }, onDisable: { $0.releaseResources() })
    private static let openGate = ClipboardPresentationGate()
    private static var isAvailable: Bool {
        AppFeature.screenshot.isAvailable || AppFeature.screenRecorder.isAvailable
    }
    static var shared: RecentCaptureService { serviceSlot.value }
    static var existing: RecentCaptureService? { serviceSlot.existing }

    @discardableResult
    func releaseResources() -> Bool {
        suspend()
        panel?.contentViewController = nil
        panel = nil
        thumbnailCache.removeAllObjects()
        entries = []
        // Drain existing writes before giving up ownership of their service.
        return queue.sync {
            guard !store.loadIfNeeded() || store.persist() else { return false }
            store.unload()
            return true
        }
    }


    @Published private(set) var entries: [RecentCaptureEntry] = []
    @Published private(set) var shortcutRegistrationFailed = false

    private let manager = FileManager.default
    private let directoryOverride: URL?
    private let persistOverride: ((RecentCaptureStore) -> Bool)?
    private let hotkey = QuickToolHotkey()
    private let queue = DispatchQueue(label: "com.vorssaint.utils.recent-captures",
                                      qos: .utility)
    private let generationLock = NSLock()
    private let thumbnailCache = NSCache<NSString, NSImage>()
    private lazy var store = RecentCaptureStore(directoryURL: root)
    private var clearGeneration = 0
    private var panel: NSPanel?
    private var panelKeyMonitor: Any?
    private var panelLocalClickMonitor: Any?
    private var panelGlobalClickMonitor: Any?
    private var panelActivationObserver: NSObjectProtocol?

    init(directoryOverride: URL? = nil, loadOnInit: Bool = true,
         persistOverride: ((RecentCaptureStore) -> Bool)? = nil) {
        self.directoryOverride = directoryOverride
        self.persistOverride = persistOverride
        thumbnailCache.countLimit = ScreenshotSupport.recentCaptureLimit
        hotkey.onPress = { [weak self] in self?.showHistoryWindow() }
        if loadOnInit { reload() }
    }

    func syncWithPreferences() {
        UtilityWorkspace.shared.prepareOwnership()
        let available = Self.isAvailable
        Self.openGate.update(available: available)
        let enabled = available
            && UtilityPreferences.standard.bool(forKey: DefaultsKey.recentCapturesShortcutEnabled)
        let shortcut = GlobalShortcut.saved(for: DefaultsKey.recentCapturesShortcut,
                                            fallback: .recentCapturesDefault)
        shortcutRegistrationFailed = !hotkey.sync(enabled: enabled, shortcut: shortcut,
                                                  storageKey: DefaultsKey.recentCapturesShortcut)
        if !available { hideHistoryWindow() }
    }

    func suspend() {
        Self.openGate.update(available: false)
        hotkey.unregister()
        hideHistoryWindow()
    }

    // MARK: - History palette

    func showHistoryWindow() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.showHistoryWindow() }
            return
        }
        guard AppFeature.screenshot.isAvailable || AppFeature.screenRecorder.isAvailable else {
            return
        }
        guard FeatureRuntime.shared.canStartProtectedOperation else { return }
        let anchor = NSApp.keyWindow?.isVisible == true ? NSApp.keyWindow : nil
        let panel = ensurePanel()
        reload()
        position(panel, over: anchor)
        installPanelMonitors(for: panel)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.makeKey()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 1
        }
    }

    func hideHistoryWindow() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.hideHistoryWindow() }
            return
        }
        removePanelMonitors()
        panel?.orderOut(nil)
    }

    private final class KeyableHistoryPanel: OverlayPanel {
        override var canBecomeKey: Bool { true }
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let panel = KeyableHistoryPanel(
            contentRect: NSRect(x: 0, y: 0, width: 468, height: 360),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false)
        panel.title = FeatureStrings.recentCaptures(L10n.shared.language).title
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        // The palette is summoned from other apps. A panel that hides on deactivate
        // stays off screen until this app activates, so it would appear late.
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let host = NSHostingController(rootView: RecentCapturesWindowView(
            onClose: { [weak self] in self?.hideHistoryWindow() }))
        host.sizingOptions = .preferredContentSize
        panel.contentViewController = host
        self.panel = panel
        return panel
    }

    private func position(_ panel: NSPanel, over anchor: NSWindow?) {
        panel.contentViewController?.view.layoutSubtreeIfNeeded()
        let size = panel.contentViewController?.view.fittingSize
            ?? NSSize(width: 468, height: 360)
        let screen = anchor?.screen?.visibleFrame ?? NSScreen.pointerVisibleFrame
        let center = anchor.map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) }
            ?? CGPoint(x: screen.midX, y: screen.midY)
        let x = min(max(center.x - size.width / 2, screen.minX + 16),
                    screen.maxX - size.width - 16)
        let y = min(max(center.y - size.height / 2, screen.minY + 16),
                    screen.maxY - size.height - 16)
        panel.setFrame(NSRect(origin: CGPoint(x: x, y: y), size: size),
                       display: true,
                       animate: false)
    }

    private func refreshPanelLayout() {
        guard let panel, panel.isVisible else { return }
        panel.contentViewController?.view.layoutSubtreeIfNeeded()
        let size = panel.contentViewController?.view.fittingSize ?? panel.frame.size
        let screen = panel.screen?.visibleFrame ?? NSScreen.pointerVisibleFrame
        var frame = panel.frame
        frame.origin.y = min(max(frame.maxY - size.height, screen.minY + 16),
                             screen.maxY - size.height - 16)
        frame.origin.x = min(max(frame.origin.x, screen.minX + 16),
                             screen.maxX - size.width - 16)
        frame.size = size
        panel.setFrame(frame, display: true, animate: false)
    }

    private func installPanelMonitors(for panel: NSPanel) {
        removePanelMonitors()
        panelKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) {
            [weak self, weak panel] event in
            guard event.window === panel else { return event }
            if Int(event.keyCode) == kVK_Escape {
                self?.hideHistoryWindow()
                return nil
            }
            return event
        }
        panelLocalClickMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]) { [weak self, weak panel] event in
                if event.window !== panel { self?.hideHistoryWindow() }
                return event
            }
        panelGlobalClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                self?.hideHistoryWindow()
            }
        panelActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main) { [weak self] notification in
                guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey]
                    as? NSRunningApplication,
                      app.bundleIdentifier != Bundle.main.bundleIdentifier,
                      app.bundleIdentifier != AssistiveKeyboard.bundleID
                else { return }
                self?.hideHistoryWindow()
            }
    }

    private func removePanelMonitors() {
        if let panelKeyMonitor { NSEvent.removeMonitor(panelKeyMonitor) }
        if let panelLocalClickMonitor { NSEvent.removeMonitor(panelLocalClickMonitor) }
        if let panelGlobalClickMonitor { NSEvent.removeMonitor(panelGlobalClickMonitor) }
        if let panelActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(panelActivationObserver)
        }
        panelKeyMonitor = nil
        panelLocalClickMonitor = nil
        panelGlobalClickMonitor = nil
        panelActivationObserver = nil
    }

    private var root: URL? {
        if let directoryOverride { return directoryOverride }
        guard let base = manager.urls(for: .cachesDirectory, in: .userDomainMask).first,
              let bundleID = Bundle.main.bundleIdentifier
        else { return nil }
        return base
            .appendingPathComponent(bundleID, isDirectory: true)
            .appendingPathComponent("RecentCaptures", isDirectory: true)
    }

    func reload() {
        queue.async { [weak self] in
            guard let self else { return }
            guard self.store.loadIfNeeded() else { return }
            self.pruneMissingEntries()
            self.store.persist()
            self.publish()
        }
    }

    func recordScreenshot(_ capture: ScreenshotSelectionController.Capture, id: UUID = UUID(),
                          completion: @escaping (Bool) -> Void) {
        let screenshotName = "\(id.uuidString).png"
        let thumbnailName = "\(id.uuidString)-thumbnail.png"
        let entry = RecentCaptureEntry(
            id: id,
            kind: .screenshot,
            createdAt: Date(),
            screenshotName: screenshotName,
            recordingPath: nil,
            thumbnailName: thumbnailName,
            scale: Double(capture.scale),
            anchorX: Double(capture.anchorRect.origin.x),
            anchorY: Double(capture.anchorRect.origin.y),
            anchorWidth: Double(capture.anchorRect.width),
            anchorHeight: Double(capture.anchorRect.height))
        let image = capture.image
        let scale = capture.scale

        queue.async { [self] in
            let success: Bool = {
                guard let root = self.root, self.store.loadIfNeeded() else { return false }
                do {
                    guard let full = ScreenshotRenderer.pngData(from: image, scale: scale),
                          let smallImage = Self.thumbnail(from: image),
                          let small = ScreenshotRenderer.pngData(from: smallImage, scale: 1)
                    else { return false }
                    try RecentCaptureStore.write(full, to: root.appendingPathComponent(screenshotName))
                    do {
                        try RecentCaptureStore.write(small, to: root.appendingPathComponent(thumbnailName))
                    } catch {
                        try? self.manager.removeItem(at: root.appendingPathComponent(screenshotName))
                        try? self.manager.removeItem(at: root.appendingPathComponent(thumbnailName))
                        throw error
                    }
                    return self.prepend(entry, restoreOnFailure: true)
                } catch {
                    return false
                }
            }()
            DispatchQueue.main.async { completion(success) }
        }
    }

    func recordRecording(at url: URL) {
        guard RecentCaptureStore.isRegularFile(url) else { return }
        let id = UUID()
        let thumbnailName = "\(id.uuidString)-thumbnail.png"
        let createdAt = Date()
        let generation = currentClearGeneration()

        Task { @MainActor [weak self] in
            let thumbnail = await Self.recordingThumbnail(at: url)
            self?.storeRecording(at: url, id: id, createdAt: createdAt,
                                 thumbnailName: thumbnailName, thumbnail: thumbnail,
                                 generation: generation)
        }
    }

    private func storeRecording(at url: URL,
                                id: UUID,
                                createdAt: Date,
                                thumbnailName: String,
                                thumbnail: CGImage?,
                                generation: Int) {
        queue.async { [weak self] in
            guard let self, self.currentClearGeneration() == generation,
                  let root = self.root, RecentCaptureStore.isRegularFile(url) else { return }
            guard self.store.loadIfNeeded() else { return }
            var storedThumbnail: String?
            if let thumbnail,
               let data = ScreenshotRenderer.pngData(from: thumbnail, scale: 1),
               (try? RecentCaptureStore.write(data, to: root.appendingPathComponent(thumbnailName))) != nil {
                storedThumbnail = thumbnailName
            }
            guard self.currentClearGeneration() == generation else {
                if let storedThumbnail {
                    try? self.manager.removeItem(
                        at: root.appendingPathComponent(storedThumbnail))
                }
                return
            }
            let entry = RecentCaptureEntry(
                id: id,
                kind: .recording,
                createdAt: createdAt,
                screenshotName: nil,
                recordingPath: url.standardizedFileURL.path,
                thumbnailName: storedThumbnail,
                scale: nil,
                anchorX: nil,
                anchorY: nil,
                anchorWidth: nil,
                anchorHeight: nil)
            self.prepend(entry)
        }
    }

    func remove(_ entry: RecentCaptureEntry) {
        remove(entry, whileAllowed: { true })
    }

    private func remove(_ entry: RecentCaptureEntry, whileAllowed: @escaping () -> Bool) {
        queue.async { [weak self] in
            guard let self, whileAllowed() else { return }
            guard self.store.loadIfNeeded(), whileAllowed() else { return }
            guard self.store.entries.contains(where: { $0.id == entry.id }) else { return }
            self.store.entries.removeAll { $0.id == entry.id }
            self.store.persist()
            self.publish()
        }
    }

    /// Runs after any earlier capture write on the same queue. A failed index
    /// update restores the previous entries and leaves their files untouched.
    func removeScreenshot(id: UUID, completion: @escaping (Bool) -> Void) {
        queue.async { [self] in
            let success: Bool = {
                guard store.loadIfNeeded() else { return false }
                let previous = store.entries
                store.entries.removeAll { $0.id == id && $0.kind == .screenshot }
                guard persistOverride?(store) ?? store.persist() else {
                    store.restoreAfterFailedWrite(previous)
                    return false
                }
                publish()
                return true
            }()
            DispatchQueue.main.async { completion(success) }
        }
    }

    func clear() {
        generationLock.lock()
        clearGeneration &+= 1
        generationLock.unlock()
        queue.async { [weak self] in
            guard let self else { return }
            guard self.store.loadIfNeeded() else { return }
            self.store.entries.removeAll()
            self.store.persist()
            self.thumbnailCache.removeAllObjects()
            self.publish()
        }
    }

    func thumbnail(for entry: RecentCaptureEntry) -> NSImage? {
        guard let name = entry.thumbnailName, Self.isSafeName(name), let root else { return nil }
        let key = name as NSString
        if let cached = thumbnailCache.object(forKey: key) { return cached }
        guard let image = NSImage(contentsOf: root.appendingPathComponent(name)) else { return nil }
        thumbnailCache.setObject(image, forKey: key)
        return image
    }

    func open(_ entry: RecentCaptureEntry) {
        switch entry.kind {
        case .screenshot:
            guard let ticket = ScreenshotService.restorationTicket() else { return }
            hideHistoryWindow()
            restoreScreenshot(entry, ticket: ticket)
        case .recording:
            guard let ticket = Self.openGate.capture(currentlyAvailable: Self.isAvailable) else { return }
            let whileAllowed = {
                FeatureRuntime.shared.canStartProtectedOperation
                    && Self.openGate.accepts(ticket, currentlyAvailable: Self.isAvailable)
            }
            guard whileAllowed() else { return }
            hideHistoryWindow()
            guard let url = entry.recordingURL, RecentCaptureStore.isRegularFile(url) else {
                guard whileAllowed() else { return }
                remove(entry, whileAllowed: whileAllowed)
                NSSound.beep()
                return
            }
            guard whileAllowed() else { return }
            appDelegate()?.closePopover()
            RecentCaptureRecordingOpen.schedule(
                whileAllowed: whileAllowed,
                schedule: { action in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: action)
                },
                open: { NSWorkspace.shared.open(url) })
        }
    }

    private func restoreScreenshot(_ entry: RecentCaptureEntry, ticket: UUID) {
        queue.async { [weak self] in
            guard ScreenshotService.acceptsRestoration(ticket) else { return }
            guard let self, let capture = self.loadScreenshot(entry) else {
                DispatchQueue.main.async { [weak self] in
                    guard ScreenshotService.acceptsRestoration(ticket) else { return }
                    self?.remove(entry)
                    NSSound.beep()
                }
                return
            }
            DispatchQueue.main.async {
                guard ScreenshotService.acceptsRestoration(ticket) else { return }
                appDelegate()?.closePopover()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                    guard ScreenshotService.acceptsRestoration(ticket) else { return }
                    ScreenshotService.shared.restorePreview(capture, historyID: entry.id)
                }
            }
        }
    }

    private func loadScreenshot(_ entry: RecentCaptureEntry)
        -> ScreenshotSelectionController.Capture? {
        guard entry.kind == .screenshot,
              let name = entry.screenshotName,
              Self.isSafeName(name),
              let root,
              let scale = entry.scale,
              scale.isFinite, scale > 0,
              let source = CGImageSourceCreateWithURL(
                root.appendingPathComponent(name) as CFURL,
                [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateImageAtIndex(
                source, 0,
                [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else { return nil }
        let anchor = CGRect(
            x: entry.anchorX ?? 0,
            y: entry.anchorY ?? 0,
            width: entry.anchorWidth ?? 0,
            height: entry.anchorHeight ?? 0)
        return ScreenshotSelectionController.Capture(
            image: image, scale: CGFloat(scale), anchorRect: anchor)
    }

    private func pruneMissingEntries() {
        var kept: [RecentCaptureEntry] = []
        for entry in store.entries where entryExists(entry) {
            kept.append(entry)
        }
        let keepIDs = cappedIDs(for: kept)
        store.entries = kept.filter { keepIDs.contains($0.id) }
    }

    @discardableResult
    private func prepend(_ entry: RecentCaptureEntry, restoreOnFailure: Bool = false) -> Bool {
        let previousEntries = store.entries
        if let path = entry.recordingPath,
           let previous = store.entries.first(where: { $0.recordingPath == path }) {
            store.entries.removeAll { $0.id == previous.id }
        }
        store.entries.append(entry)
        store.entries.sort { $0.createdAt > $1.createdAt }
        let keepIDs = cappedIDs(for: store.entries)
        store.entries.removeAll { !keepIDs.contains($0.id) }
        let persisted = persistOverride?(store) ?? store.persist()
        if !persisted && restoreOnFailure {
            // Do not retry a capture the user may subsequently discard. The
            // files stay intact until the restored index is committed.
            store.restoreAfterFailedWrite(previousEntries)
        }
        publish()
        return persisted && store.entries.contains { $0.id == entry.id }
    }

    private func entryExists(_ entry: RecentCaptureEntry) -> Bool {
        switch entry.kind {
        case .screenshot:
            guard let name = entry.screenshotName, Self.isSafeName(name), let root else { return false }
            return RecentCaptureStore.isRegularFile(root.appendingPathComponent(name))
        case .recording:
            guard let url = entry.recordingURL else { return false }
            return RecentCaptureStore.isRegularFile(url)
        }
    }

    private func cappedIDs(for entries: [RecentCaptureEntry]) -> Set<UUID> {
        var screenshotBytes: [UUID: Int64] = [:]
        if let root {
            for entry in entries where entry.kind == .screenshot {
                guard let name = entry.screenshotName, Self.isSafeName(name),
                      let size = try? root.appendingPathComponent(name).resourceValues(
                        forKeys: [.fileSizeKey]).fileSize
                else { continue }
                screenshotBytes[entry.id] = Int64(size)
            }
        }
        return Set(ScreenshotSupport.cappedRecentCaptureIDs(
            entries.map(\.id), screenshotBytes: screenshotBytes))
    }

    func prepareForDisable() -> Bool {
        queue.sync { !store.loadIfNeeded() || store.persist() }
    }

    private func publish() {
        let value = store.entries
        DispatchQueue.main.async { [weak self] in
            guard AppFeature.screenshot.isAvailable || AppFeature.screenRecorder.isAvailable else { return }
            self?.entries = value
            DispatchQueue.main.async { [weak self] in self?.refreshPanelLayout() }
        }
    }

    private func currentClearGeneration() -> Int {
        generationLock.lock()
        defer { generationLock.unlock() }
        return clearGeneration
    }

    private static func isSafeName(_ name: String) -> Bool {
        !name.isEmpty && name == URL(fileURLWithPath: name).lastPathComponent
    }

    private static func thumbnail(from image: CGImage) -> CGImage? {
        let maximum = CGFloat(360)
        let longest = CGFloat(max(image.width, image.height))
        let factor = min(1, maximum / max(1, longest))
        let width = max(1, Int((CGFloat(image.width) * factor).rounded()))
        let height = max(1, Int((CGFloat(image.height) * factor).rounded()))
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil,
                                      width: width,
                                      height: height,
                                      bitsPerComponent: 8,
                                      bytesPerRow: 0,
                                      space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    private static func recordingThumbnail(at url: URL) async -> CGImage? {
        if url.pathExtension.lowercased() == "gif" {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 360,
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 360, height: 360)
        return try? await generator.image(at: .zero).image
    }
}
