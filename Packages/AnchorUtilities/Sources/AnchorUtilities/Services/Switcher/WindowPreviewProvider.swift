// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import CoreGraphics
import CoreImage
import Darwin
import Foundation
import ScreenCaptureKit

/// Captures window thumbnails for the switcher with ScreenCaptureKit.
///
/// Thumbnails live only in this in-memory cache: stale images make cards
/// appear instantly on the next invocation while fresh captures stream in.
/// Without Screen Recording permission the provider stays silent and the
/// switcher falls back to app icons.
final class WindowPreviewProvider {
    static let shared: WindowPreviewProvider = {
        let provider = WindowPreviewProvider()
        existing = provider
        return provider
    }()
    private(set) static weak var existing: WindowPreviewProvider?

    enum Owner: Hashable {
        case switcher, dockHover, dockPin(UUID)

        var requestsPreviews: Bool {
            let preferences = UtilityPreferences.standard
            switch self {
            case .switcher:
                return AppFeature.switcher.isAvailable && preferences.bool(forKey: DefaultsKey.switcherEnabled)
                    && SwitcherSupport.capturesPreviews(simpleMode: preferences.bool(forKey: DefaultsKey.switcherSimpleMode))
            case .dockHover, .dockPin:
                return AppFeature.dockPreview.isAvailable && preferences.bool(forKey: DefaultsKey.dockPreviewEnabled)
            }
        }
    }

    private struct Capture {
        let id: UUID
        let targets: [PreviewTarget]
        let task: Task<Void, Never>
    }

    /// Longest thumbnail edge, in pixels (2x for Retina sharpness).
    private static let defaultMaxPixelSize: CGFloat = 640

    private var cache: [CGWindowID: CGImage] = [:]
    private var lastTouched: [CGWindowID: TimeInterval] = [:]
    private var cacheBytes = 0
    private static let cacheLimit = 48
    /// Upper bound on the bytes the thumbnail cache may hold; the count limit
    /// alone would allow ~160 MB of big-window thumbnails.
    private static let cacheByteBudget = 64 * 1024 * 1024
    // Visibility outlives capture completion. Every visible surface gets
    // its own request and contributes to the shared cache's retention.
    private var activeWindowIDs: [Owner: Set<CGWindowID>] = [:]
    private var captures: [Owner: Capture] = [:]
    private var warmTask: Task<Void, Never>?
    private var activationToken: NSObjectProtocol?
    private var activationID: UUID?
    private var warmWork: DispatchWorkItem?
    private var warmRequest: WarmRequest?
    private var pressureSource: DispatchSourceMemoryPressure?
    private var pressureID: UUID?

    private init() {}

    deinit {
        pressureSource?.cancel()
    }

    func cachedPreview(for windowID: CGWindowID) -> CGImage? {
        if cache[windowID] != nil {
            lastTouched[windowID] = ProcessInfo.processInfo.systemUptime
        }
        return cache[windowID]
    }

    func keepPreviews(for owner: Owner, items: [SwitcherItem]) {
        activeWindowIDs[owner] = Set(items.compactMap(\.previewWindowID))
    }

    func updateRetainedWindows(for owner: Owner, items: [SwitcherItem]) {
        guard activeWindowIDs[owner] != nil else { return }
        keepPreviews(for: owner, items: items)
    }

    /// Refreshes thumbnails for the previewable `items`, invoking `onUpdate`
    /// on the main thread as each capture lands. Earlier entries are captured
    /// first, so pass items in display order. Tab entries share their host
    /// window's capture, so each backing window is captured once.
    func refreshPreviews(for items: [SwitcherItem], owner: Owner,
                         maxPixelSize: CGFloat = defaultMaxPixelSize,
                         excludedAppsKey: String,
                         coalesce: Bool = false,
                         onUpdate: @escaping (CGWindowID, CGImage) -> Void) {
        guard owner.requestsPreviews else {
            close(owner)
            return
        }
        keepPreviews(for: owner, items: items)
        guard Permissions.shared.screenRecording,
              !Self.captureIsPaused(excludedAppsKey: excludedAppsKey) else {
            cancelCapture(for: owner)
            return
        }

        var seen = Set<CGWindowID>()
        let targets: [PreviewTarget] = items.compactMap { item in
            guard let id = item.previewWindowID, !seen.contains(id) else { return nil }
            seen.insert(id)
            return PreviewTarget(id: id,
                                 pid: item.windowOwnerPID,
                                 title: item.title,
                                 appName: item.appName,
                                 frame: item.frame,
                                 isMinimized: item.isMinimized)
        }

        if coalesce, captures[owner]?.targets == targets { return }
        cancelCapture(for: owner)
        guard !targets.isEmpty else { return }
        // Never prune to the caller's subset: Dock preview refreshes a single
        // app through this same provider, and under Stage Manager a parked
        // window cannot be recaptured — an evicted preview is gone until that
        // window becomes active again. Drop only windows that no longer exist,
        // then bound memory by dropping the least recently used extras.
        pruneCache()

        let id = UUID()
        let task = Task(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            defer {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.captures[owner]?.id == id else { return }
                    self.captures.removeValue(forKey: owner)
                }
            }
            // Primary path: window-server captures are synchronous, full
            // resolution and cover minimized/other-Space windows. Verified on
            // macOS 27: for windows parked in the Stage Manager strip EVERY
            // capture API returns the strip's small tilted artwork instead of
            // the window content, so captures are classified and rejected ones
            // keep the previous good thumbnail (or the app-icon fallback);
            // thumbnails heal as windows become active again. The SCK path
            // below is the fallback for when the private call is unavailable.
            var pending: [PreviewTarget] = []
            for target in targets {
                guard await MainActor.run(body: { self.accepts(owner, id: id, excludedAppsKey: excludedAppsKey) })
                else { return }
                guard await MainActor.run(body: { self.activeWindowIDs[owner]?.contains(target.id) == true })
                else { continue }
                let capturedImage = await Self.captureViaWindowServer(target.id)
                guard !Task.isCancelled else { return }
                guard let image = capturedImage else {
                    pending.append(target)
                    continue
                }
                if let grid = SwitcherSupport.alphaGrid(of: image),
                   SwitcherSupport.captureLooksTransformed(alphaGrid: grid) {
                    // Never show the tilted strip artwork. When nothing better
                    // is cached, an upright rectified version stands in until
                    // the window becomes active and a clean capture replaces it.
                    let needsPreview = await MainActor.run { !Task.isCancelled && self.cache[target.id] == nil }
                    guard needsPreview else { continue }
                    if let rectified = Self.rectifiedStripCapture(image) {
                        let copy = Self.bitmapCopy(rectified)
                        await MainActor.run {
                            guard self.accepts(owner, id: id, excludedAppsKey: excludedAppsKey, windowID: target.id),
                                  self.cache[target.id] == nil else { return }
                            self.store(copy, for: target.id)
                            onUpdate(target.id, copy)
                        }
                    }
                    continue
                }
                if !target.isMinimized,
                   !SwitcherSupport.captureCoversWindow(imageWidth: image.width,
                                                        imageHeight: image.height,
                                                        windowSize: target.frame.size) {
                    // Only a slice of the window came back: the window server
                    // clips a capture to the part of the window that is inside
                    // a display, so a window hanging over a screen edge would
                    // show as a thin band. The fallback below returns the whole
                    // window wherever it sits. Minimized windows are exempt:
                    // their listed size can be a placeholder, and their capture
                    // is the last full one the window server kept.
                    pending.append(target)
                    continue
                }
                let scaled = Self.bitmapCopy(image, maxPixelSize: maxPixelSize)
                await MainActor.run {
                    guard self.accepts(owner, id: id, excludedAppsKey: excludedAppsKey, windowID: target.id) else { return }
                    self.store(scaled, for: target.id)
                    onUpdate(target.id, scaled)
                }
            }
            guard !pending.isEmpty else { return }

            guard await MainActor.run(body: { self.accepts(owner, id: id, excludedAppsKey: excludedAppsKey) })
            else { return }

            guard let content: SCShareableContent = await self.captureFallback(
                owner: owner, id: id, excludedAppsKey: excludedAppsKey,
                operation: { finish in
                    SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { content, _ in
                        finish(content)
                    }
                }
            ) else { return }
            let scWindows = Dictionary(content.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })

            for target in pending {
                guard await MainActor.run(body: { self.accepts(owner, id: id, excludedAppsKey: excludedAppsKey) })
                else { return }
                guard let scWindow = scWindows[target.id]
                    ?? Self.bestWindowMatch(for: target, in: content.windows) else { continue }

                // Size the buffer from the window that was matched, not from the
                // listed entry: a stale or placeholder size with a different
                // shape would leave the window scaled into a corner of the
                // buffer with padding around it, which reads as a thin card.
                let source = scWindow.frame.width > 1 && scWindow.frame.height > 1
                    ? scWindow.frame
                    : target.frame
                let configuration = SCStreamConfiguration()
                let scale = min(1, maxPixelSize / max(source.width, source.height, 1))
                configuration.width = max(1, Int((source.width * scale).rounded()))
                configuration.height = max(1, Int((source.height * scale).rounded()))
                configuration.showsCursor = false

                let filter = SCContentFilter(desktopIndependentWindow: scWindow)
                guard let image: CGImage = await self.captureFallback(
                    owner: owner, id: id, excludedAppsKey: excludedAppsKey, windowID: target.id,
                    operation: { finish in
                        SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) { image, _ in
                            finish(image)
                        }
                    }
                ) else { continue }
                guard !Task.isCancelled else { return }

                // Stage Manager renders strip-parked windows as a small sheared
                // snapshot floating on transparency, and this capture path can
                // return that artwork instead of the window content. Never show
                // it; rectify it as a stand-in when nothing better is cached.
                if let grid = SwitcherSupport.alphaGrid(of: image),
                   SwitcherSupport.captureLooksTransformed(alphaGrid: grid) {
                    let needsPreview = await MainActor.run { !Task.isCancelled && self.cache[target.id] == nil }
                    guard needsPreview else { continue }
                    if let rectified = Self.rectifiedStripCapture(image) {
                        let copy = Self.bitmapCopy(rectified)
                        await MainActor.run {
                            guard self.accepts(owner, id: id, excludedAppsKey: excludedAppsKey, windowID: target.id),
                                  self.cache[target.id] == nil else { return }
                            self.store(copy, for: target.id)
                            onUpdate(target.id, copy)
                        }
                    }
                    continue
                }

                let copy = Self.bitmapCopy(image, maxPixelSize: maxPixelSize)
                await MainActor.run {
                    guard self.accepts(owner, id: id, excludedAppsKey: excludedAppsKey, windowID: target.id) else { return }
                    self.store(copy, for: target.id)
                    onUpdate(target.id, copy)
                }
            }
        }
        captures[owner] = Capture(id: id, targets: targets, task: task)
    }

    private func accepts(_ owner: Owner, id: UUID, excludedAppsKey: String, windowID: CGWindowID? = nil) -> Bool {
        !Task.isCancelled && captures[owner]?.id == id && owner.requestsPreviews
            && (windowID.map { activeWindowIDs[owner]?.contains($0) == true } ?? true)
            && Permissions.shared.screenRecording && !Self.captureIsPaused(excludedAppsKey: excludedAppsKey)
    }

    private static let fallbackCaptures = ScreenCaptureRequestQueue()

    private func captureFallback<Value>(
        owner: Owner, id: UUID, excludedAppsKey: String, windowID: CGWindowID? = nil,
        operation: @escaping (@escaping (Value?) -> Void) -> Void
    ) async -> Value? {
        await Self.fallbackCaptures.capture { [weak self] finish in
            DispatchQueue.main.async {
                guard let self, self.accepts(owner, id: id, excludedAppsKey: excludedAppsKey, windowID: windowID) else {
                    finish(nil)
                    return
                }
                operation(finish)
            }
        }
    }

    // MARK: - Window-server capture

    private typealias CGSConnectionID = UInt32
    private typealias CGSCaptureFunction =
        @convention(c) (CGSConnectionID, UnsafeMutablePointer<UInt32>, UInt32, UInt32) -> Unmanaged<CFArray>?

    /// `CGSHWCaptureWindowList` — resolved at runtime so a future macOS that
    /// drops the symbol degrades to the ScreenCaptureKit path instead of
    /// failing to launch.
    private static let windowServerCapture: CGSCaptureFunction? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGSHWCaptureWindowList")
        else { return nil }
        return unsafeBitCast(symbol, to: CGSCaptureFunction.self)
    }()

    private static let windowServerConnection: CGSConnectionID = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGSMainConnectionID")
        else { return 0 }
        typealias ConnectionFunction = @convention(c) () -> CGSConnectionID
        return unsafeBitCast(symbol, to: ConnectionFunction.self)()
    }()

    /// Best resolution + ignore the global clip shape, so parked, minimized and
    /// other-Space windows come back as their real, untransformed content.
    private static let windowServerCaptureOptions: UInt32 = (1 << 8) | (1 << 11)

    /// Shared by every preview provider and the screenshot tool. Cancelling a
    /// caller must not let another capture overlap its unfinished system call.
    private static let windowServerCaptures = WindowServerCaptureQueue()

    /// Internal so the screenshot tool can reuse the existing window capture.
    /// Background warming passes `waitingForOtherCaptures: false`: it is
    /// optional work and skips a window rather than queue behind a slow capture.
    static func captureViaWindowServer(_ windowID: CGWindowID,
                                       waitingForOtherCaptures: Bool = true) async -> CGImage? {
        guard windowServerConnection != 0, let capture = windowServerCapture else { return nil }
        return await windowServerCaptures.capture(waitingForOtherCaptures: waitingForOtherCaptures) {
            var id = UInt32(windowID)
            guard let array = capture(windowServerConnection, &id, 1, windowServerCaptureOptions)?
                .takeRetainedValue(),
                CFArrayGetCount(array) > 0,
                let value = CFArrayGetValueAtIndex(array, 0)
            else { return nil }
            let candidate = unsafeBitCast(value, to: CFTypeRef.self)
            guard CFGetTypeID(candidate) == CGImage.typeID else { return nil }
            let image = unsafeBitCast(candidate, to: CGImage.self)
            guard image.width > 1, image.height > 1 else { return nil }
            return image
        }
    }

    private static let rectifyContext = CIContext()

    /// Recovers an upright preview from Stage Manager's tilted strip artwork:
    /// finds the opaque quadrilateral and reverses the perspective transform.
    /// Lower resolution than a real capture, so it is only used when nothing
    /// better is cached, and a clean capture replaces it as soon as the window
    /// becomes active.
    private static func rectifiedStripCapture(_ image: CGImage) -> CGImage? {
        let width = image.width
        let height = image.height
        guard width > 16, height > 16 else { return nil }
        let bytesPerPixel = 4
        var data = [UInt8](repeating: 0, count: width * height * bytesPerPixel)
        let drawn = data.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress,
                                          width: width,
                                          height: height,
                                          bitsPerComponent: 8,
                                          bytesPerRow: width * bytesPerPixel,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
            return true
        }
        guard drawn else { return nil }
        var alpha = [UInt8](repeating: 0, count: width * height)
        for index in 0..<(width * height) {
            alpha[index] = data[index * bytesPerPixel + 3]
        }
        guard let corners = SwitcherSupport.opaqueQuadCorners(alpha: alpha, width: width, height: height)
        else { return nil }

        func vector(_ point: CGPoint) -> CIVector {
            CIVector(x: point.x, y: CGFloat(height - 1) - point.y)
        }
        guard let filter = CIFilter(name: "CIPerspectiveCorrection") else { return nil }
        filter.setValue(CIImage(cgImage: image), forKey: kCIInputImageKey)
        filter.setValue(vector(corners.topLeft), forKey: "inputTopLeft")
        filter.setValue(vector(corners.topRight), forKey: "inputTopRight")
        filter.setValue(vector(corners.bottomRight), forKey: "inputBottomRight")
        filter.setValue(vector(corners.bottomLeft), forKey: "inputBottomLeft")
        guard let corrected = filter.outputImage,
              corrected.extent.width > 16, corrected.extent.height > 16
        else { return nil }

        // The strip artwork holds ~230-320 px for a whole window; a switcher
        // tile displays around 3x that. Lanczos plus a light sharpen keeps the
        // upscale legible where the tile's plain bilinear stretch turns to mush.
        let maxSide = max(corrected.extent.width, corrected.extent.height)
        let upscale = min(3.0, 900.0 / maxSide)
        var output = corrected
        if upscale > 1.05,
           let lanczos = CIFilter(name: "CILanczosScaleTransform"),
           let sharpen = CIFilter(name: "CISharpenLuminance") {
            lanczos.setValue(corrected, forKey: kCIInputImageKey)
            lanczos.setValue(upscale, forKey: kCIInputScaleKey)
            lanczos.setValue(1.0, forKey: kCIInputAspectRatioKey)
            sharpen.setValue(lanczos.outputImage, forKey: kCIInputImageKey)
            sharpen.setValue(0.5, forKey: kCIInputSharpnessKey)
            output = sharpen.outputImage ?? corrected
        }
        guard let rendered = rectifyContext.createCGImage(output, from: output.extent) else { return nil }
        return rendered
    }

    /// Redraws a capture into a bitmap this process owns, downscaling to
    /// `maxPixelSize` when the source is larger. Window-server, SCK and Core
    /// Image captures are surface-backed by the system; caching one directly
    /// would pin that surface (and whatever the OS charges to it) for as long
    /// as the thumbnail lives, so the cache only ever holds plain copies.
    private static func bitmapCopy(_ image: CGImage,
                                   maxPixelSize: CGFloat = .greatestFiniteMagnitude) -> CGImage {
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let scale = min(1, maxPixelSize / max(width, height, 1))
        let scaledWidth = max(1, Int(width * scale))
        let scaledHeight = max(1, Int(height * scale))
        guard let context = CGContext(data: nil,
                                      width: scaledWidth,
                                      height: scaledHeight,
                                      bitsPerComponent: 8,
                                      bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return image }
        context.interpolationQuality = scale < 1 ? .high : .default
        context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(scaledWidth), height: CGFloat(scaledHeight)))
        return context.makeImage() ?? image
    }

    func close(_ owner: Owner) {
        cancelCapture(for: owner)
        activeWindowIDs.removeValue(forKey: owner)
        releaseCacheIfUnused()
    }

    private func cancelCapture(for owner: Owner) {
        captures.removeValue(forKey: owner)?.task.cancel()
    }

    // MARK: - Cache lifetime

    private func pruneCache() {
        guard !cache.isEmpty else { return }
        if let existing = Self.existingWindowIDs() {
            for id in Array(cache.keys) where !existing.contains(id) { evict(id) }
        }
        enforceCacheLimits()
    }

    private func enforceCacheLimits() {
        guard cache.count > Self.cacheLimit || cacheBytes > Self.cacheByteBudget else { return }
        let active = activeWindowIDs.values.reduce(into: Set<CGWindowID>()) { $0.formUnion($1) }
        evictOverflow(keeping: active)
        if cache.count > Self.cacheLimit || cacheBytes > Self.cacheByteBudget {
            // Each panel already holds the thumbnails it displays. The
            // shared cache remains bounded even with many visible panels.
            evictOverflow(keeping: [])
        }
    }

    private func evictOverflow(keeping active: Set<CGWindowID>) {
        let victims = SwitcherSupport.staleCacheVictims(ids: Set(cache.keys),
                                                        active: active,
                                                        lastTouched: lastTouched,
                                                        limit: Self.cacheLimit)
        for id in victims { evict(id) }
        let byteVictims = SwitcherSupport.cacheByteBudgetVictims(
            sizes: cache.mapValues { $0.bytesPerRow * $0.height },
            active: active,
            lastTouched: lastTouched,
            budget: Self.cacheByteBudget)
        for id in byteVictims { evict(id) }
    }

    private func evict(_ id: CGWindowID) {
        if let image = cache.removeValue(forKey: id) {
            cacheBytes -= image.bytesPerRow * image.height
        }
        lastTouched.removeValue(forKey: id)
        if cache.isEmpty { stopObservingMemoryPressure() }
    }

    private func releaseCacheIfUnused() {
        guard activeWindowIDs.isEmpty, !Owner.switcher.requestsPreviews, !Owner.dockHover.requestsPreviews
        else { return }
        clearCache()
    }

    private func clearCache() {
        cache.removeAll()
        lastTouched.removeAll()
        cacheBytes = 0
        stopObservingMemoryPressure()
    }

    private func observeMemoryPressureIfNeeded() {
        guard pressureSource == nil, !cache.isEmpty else { return }
        let id = UUID()
        pressureID = id
        let source = DispatchSource.makeMemoryPressureSource(eventMask: .critical, queue: .main)
        source.setEventHandler { [weak self] in
            guard let self, self.pressureID == id else { return }
            self.clearCache()
        }
        pressureSource = source
        source.resume()
    }

    private func stopObservingMemoryPressure() {
        pressureID = nil
        pressureSource?.cancel()
        pressureSource = nil
    }

    private static func existingWindowIDs() -> Set<CGWindowID>? {
        guard let info = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        return Set(info.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value })
    }

    private func store(_ image: CGImage, for id: CGWindowID) {
        if let previous = cache.updateValue(image, forKey: id) {
            cacheBytes -= previous.bytesPerRow * previous.height
        }
        cacheBytes += image.bytesPerRow * image.height
        lastTouched[id] = ProcessInfo.processInfo.systemUptime
        enforceCacheLimits()
        observeMemoryPressureIfNeeded()
    }

    // MARK: - Opportunistic warming

    /// Windows parked in the Stage Manager strip cannot be captured (every API
    /// returns the strip's tilted artwork), so the cache is warmed the moment
    /// an app becomes active — its windows are capturable right then. By the
    /// time the switcher opens, most tiles have a real last-seen preview even
    /// if their window is parked again.
    func startWarming() {
        guard activationToken == nil else { return }
        let id = UUID()
        activationID = id
        activationToken = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil, queue: .main
        ) { [weak self] note in
            guard let self, self.activationID == id,
                  let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            else { return }
            self.scheduleWarm(pid: app.processIdentifier)
        }
        if let front = NSWorkspace.shared.frontmostApplication {
            scheduleWarm(pid: front.processIdentifier)
        }
    }

    func stopWarming() {
        activationID = nil
        if let activationToken {
            NSWorkspace.shared.notificationCenter.removeObserver(activationToken)
        }
        activationToken = nil
        cancelWarmRequest()
        releaseCacheIfUnused()
    }

    private func cancelWarmRequest() {
        warmWork?.cancel()
        warmWork = nil
        warmRequest?.cancel()
        warmRequest = nil
        warmTask?.cancel()
        warmTask = nil
    }

    private final class WarmRequest: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        var isCancelled: Bool { lock.withLock { cancelled } }
        func cancel() { lock.withLock { cancelled = true } }
    }

    /// The activated app's windows are listed here, off the main thread. A
    /// slow app can hold that Accessibility walk for seconds, which must not
    /// tie up a thread Swift's tasks share.
    private static let warmEnumerationQueue = DispatchQueue(label: "com.vorssaint.preview.warm-enumeration",
                                                            qos: .utility)

    /// Waits for the stage/space transition to settle, then captures the
    /// activated app's windows while the current warm request is admitted.
    private func scheduleWarm(pid: pid_t) {
        // Only the switcher warms, so its own paused apps apply.
        let excludedAppsKey = DefaultsKey.switcherPreviewExcludedApps
        cancelWarmRequest()
        let request = WarmRequest()
        warmRequest = request
        guard acceptsWarm(request, excludedAppsKey: excludedAppsKey) else {
            warmRequest = nil
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.warmRequest === request else { return }
            self.warmWork = nil
            guard self.acceptsWarm(request, excludedAppsKey: excludedAppsKey) else {
                self.warmRequest = nil
                return
            }
            // Taken here, on the main queue, before the task starts.
            let snapshot = WindowEnumerator.snapshot()
            // Detached: this closure runs on the main queue, so a plain Task
            // would inherit the main actor, and the alpha check, the Stage
            // Manager strip rectification and the downscaled copy of every
            // window below would run on the main thread after each activation.
            // The listing itself stays on the warm enumeration queue.
            warmTask = Task.detached(priority: .utility) { [weak self] in
                guard let self else { return }
                defer {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.warmRequest === request else { return }
                        self.warmRequest = nil
                        self.warmTask = nil
                    }
                }
                let items = await withCheckedContinuation { continuation in
                    Self.warmEnumerationQueue.async {
                        let items = request.isCancelled ? [] : WindowEnumerator.listWindows(for: pid, snapshot: snapshot)
                        continuation.resume(returning: items)
                    }
                }
                guard !items.isEmpty, !Task.isCancelled else { return }
                for item in items {
                    guard !Task.isCancelled, let id = item.previewWindowID else { continue }
                    guard await MainActor.run(body: { self.acceptsWarm(request, excludedAppsKey: excludedAppsKey) })
                    else { return }
                    let capturedImage = await Self.captureViaWindowServer(id, waitingForOtherCaptures: false)
                    guard !Task.isCancelled else { return }
                    guard let image = capturedImage else { continue }
                    if let grid = SwitcherSupport.alphaGrid(of: image),
                       SwitcherSupport.captureLooksTransformed(alphaGrid: grid) {
                        let needsPreview = await MainActor.run { !Task.isCancelled && self.cache[id] == nil }
                        guard needsPreview else { continue }
                        if let rectified = Self.rectifiedStripCapture(image) {
                            let copy = Self.bitmapCopy(rectified)
                            await MainActor.run {
                                guard self.acceptsWarm(request, excludedAppsKey: excludedAppsKey),
                                      !Task.isCancelled, self.cache[id] == nil else { return }
                                self.store(copy, for: id)
                            }
                        }
                        continue
                    }
                    // Same clipped-capture guard as the refresh path, without a
                    // fallback: warming only ever adds good thumbnails, so a
                    // sliced one is dropped rather than cached.
                    if !item.isMinimized,
                       !SwitcherSupport.captureCoversWindow(imageWidth: image.width,
                                                            imageHeight: image.height,
                                                            windowSize: item.frame.size) {
                        continue
                    }
                    let scaled = Self.bitmapCopy(image, maxPixelSize: Self.defaultMaxPixelSize)
                    await MainActor.run {
                        guard self.acceptsWarm(request, excludedAppsKey: excludedAppsKey),
                              !Task.isCancelled else { return }
                        self.store(scaled, for: id)
                    }
                }
                await MainActor.run {
                    guard self.acceptsWarm(request, excludedAppsKey: excludedAppsKey),
                          !Task.isCancelled else { return }
                    self.pruneCache()
                }
            }
        }
        warmWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
    }

    private func acceptsWarm(_ request: WarmRequest, excludedAppsKey: String) -> Bool {
        warmRequest === request && !request.isCancelled && activationID != nil
            && Owner.switcher.requestsPreviews && Permissions.shared.screenRecording
            && !Self.captureIsPaused(excludedAppsKey: excludedAppsKey)
    }

    private static func captureIsPaused(excludedAppsKey: String) -> Bool {
        let excluded = Defaults.sanitizedBundleIdentifierList(
            UtilityPreferences.standard.stringArray(forKey: excludedAppsKey) ?? [])
        return SwitcherSupport.shouldPausePreviewCapture(
            frontmostBundleIdentifier: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
            excludedBundleIdentifiers: excluded)
    }

    private struct PreviewTarget: Equatable {
        let id: CGWindowID
        let pid: pid_t
        let title: String
        let appName: String
        let frame: CGRect
        let isMinimized: Bool
    }

    private static func bestWindowMatch(for target: PreviewTarget, in windows: [SCWindow]) -> SCWindow? {
        let candidates = windows.filter { window in
            window.owningApplication?.processID == target.pid
        }
        guard !candidates.isEmpty else { return nil }

        if let titled = candidates.first(where: { titlesMatch($0.title, target.title) }) {
            return titled
        }

        let frameMatches = candidates
            .map { window in (window: window, score: frameDistance(window.frame, target.frame)) }
            .filter { $0.score < 80 }
            .sorted { $0.score < $1.score }

        if let closest = frameMatches.first?.window {
            return closest
        }

        if candidates.count == 1 {
            return candidates[0]
        }
        return nil
    }

    private static func titlesMatch(_ lhs: String?, _ rhs: String) -> Bool {
        let left = (lhs ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let right = rhs.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !left.isEmpty, !right.isEmpty else { return false }
        return left == right
    }

    private static func frameDistance(_ lhs: CGRect, _ rhs: CGRect) -> CGFloat {
        abs(lhs.midX - rhs.midX)
            + abs(lhs.midY - rhs.midY)
            + abs(lhs.width - rhs.width)
            + abs(lhs.height - rhs.height)
    }
}
