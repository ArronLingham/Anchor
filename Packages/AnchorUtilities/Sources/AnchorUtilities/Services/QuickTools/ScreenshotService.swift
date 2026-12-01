// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import CryptoKit
import Darwin
import ImageIO
import UniformTypeIdentifiers

/// Tracks the capture whose automatic clipboard export is still in flight.
final class ScreenshotAutoCopyState {
    private var generation = 0
    private var capture: UUID?
    func begin(_ capture: UUID) -> Int {
        generation += 1
        self.capture = capture
        return generation
    }
    func accepts(_ generation: Int) -> Bool { self.generation == generation && capture != nil }
    func cancel(_ capture: UUID?) -> Bool {
        guard let capture, self.capture == capture else { return false }
        self.capture = nil
        return true
    }
    func finish(_ generation: Int) -> Bool {
        guard self.generation == generation else { return false }
        capture = nil
        return true
    }
    func invalidate() { generation += 1; capture = nil }
}

/// A history removal must finish before the matching shortcut copy is removed.
enum ScreenshotDiscardCopies {
    static func run(historyID: UUID?, cacheIdentity: ScreenshotLastCaptureStore.Identity?,
                    removeHistory: (UUID, @escaping (Bool) -> Void) -> Void,
                    removeCache: @escaping (ScreenshotLastCaptureStore.Identity, @escaping (Bool) -> Void) -> Void,
                    completion: @escaping (Bool) -> Void) {
        let finishHistory: (Bool) -> Void = { success in
            guard success else { completion(false); return }
            guard let cacheIdentity else { completion(true); return }
            removeCache(cacheIdentity, completion)
        }
        if let historyID { removeHistory(historyID, finishHistory) }
        else { finishHistory(true) }
    }
}

/// Keeps a failed discard recoverable while the preview is closed, edited,
/// or retried. A pending retry decides its own recovery after it finishes.
final class ScreenshotDiscardRecovery {
    private var required = false
    private var pending = false
    func begin() { pending = true }
    func finish(success: Bool, previewOpen: Bool) -> Bool {
        pending = false
        if success { required = false; return false }
        if previewOpen { required = true; return false }
        required = false
        return true
    }
    func takeForClose() -> Bool {
        guard !pending, required else { return false }
        required = false
        return true
    }
    func takeForEdit() -> Bool {
        let value = required
        required = false
        return value
    }
    func resolve() { required = false }
}

/// Main-thread state for independent history writes and the user's decisions
/// while those writes are in flight. The editor is owned by the service.
final class ScreenshotHistoryWrites<Capture, Editor: AnyObject> {
    private final class Entry {
        let capture: Capture
        weak var editor: Editor?
        var resolved = false
        var waitingForEditor = false
        var completed: Bool?
        init(_ capture: Capture) { self.capture = capture }
    }
    private var entries: [UUID: Entry] = [:]
    var isEmpty: Bool { entries.isEmpty }
    func begin(_ token: UUID, capture: Capture) { entries[token] = Entry(capture) }
    func beginEditing(_ token: UUID) { entries[token]?.waitingForEditor = true }
    @discardableResult
    func associate(_ token: UUID, editor: Editor) -> Bool {
        guard let entry = entries[token] else { return false }
        entry.editor = editor
        entry.waitingForEditor = false
        guard let success = entry.completed else { return false }
        entries.removeValue(forKey: token)
        return !success && !entry.resolved
    }
    func resolve(_ token: UUID) { entries[token]?.resolved = true }
    func resolve(editor: Editor) {
        for entry in entries.values where entry.editor === editor { entry.resolved = true }
    }
    func detach(editor: Editor) {
        for entry in entries.values where entry.editor === editor { entry.editor = nil }
    }
    func finish(_ token: UUID, success: Bool) -> (capture: Capture, editor: Editor?)? {
        guard let entry = entries[token] else { return nil }
        if entry.waitingForEditor {
            entry.completed = success
            return nil
        }
        entries.removeValue(forKey: token)
        guard !success, !entry.resolved else { return nil }
        return (entry.capture, entry.editor)
    }
}

/// An editor import may cross a read queue, the main queue, and a deferred
/// presentation. Both the initiating source and Screenshot must stay current.
struct ScreenshotImageImport {
    let isCurrent: () -> Bool

    func load(on enqueue: (@escaping () -> Void) -> Void = {
        DispatchQueue.global(qos: .userInitiated).async(execute: $0)
    }, read: @escaping () -> ScreenshotSelectionController.Capture?,
       completion: @escaping (ScreenshotSelectionController.Capture?) -> Void) {
        enqueue {
            guard isCurrent() else { return }
            let capture = autoreleasepool(invoking: read)
            DispatchQueue.main.async(execute: whileCurrent { completion(capture) })
        }
    }

    func whileCurrent(_ action: @escaping () -> Void) -> () -> Void {
        {
            guard isCurrent(), FeatureRuntime.shared.canStartProtectedOperation else { return }
            action()
        }
    }
}

/// The screenshot tool: freeze-first area, window and full screen capture
/// with an annotation editor, pinned floating captures and direct clipboard
/// or file output. Purely on demand and needs Screen Recording, requested
/// contextually on first use. The shared screen-capture service owns the
/// general shortcut and hands completed pictures back here.
final class ScreenshotService: ObservableObject {
    private static let restorationGate = ClipboardPresentationGate()
    private static let clipboardImageGate = ClipboardPresentationGate()
    static func restorationTicket() -> UUID? {
        guard FeatureRuntime.shared.canStartProtectedOperation else { return nil }
        return restorationGate.capture(currentlyAvailable: AppFeature.screenshot.isAvailable)
    }
    static func acceptsRestoration(_ ticket: UUID) -> Bool {
        (!Thread.isMainThread || FeatureRuntime.shared.canStartProtectedOperation)
            && restorationGate.accepts(ticket, currentlyAvailable: AppFeature.screenshot.isAvailable)
    }

    static func imageImport(whileSourceIsCurrent: @escaping () -> Bool) -> ScreenshotImageImport? {
        guard let ticket = restorationTicket(), whileSourceIsCurrent(),
              FeatureRuntime.shared.canStartProtectedOperation else { return nil }
        return ScreenshotImageImport {
            acceptsRestoration(ticket) && whileSourceIsCurrent()
        }
    }

    private static var clipboardImageShortcutEnabled: Bool {
        UtilityPreferences.standard.bool(forKey: DefaultsKey.screenshotClipboardShortcutEnabled)
    }
    private static let serviceSlot = FeatureServiceSlot<ScreenshotService>([.screenshot], make: { ScreenshotService() }, onDisable: { !$0.hasProtectedWork })
    static var shared: ScreenshotService { serviceSlot.value }
    static var existing: ScreenshotService? { serviceSlot.existing }

    @Published private(set) var fullScreenShortcutRegistrationFailed = false
    @Published private(set) var lastCaptureShortcutRegistrationFailed = false
    @Published private(set) var clipboardShortcutRegistrationFailed = false

    @Published private(set) var uploadShortcutRegistrationFailed = false
    private let uploadHotkey = QuickToolHotkey()
    private var uploadingCaptureID: UUID?
    private var latestCaptureID = UUID()
    /// Names the latest capture itself. Turning the shortcut off renews
    /// `latestCaptureID` but not this, so a later Discard still finds it.
    private var latestCaptureToken = UUID()
    /// Set once the latest capture went through an editor or was discarded:
    /// the stored original is then no longer what the person kept. The store
    /// keeps the same answer for the next launch.
    private var latestCaptureWithheld = false
    private var linkCopyRetry = ScreenshotLinkCopyRetry()

    private let lastCaptureHotkey = QuickToolHotkey()
    private let fullScreenHotkey = QuickToolHotkey()
    private let clipboardHotkey = QuickToolHotkey()
    private var session: ScreenshotSelectionController?
    private var preview: ScreenshotQuickPreviewController?
    private var previewCaptureToken: UUID?
    private var previewPresentationID: UUID?
    private var pendingPreviewEdits: Set<UUID> = []
    private var pendingDiscards: Set<UUID> = []
    private var editors: [ScreenshotEditorController] = []
    private let historyWrites = ScreenshotHistoryWrites<ScreenshotSelectionController.Capture, ScreenshotEditorController>()
    var hasOpenEditors: Bool { !editors.isEmpty }
    var hasOpenPreview: Bool { preview != nil }
    var hasInFlightCaptureWork: Bool {
        session?.captureInProgress == true || directCaptureTask != nil || scrollingTask != nil
            || autoCopyTask != nil || !autoShelfTasks.isEmpty || !historyWrites.isEmpty
            || !pendingPreviewEdits.isEmpty || !pendingDiscards.isEmpty
    }
    private var hasProtectedWork: Bool { hasInFlightCaptureWork || hasOpenEditors || hasOpenPreview }
    private var countdown: DispatchWorkItem?
    private var countdownRemaining = 0
    private var countdownMode: CaptureMode = .standard
    private var directCaptureTask: Task<Void, Never>?
    private var autoCopyTask: Task<Void, Never>?
    private let autoCopyState = ScreenshotAutoCopyState()
    private var autoShelfTasks: [UUID: Task<Void, Never>] = [:]
    /// Only the latest capture still has a preview that can discard it.
    /// Older captures stay on the shelf without a growing item registry.
    private var autoShelvedItem: (capture: UUID, item: UUID)?
    private var scrollingTask: Task<Void, Never>?
    private var scrollingCaptureID: UUID?
    private var scrollingFinishSignal: ScreenshotScrollingCapture.FinishSignal?

    private enum CaptureMode {
        case standard
        case fullScreen
        case scrolling
    }

    private var hideAnchorWindows: Bool {
        UtilityPreferences.standard.bool(forKey: DefaultsKey.screenshotHideAnchorWindows)
    }

    /// The surfaces that make up the act of capturing. The quick preview is
    /// here rather than with the content windows because it dismisses itself
    /// after a few seconds: back-to-back captures would otherwise photograph
    /// the previous capture's toast.
    private var workflowWindowIDs: Set<CGWindowID> {
        var ids = session?.protectedWindowIDs ?? []
        if NotchSupport.isEnabled() { ids.formUnion(NotchService.shared.protectedWindowIDs) }
        ids.formUnion(preview?.protectedWindowIDs ?? [])
        ids.formUnion(ScreenCaptureService.shared.protectedWindowIDs)
        if let number = QuickToolHUD.currentWindowNumber, number > 0 {
            ids.insert(CGWindowID(number))
        }
        if let number = QuickToolHUD.currentScrollingWindowNumber, number > 0 {
            ids.insert(CGWindowID(number))
        }
        return ids
    }

    /// Ordinary windows somebody left on screen, which the "Hide Vorssaint
    /// windows" preference owns.
    private var contentWindowIDs: Set<CGWindowID> {
        var ids: Set<CGWindowID> = []
        for editor in editors {
            ids.formUnion(editor.protectedWindowIDs)
        }
        ids.formUnion(ScreenshotPinController.shared.protectedWindowIDs)
        return ids
    }

    private var protectedWindowIDs: Set<CGWindowID> {
        protectedWindowIDsForCapture(honoursVisibilityPreference: true)
    }

    func protectedWindowIDsForCapture(honoursVisibilityPreference: Bool) -> Set<CGWindowID> {
        ScreenshotCapturePolicy.protectedWindowIDs(
            workflowWindowIDs: workflowWindowIDs,
            contentWindowIDs: contentWindowIDs,
            honoursVisibilityPreference: honoursVisibilityPreference)
    }

    private var strings: ScreenshotFeatureStrings {
        FeatureStrings.screenshot(L10n.shared.language)
    }

    private init() {
        DispatchQueue.global(qos: .utility).async {
            ScreenshotSupport.removeTemporaryDragDirectories()
        }
        fullScreenHotkey.onPress = { [weak self] in self?.captureFullScreen() }
        lastCaptureHotkey.onPress = { [weak self] in self?.openLastCapture() }
        uploadHotkey.onPress = { [weak self] in
            Task { @MainActor [weak self] in self?.uploadLastCapture() }
        }
        clipboardHotkey.onPress = { [weak self] in self?.openClipboardImage() }
    }

    func syncWithPreferences() {
        UtilityWorkspace.shared.prepareOwnership()
        Self.restorationGate.update(available: AppFeature.screenshot.isAvailable)
        let clipboardEnabled = Self.clipboardImageShortcutEnabled
        Self.clipboardImageGate.update(available: AppFeature.screenshot.isAvailable && clipboardEnabled)
        guard AppFeature.screenshot.isAvailable else {
            fullScreenShortcutRegistrationFailed = false
            lastCaptureShortcutRegistrationFailed = false
            clipboardShortcutRegistrationFailed = false
            uploadShortcutRegistrationFailed = false
            fullScreenHotkey.unregister()
            lastCaptureHotkey.unregister()
            clipboardHotkey.unregister()
            uploadHotkey.unregister()
            ScreenshotLastCaptureStore.clear()
            // External preference changes can be observed before the runtime
            // gate restores availability. Do not destroy work in that gap.
            if !hasProtectedWork { teardownSurfaces() }
            return
        }
        let defaults = UtilityPreferences.standard
        let fullScreenEnabled = defaults.bool(
            forKey: DefaultsKey.screenshotFullScreenShortcutEnabled)
        let fullScreenShortcut = GlobalShortcut.saved(
            for: DefaultsKey.screenshotFullScreenShortcut,
            fallback: .screenshotFullScreenDefault)
        fullScreenShortcutRegistrationFailed = !fullScreenHotkey.sync(
            enabled: fullScreenEnabled,
            shortcut: fullScreenShortcut,
            storageKey: DefaultsKey.screenshotFullScreenShortcut)
        let lastCaptureEnabled = defaults.bool(
            forKey: DefaultsKey.screenshotLastCaptureShortcutEnabled)
        let lastCaptureShortcut = GlobalShortcut.saved(
            for: DefaultsKey.screenshotLastCaptureShortcut,
            fallback: .screenshotLastCaptureDefault)
        lastCaptureShortcutRegistrationFailed = !lastCaptureHotkey.sync(
            enabled: lastCaptureEnabled,
            shortcut: lastCaptureShortcut,
            storageKey: DefaultsKey.screenshotLastCaptureShortcut)
        let clipboardShortcut = GlobalShortcut.saved(
            for: DefaultsKey.screenshotClipboardShortcut,
            fallback: .screenshotClipboardDefault)
        clipboardShortcutRegistrationFailed = !clipboardHotkey.sync(
            enabled: clipboardEnabled,
            shortcut: clipboardShortcut,
            storageKey: DefaultsKey.screenshotClipboardShortcut)
        uploadShortcutRegistrationFailed = !uploadHotkey.sync(
            enabled: ScreenshotSharingSupport.uploadShortcutEnabled(in: defaults),
            shortcut: GlobalShortcut.saved(for: DefaultsKey.screenshotUploadShortcut,
                                           fallback: .screenshotUploadDefault),
            storageKey: DefaultsKey.screenshotUploadShortcut)
        syncLatestCapture(with: defaults)
    }

    /// A capture no shortcut needs is not kept, and an upload still pending
    /// when its shortcut or temporary links were turned off revokes its link
    /// when it arrives instead of copying it.
    private func syncLatestCapture(with defaults: UserDefaults) {
        if !ScreenshotSharingSupport.uploadShortcutEnabled(in: defaults) {
            invalidateLatestCaptureUploads()
        }
        if !ScreenshotSharingSupport.retainsLatestCapture(in: defaults) {
            ScreenshotLastCaptureStore.clear()
        }
    }

    func suspend() {
        QRResultController.shared.close(ownedBy: .screenshot)
        Self.restorationGate.update(available: false)
        Self.clipboardImageGate.update(available: false)
        fullScreenHotkey.unregister()
        lastCaptureHotkey.unregister()
        clipboardHotkey.unregister()
        uploadHotkey.unregister()
    }

    /// Hub-off means gone: open editors, pins and a selection in progress
    /// all leave the screen.
    private func teardownSurfaces() {
        QRResultController.shared.close(ownedBy: .screenshot)
        countdown?.cancel()
        countdown = nil
        directCaptureTask?.cancel()
        directCaptureTask = nil
        autoCopyTask?.cancel()
        autoCopyTask = nil
        autoCopyState.invalidate()
        cancelAutoShelf()
        scrollingTask?.cancel()
        scrollingTask = nil
        scrollingCaptureID = nil
        scrollingFinishSignal = nil
        QuickToolHUD.dismissScrollingCapture()
        session?.cancel()
        session = nil
        invalidateLatestCaptureUploads()
        preview?.close()
        preview = nil
        for editor in editors {
            editor.close()
        }
        editors.removeAll()
        ScreenshotPinController.shared.closeAll()
    }

    // MARK: - Entry

    /// Starts a capture; pressing the shortcut again while a countdown runs
    /// cancels it, and a session in progress is left alone.
    func capture() {
        ScreenCaptureService.shared.capture(initial: .screenshot)
    }

    func captureScrolling() {
        startCapture(.scrolling)
    }

    func captureFullScreen() {
        startCapture(.fullScreen)
    }

    private func startCapture(_ mode: CaptureMode) {
        // Repeating the same action finishes a long capture at the current
        // point. It can never open a second selection or capture task.
        if scrollingTask != nil {
            QuickToolHUD.markScrollingCaptureFinishing()
            scrollingFinishSignal?.request()
            return
        }
        // Another feature may already own the capture surface (copying text
        // off the screen picks an area the same way).
        guard session == nil, directCaptureTask == nil,
              !ScreenshotSelectionController.isSessionOnScreen else { return }
        if countdown != nil {
            countdown?.cancel()
            countdown = nil
            return
        }
        guard FeatureRuntime.shared.canStartProtectedOperation else { return }
        guard Permissions.shared.screenRecording else {
            Permissions.shared.requestScreenRecording()
            return
        }
        let delay = ScreenshotSupport.sanitizedDelay(
            UtilityPreferences.standard.integer(forKey: DefaultsKey.screenshotDelay))
        if delay > 0 {
            countdownMode = mode
            countdownRemaining = delay
            tickCountdown()
        } else {
            beginCapture(mode)
        }
    }

    private func tickCountdown() {
        guard countdownRemaining > 0 else {
            let mode = countdownMode
            countdown = nil
            guard FeatureRuntime.shared.canStartProtectedOperation else { return }
            beginCapture(mode)
            return
        }
        QuickToolHUD.showCountdown(countdownRemaining)
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.countdownRemaining -= 1
            self.tickCountdown()
        }
        countdown = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    private func beginCapture(_ mode: CaptureMode) {
        guard FeatureRuntime.shared.canStartProtectedOperation else { return }
        if mode == .fullScreen {
            beginFullScreenCapture()
        } else {
            beginSelection(mode)
        }
    }

    private func beginSelection(_ mode: CaptureMode) {
        guard FeatureRuntime.shared.canStartProtectedOperation,
              session == nil, !ScreenshotSelectionController.isSessionOnScreen else { return }
        preview?.close()
        preview = nil
        let defaults = UtilityPreferences.standard
        let controller = ScreenshotSelectionController(
            freeze: mode == .scrolling
                ? false
                : defaults.bool(forKey: DefaultsKey.screenshotFreeze),
            includePointer: defaults.bool(forKey: DefaultsKey.screenshotIncludePointer),
            showLastRegion: defaults.bool(forKey: DefaultsKey.screenshotShowLastRegion),
            hideAnchorWindows: hideAnchorWindows,
            protectedWindowIDs: { [weak self] in self?.protectedWindowIDs ?? [] },
            purpose: mode == .scrolling ? strings.scrollingCaptureTitle : nil,
            mode: mode == .scrolling ? .geometry : .image,
            supportsScrollingCapture: mode == .standard)
        session = controller
        controller.begin { [weak self] outcome in
            guard let self else { return }
            self.session = nil
            switch outcome {
            case .captured(let capture):
                self.route(capture)
            case .region(let region):
                guard mode == .scrolling else { break }
                self.captureScrolling(region)
            case .scrollingRegion(let region):
                self.captureScrolling(region)
            case .color:
                break
            case .cancelled:
                break
            case .failed:
                QuickToolHUD.show(icon: "camera.viewfinder", message: self.strings.captureFailed)
            }
        }
    }

    func receiveUnifiedCapture(_ capture: ScreenshotSelectionController.Capture) {
        route(capture)
    }

    func receiveUnifiedScrollingRegion(_ region: RecorderSupport.Region) {
        captureScrolling(region)
    }

    private func beginFullScreenCapture() {
        guard directCaptureTask == nil, !ScreenshotSelectionController.isSessionOnScreen else {
            return
        }
        preview?.close()
        preview = nil
        let pointer = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(pointer, $0.frame, false) })
                ?? NSScreen.main,
              screen.displayID != 0 else {
            QuickToolHUD.show(icon: "camera.viewfinder", message: strings.captureFailed)
            return
        }
        let displayID = screen.displayID
        let scale = screen.backingScaleFactor
        let frame = screen.frame
        let includePointer = UtilityPreferences.standard.bool(forKey: DefaultsKey.screenshotIncludePointer)
        let hideWindows = hideAnchorWindows
        let protectedIDs = protectedWindowIDs
        directCaptureTask = Task { @MainActor [weak self] in
            let image = await ScreenshotCaptureEngine.captureDisplay(
                displayID,
                includePointer: includePointer,
                hideAnchorWindows: hideWindows,
                protectedWindowIDs: protectedIDs)
            guard let self, !Task.isCancelled else { return }
            self.directCaptureTask = nil
            guard let image else {
                QuickToolHUD.show(icon: "camera.viewfinder", message: self.strings.captureFailed)
                return
            }
            self.route(ScreenshotSelectionController.Capture(
                image: image,
                scale: scale,
                anchorRect: frame))
        }
    }

    private func captureScrolling(_ region: RecorderSupport.Region) {
        guard scrollingTask == nil else { return }
        let finishSignal = ScreenshotScrollingCapture.FinishSignal()
        scrollingFinishSignal = finishSignal
        QuickToolHUD.showScrollingCapture(
            message: strings.scrollingCaptureProgressHUD,
            finishTitle: strings.done,
            cancelTitle: strings.cancel,
            onFinish: { finishSignal.request() },
            onCancel: { [weak self] in self?.scrollingTask?.cancel() })
        // Read after the controls are on screen so their window is protected,
        // and once for the whole run: the picture must not change halfway.
        let hideWindows = hideAnchorWindows
        let protectedIDs = protectedWindowIDs
        let captureID = UUID()
        scrollingCaptureID = captureID
        scrollingTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await ScreenshotScrollingCapture.capture(
                region: region,
                includePointer: false,
                hideAnchorWindows: hideWindows,
                protectedWindowIDs: protectedIDs,
                finishSignal: finishSignal,
                onProgress: { height in
                    QuickToolHUD.updateScrollingCapture(height: height)
                })
            guard self.scrollingCaptureID == captureID else { return }
            self.scrollingCaptureID = nil
            self.scrollingTask = nil
            self.scrollingFinishSignal = nil
            QuickToolHUD.dismissScrollingCapture()
            switch result {
            case .success(let capture):
                self.route(capture)
            case .partial(let capture):
                self.route(capture)
                QuickToolHUD.show(icon: "rectangle.stack",
                                  message: self.strings.scrollingCapturePartialHUD)
            case .limited(let capture):
                self.route(capture)
                QuickToolHUD.show(icon: "rectangle.stack",
                                  message: self.strings.scrollingCaptureTooLongHUD)
            case .cancelled:
                QuickToolHUD.show(icon: "xmark", message: L10n.shared.s.mediaCancelled)
            case .failed:
                QuickToolHUD.show(icon: "camera.viewfinder", message: self.strings.captureFailed)
            }
        }
    }

    // MARK: - Routing

    /// Where a direct save landed, and which "%#" number it consumed — so a
    /// later Trash can remove the file and, if applicable, give exactly that
    /// number back.
    private struct SaveOutcome {
        let url: URL
        let consumedNumber: Int?
    }

    static func trashSavedCapture(at url: URL, consumedNumber: Int?,
                                  trash: (URL) throws -> Void,
                                  rewind: (Int) -> Void) -> Bool {
        do {
            try trash(url)
            if let consumedNumber { rewind(consumedNumber) }
            return true
        } catch {
            return false
        }
    }

    private struct AutomaticActionResult {
        let performed: Set<ScreenshotQuickPreviewController.Action>
        let saved: SaveOutcome?
    }

    /// A finished capture runs its configured after-capture action first, then
    /// either stays quiet, shows a confirmation/recovery preview, or opens the
    /// editor directly.
    ///
    /// The clipboard copy happens first and independently, so it also reaches
    /// the captures that open straight in the editor, where no preview button
    /// exists to reach for.
    private func route(_ capture: ScreenshotSelectionController.Capture) {
        // Committed screenshot work blocks exit preflight until this accepted
        // result has been processed and any required UI is accounted for.
        beginLatestCapture(capture)
        // The island's companion blinks hard, as a flash, if it is there to see.
        NotchService.shared.reactMascot(.flash, patience: 1)
        preview?.close()
        let token = latestCaptureToken
        historyWrites.begin(token, capture: capture)
        RecentCaptureService.shared.recordScreenshot(capture, id: token) { [self] success in
            finishHistoryWrite(token, success: success)
        }
        let defaults = UtilityPreferences.standard
        if defaults.bool(forKey: DefaultsKey.screenshotCopyToClipboard) {
            autoCopy(capture)
        }
        let defaultAction = ScreenshotDefaultAction.current
        if defaultAction == .edit {
            // The editor decides what is kept. Its Add to Shelf puts the
            // finished picture there, so the raw capture is not shelved too.
            historyWrites.associate(token, editor: openEditor(with: capture, historyID: token, historyCaptureToken: token))
            return
        }
        let result = runDefaultAction(defaultAction, capture: capture)
        if result.saved != nil { historyWrites.resolve(token) }
        autoShelve(capture, saved: result.saved?.url)
        guard case .shown(let dismissInterval) = ScreenshotSupport.quickPreviewPresentation(
            defaultAction: defaultAction,
            saved: result.saved != nil,
            copied: result.performed.contains(.copy),
            defaults: defaults)
        else { return }
        presentPreview(capture,
                       defaultAction: defaultAction,
                       initialSaved: result.saved,
                       completedActions: result.performed,
                       dismissInterval: dismissInterval,
                       latestCapture: latestCaptureToken,
                       historyID: token)
    }

    private func finishHistoryWrite(_ token: UUID, success: Bool) {
        if let write = historyWrites.finish(token, success: success) {
            if let editor = write.editor {
                editor.requireRecoverySave()
            } else {
                if previewCaptureToken == token { preview?.close() }
                let editor = openEditor(with: write.capture, withholdsLatest: token == latestCaptureToken,
                                        historyID: token, historyCaptureToken: token)
                editor.requireRecoverySave()
            }
        }
        if !AppFeature.screenshot.isAvailable && !hasProtectedWork {
            syncWithPreferences()
            FeatureServicePool.shared.releaseUnused()
        }
    }

    /// Thrown away, the latest capture is no longer one the upload shortcut
    /// may publish. A capture reopened from history makes no such claim.
    private func discardLatestCapture(_ latestCapture: UUID?) {
        cancelAutoCopy(for: latestCapture)
        guard let latestCapture, latestCapture == latestCaptureToken else { return }
        withholdLatestCapture()
    }

    private func cancelAutoCopy(for capture: UUID?) {
        if autoCopyState.cancel(capture) { autoCopyTask?.cancel() }
    }

    /// A discarded preview cancels only its capture, including a copy still
    /// being prepared. Other captures keep their place on the shelf.
    private func unshelve(_ capture: UUID?) {
        guard let capture else { return }
        autoShelfTasks.removeValue(forKey: capture)?.cancel()
        if let shelved = autoShelvedItem, shelved.capture == capture {
            ShelfService.existing?.discardGeneratedItem(shelved.item)
            autoShelvedItem = nil
        }
    }

    /// The editor decides what is kept, and its Add to Shelf puts the
    /// finished picture there, so the raw capture leaves the Shelf as it
    /// does when captures open straight in the editor.
    private func editFromPreview(_ capture: ScreenshotSelectionController.Capture, latestCapture: UUID?, historyID: UUID,
                                 recoveryRequired: Bool = false) {
        unshelve(latestCapture)
        let editor = openEditor(with: capture,
                                withholdsLatest: historyID == latestCaptureToken,
                                historyID: historyID, historyCaptureToken: latestCapture)
        let failedHistory = latestCapture.map { historyWrites.associate($0, editor: editor) } ?? false
        if recoveryRequired {
            editor.requireRecoverySave(message: "The screenshot could not be discarded. Save or copy it, or try again.")
        } else if failedHistory { editor.requireRecoverySave() }
    }

    private func cancelAutoShelf() {
        for task in autoShelfTasks.values { task.cancel() }
        autoShelfTasks.removeAll()
    }

    private func withholdLatestCapture() {
        // Opening an editor or discarding also withdraws a shortcut upload
        // already in flight. Its original must not be delivered after the
        // person chose to edit or throw it away.
        invalidateLatestCaptureUploads()
        latestCaptureWithheld = true
        ScreenshotLastCaptureStore.withhold()
    }

    /// A new capture becomes the latest one: a pending shortcut upload of the
    /// one before loses its claim, and the new one is kept, untouched so far,
    /// for the shortcuts that reopen or upload it.
    private func beginLatestCapture(_ capture: ScreenshotSelectionController.Capture) {
        invalidateLatestCaptureUploads()
        latestCaptureToken = UUID()
        latestCaptureWithheld = false
        if ScreenshotSharingSupport.retainsLatestCapture() {
            ScreenshotLastCaptureStore.save(capture, historyID: latestCaptureToken)
        }
    }

    /// A history item returns to the same floating preview without repeating
    /// automatic copy or save actions that already ran when it was captured.
    func restorePreview(_ capture: ScreenshotSelectionController.Capture, historyID: UUID) {
        preview?.close()
        presentPreview(capture,
                       defaultAction: .none,
                       initialSaved: nil,
                       completedActions: [],
                       dismissInterval: ScreenshotSupport.recoveryPreviewDismissInterval,
                       latestCapture: nil,
                       historyID: historyID)
    }

    private func presentPreview(_ capture: ScreenshotSelectionController.Capture,
                                defaultAction: ScreenshotDefaultAction,
                                initialSaved: SaveOutcome?,
                                completedActions: Set<ScreenshotQuickPreviewController.Action>,
                                dismissInterval: TimeInterval?,
                                latestCapture: UUID?,
                                historyID: UUID) {
        var saved = initialSaved
        let recovery = ScreenshotDiscardRecovery()
        var editNeedsRecovery = false
        let editID = UUID()
        let controller = ScreenshotQuickPreviewController(
            capture: capture,
            strings: strings,
            defaultAction: defaultAction,
            completedActions: completedActions,
            dismissInterval: dismissInterval,
            willEdit: { [weak self] in
                editNeedsRecovery = recovery.takeForEdit()
                self?.pendingPreviewEdits.insert(editID)
                if let latestCapture { self?.historyWrites.beginEditing(latestCapture) }
            },
            discard: { [weak self] completion in
                guard let self else { completion(false); return }
                // Withdraw an in-flight shortcut upload immediately, even if
                // Trash or the history update later needs to be retried.
                self.cancelAutoCopy(for: historyID)
                self.discardLatestCapture(latestCapture)
                if let outcome = saved {
                    let trashed = Self.trashSavedCapture(at: outcome.url, consumedNumber: outcome.consumedNumber,
                        trash: { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) },
                        rewind: { Self.rewindNumberSequence(toReuse: $0) })
                    guard trashed else {
                        UtilityWorkspace.shared.reportFeatureNotice("Could not move the saved screenshot to Trash. Try again.")
                        QuickToolHUD.show(icon: "exclamationmark.triangle", message: "Could not move screenshot to Trash")
                        NSSound.beep()
                        completion(false)
                        return
                    }
                    saved = nil
                }
                if let latestCapture { self.historyWrites.resolve(latestCapture) }
                recovery.begin()
                self.pendingDiscards.insert(editID)
                let cacheIdentity = ScreenshotLastCaptureStore.Identity.tagged(historyID)
                ScreenshotLastCaptureStore.beginDiscard(cacheIdentity)
                ScreenshotDiscardCopies.run(historyID: historyID, cacheIdentity: .tagged(historyID),
                    removeHistory: { RecentCaptureService.shared.removeScreenshot(id: $0, completion: $1) },
                    removeCache: { ScreenshotLastCaptureStore.discard($0, completion: $1) }) { [self] success in
                    ScreenshotLastCaptureStore.endDiscard(cacheIdentity)
                    self.pendingDiscards.remove(editID)
                    let openRecovery = recovery.finish(success: success, previewOpen: self.previewPresentationID == editID)
                    if success {
                        self.unshelve(latestCapture)
                    } else {
                        UtilityWorkspace.shared.reportFeatureNotice("Could not discard this screenshot. Try again.")
                        QuickToolHUD.show(icon: "exclamationmark.triangle", message: "Could not discard screenshot")
                        NSSound.beep()
                        if openRecovery {
                            let editor = self.openEditor(with: capture, withholdsLatest: latestCapture != nil && latestCapture == self.latestCaptureToken,
                                                         historyID: historyID, historyCaptureToken: latestCapture)
                            editor.requireRecoverySave(message: "The screenshot could not be discarded. Save or copy it, or try again.")
                        }
                    }
                    completion(success)
                    if !AppFeature.screenshot.isAvailable && !self.hasProtectedWork {
                        self.syncWithPreferences()
                        FeatureServicePool.shared.releaseUnused()
                    }
                }
            },
            action: { [weak self] action in
                guard let self else { return [] }
                switch action {
                case .edit:
                    defer { self.pendingPreviewEdits.remove(editID) }
                    self.editFromPreview(capture, latestCapture: latestCapture, historyID: historyID,
                                         recoveryRequired: editNeedsRecovery)
                    return [.edit]
                case .pin:
                    ScreenshotPinController.shared.pin(image: capture.image, scale: capture.scale)
                    return [.pin]
                case .copy:
                    guard self.copyDirect(capture) else { return [] }
                    recovery.resolve()
                    if let latestCapture { self.historyWrites.resolve(latestCapture) }
                    return [.copy]
                case .save:
                    guard let outcome = self.saveDirect(capture) else { return [] }
                    saved = outcome
                    recovery.resolve()
                    if let latestCapture { self.historyWrites.resolve(latestCapture) }
                    return [.save]
                case .saveAndCopy:
                    guard let result = self.saveAndCopyDirect(capture) else { return [] }
                    saved = result.outcome
                    recovery.resolve()
                    if let latestCapture { self.historyWrites.resolve(latestCapture) }
                    return result.copied ? [.save, .copy] : [.save]
                case .discard:
                    return [] // Discard is asynchronous and handled above.
                }
            },
            share: { [weak self] duration, canShare, completion in
                guard let self else {
                    Task { @MainActor in completion(nil) }
                    return
                }
                self.shareDirect(capture, duration: duration, canShare: canShare, completion: completion)
            },
            shareFile: { [weak self] in
                guard let self, let export = self.flatten(capture) else { return nil }
                return Self.temporaryExportFile(image: export.image, scale: export.scale,
                                                strings: self.strings)
            },
            onClose: { [weak self] in
                self?.preview = nil
                self?.previewCaptureToken = nil
                self?.previewPresentationID = nil
                if recovery.takeForClose(), let self {
                    let editor = self.openEditor(with: capture, withholdsLatest: latestCapture != nil && latestCapture == self.latestCaptureToken,
                                                 historyID: historyID, historyCaptureToken: latestCapture)
                    editor.requireRecoverySave(message: "The screenshot could not be discarded. Save or copy it, or try again.")
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, !AppFeature.screenshot.isAvailable, !self.hasProtectedWork else { return }
                    self.syncWithPreferences()
                    FeatureServicePool.shared.releaseUnused()
                }
            })
        preview = controller
        previewCaptureToken = latestCapture
        previewPresentationID = editID
        controller.show()
    }

    private func runDefaultAction(_ defaultAction: ScreenshotDefaultAction,
                                  capture: ScreenshotSelectionController.Capture)
        -> AutomaticActionResult {
        switch defaultAction {
        case .none, .edit:
            return AutomaticActionResult(performed: [], saved: nil)
        case .copy:
            return AutomaticActionResult(
                performed: copyDirect(capture) ? [.copy] : [],
                saved: nil)
        case .save:
            guard let outcome = saveDirect(capture) else {
                return AutomaticActionResult(performed: [], saved: nil)
            }
            return AutomaticActionResult(performed: [.save], saved: outcome)
        case .saveAndCopy:
            guard let result = saveAndCopyDirect(capture) else {
                return AutomaticActionResult(performed: [], saved: nil)
            }
            return AutomaticActionResult(
                performed: result.copied ? [.save, .copy] : [.save],
                saved: result.outcome)
        }
    }

    @discardableResult
    func openEditor(with capture: ScreenshotSelectionController.Capture,
                    withholdsLatest: Bool = true, historyID: UUID? = nil,
                    historyCaptureToken: UUID? = nil,
                    cacheIdentity: ScreenshotLastCaptureStore.Identity? = nil) -> ScreenshotEditorController {
        WindowActivationPolicy.retain()
        // Any editor may be showing the latest capture, and what it exports
        // is no longer the stored original, so the shortcut keeps that
        // original back until a newer capture arrives.
        if withholdsLatest { withholdLatestCapture() }
        let editor = ScreenshotEditorController(capture: capture)
        let discardIdentity = cacheIdentity ?? historyID.map { .tagged($0) }
        if historyID != nil || discardIdentity != nil {
            editor.discardHasHistory = historyID != nil
            editor.discardHistory = { [weak self] completion in
                guard let self else { completion(false); return }
                self.cancelAutoCopy(for: historyID)
                self.discardLatestCapture(historyCaptureToken)
                if let historyCaptureToken { self.historyWrites.resolve(historyCaptureToken) }
                let operation = UUID()
                self.pendingDiscards.insert(operation)
                if let discardIdentity { ScreenshotLastCaptureStore.beginDiscard(discardIdentity) }
                ScreenshotDiscardCopies.run(historyID: historyID, cacheIdentity: discardIdentity,
                    removeHistory: { RecentCaptureService.shared.removeScreenshot(id: $0, completion: $1) },
                    removeCache: { ScreenshotLastCaptureStore.discard($0, completion: $1) }) { [self] success in
                    if let discardIdentity { ScreenshotLastCaptureStore.endDiscard(discardIdentity) }
                    self.pendingDiscards.remove(operation)
                    if !success {
                        UtilityWorkspace.shared.reportFeatureNotice("Could not discard this screenshot. Try again.")
                        QuickToolHUD.show(icon: "exclamationmark.triangle", message: "Could not discard screenshot")
                        NSSound.beep()
                    }
                    completion(success)
                    if !AppFeature.screenshot.isAvailable && !self.hasProtectedWork {
                        self.syncWithPreferences()
                        FeatureServicePool.shared.releaseUnused()
                    }
                }
            }
        }
        editors.append(editor)
        editor.show()
        return editor
    }

    @MainActor
    private func uploadLastCapture() {
        guard AppFeature.screenshot.isAvailable,
              ScreenshotSharingSupport.uploadShortcutEnabled() else { return }
        if let preview {
            preview.shareLink()
            return
        }
        guard editors.isEmpty, !latestCaptureWithheld, !ScreenshotLastCaptureStore.isWithheld else {
            NSSound.beep()
            return
        }
        guard uploadingCaptureID != latestCaptureID else { return }
        if let record = linkCopyRetry.record(for: latestCaptureID,
                                             availableRecords: ScreenshotShareService.shared.records) {
            copyUploadedLink(record, captureID: latestCaptureID)
            return
        }
        guard let record = ScreenshotLastCaptureStore.load() else {
            QuickToolHUD.show(icon: "camera.viewfinder", message: strings.lastCaptureMissing)
            return
        }
        let captureID = latestCaptureID
        uploadingCaptureID = captureID
        QuickToolHUD.show(icon: "link", message: strings.sharingHUD)
        shareDirect(record.capture, duration: .saved(), canShare: { [weak self] in
            guard let self else { return false }
            return self.latestCaptureID == captureID && AppFeature.screenshot.isAvailable
                && ScreenshotSharingSupport.uploadShortcutEnabled()
                && !self.latestCaptureWithheld && !ScreenshotLastCaptureStore.isWithheld
        }) { [weak self] record in
            if self?.uploadingCaptureID == captureID { self?.uploadingCaptureID = nil }
            guard let record else { return }
            guard let self,
                  self.latestCaptureID == captureID else {
                Task { @MainActor in
                    try? await ScreenshotShareService.shared.delete(record)
                }
                return
            }
            self.copyUploadedLink(record, captureID: captureID)
        }
    }

    /// A newer capture or turning the feature off ends the claim a pending
    /// shortcut upload has on the latest capture: its link is revoked when
    /// it arrives instead of being copied, and a failed copy is not retried.
    private func invalidateLatestCaptureUploads() {
        latestCaptureID = UUID()
        linkCopyRetry.clear()
    }

    @MainActor
    private func copyUploadedLink(_ record: ScreenshotShareRecord, captureID: UUID) {
        let copied = ScreenshotSharingSupport.copyLink(
            record, using: ScreenshotShareService.shared.copy,
            dismiss: {})
        if captureID == latestCaptureID {
            if copied {
                linkCopyRetry.clear()
            } else {
                linkCopyRetry.remember(record, for: captureID)
            }
        }
        QuickToolHUD.show(icon: "link", message: copied
            ? strings.sharedHUD : strings.linkCopyFailedHUD)
    }

    private func openLastCapture() {
        guard FeatureRuntime.shared.canStartProtectedOperation else { return }
        guard let record = ScreenshotLastCaptureStore.load() else {
            QuickToolHUD.show(icon: "camera.viewfinder", message: strings.lastCaptureMissing)
            return
        }
        preview?.close()
        preview = nil
        // Editing the latest capture takes its raw copy off the Shelf, as
        // Edit in its preview does.
        unshelve(latestCaptureToken)
        openEditor(with: record.capture, historyID: record.historyID,
                   historyCaptureToken: record.historyID, cacheIdentity: record.cacheIdentity)
    }

    private func openClipboardImage() {
        guard let ticket = Self.clipboardImageGate.capture(currentlyAvailable: Self.clipboardImageShortcutEnabled),
              let request = Self.imageImport(whileSourceIsCurrent: {
                  Self.clipboardImageGate.accepts(ticket, currentlyAvailable: Self.clipboardImageShortcutEnabled)
              }) else { return }
        request.load(on: GeneralPasteboardAccess.shared.async, read: {
            Self.clipboardCapture(from: NSPasteboard.general)
        }) { [weak self] capture in
            guard let self else { return }
            guard let capture else {
                QuickToolHUD.show(icon: "photo", message: self.strings.clipboardImageMissing)
                return
            }
            self.openEditor(with: capture)
        }
    }

    /// Opens a picture from the shelf, read off the main thread. A file that
    /// does not read as an image only beeps.
    static func editImage(at url: URL, whileSourceIsCurrent: @escaping () -> Bool) {
        guard let request = imageImport(whileSourceIsCurrent: whileSourceIsCurrent) else { return }
        request.load(read: {
            NSImage(contentsOf: url).flatMap { Self.imageCapture(from: $0) }
        }) { capture in
            guard let capture else {
                NSSound.beep()
                return
            }
            NotchService.shared.perform(request.whileCurrent {
                ScreenshotService.shared.openEditor(with: capture)
            })
        }
    }

    private static func clipboardCapture(
        from pasteboard: NSPasteboard
    ) -> ScreenshotSelectionController.Capture? {
        guard let image = clipboardImage(from: pasteboard) else { return nil }
        return imageCapture(from: image)
    }

    static func imageCapture(from image: NSImage) -> ScreenshotSelectionController.Capture? {
        guard image.size.width > 0, image.size.height > 0
        else { return nil }
        var rect = CGRect(origin: .zero, size: image.size)
        guard let cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: nil),
              cgImage.width > 0, cgImage.height > 0,
              cgImage.width <= ScreenshotSupport.scrollingCaptureMaximumPixels / cgImage.height
        else { return nil }
        let pixelSize = CGSize(width: cgImage.width, height: cgImage.height)
        let scale = ScreenshotSupport.clipboardImageScale(pixelSize: pixelSize,
                                                          pointSize: image.size)
        return ScreenshotSelectionController.Capture(image: cgImage,
                                                     scale: scale,
                                                     anchorRect: .zero)
    }

    /// Copying a file in Finder leaves both its URL and a small icon preview on
    /// the pasteboard, so the file on disk wins whenever it is a readable image.
    private static func clipboardImage(from pasteboard: NSPasteboard) -> NSImage? {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true,
            .urlReadingContentsConformToTypes: [UTType.image.identifier]
        ]
        if let url = (pasteboard.readObjects(forClasses: [NSURL.self],
                                             options: options) as? [NSURL])?.first as URL?,
           let image = NSImage(contentsOf: url),
           image.size.width > 0, image.size.height > 0 {
            return image
        }
        return NSImage(pasteboard: pasteboard)
    }

    func editorDidClose(_ editor: ScreenshotEditorController) {
        guard editors.contains(where: { $0 === editor }) else { return }
        if editor.explicitlyResolved {
            historyWrites.resolve(editor: editor)
        } else {
            historyWrites.detach(editor: editor)
        }
        editors.removeAll { $0 === editor }
        WindowActivationPolicy.release()
        if !AppFeature.screenshot.isAvailable && !hasProtectedWork {
            syncWithPreferences()
            FeatureServicePool.shared.releaseUnused()
        }
    }

    /// Automatic copy stays quiet on success: the preview or the editor is
    /// already appearing and says the capture happened, so a HUD on top of it
    /// would only repeat that. A failure still beeps, since nothing else
    /// would reveal an empty clipboard before the paste.
    private func autoCopy(_ capture: ScreenshotSelectionController.Capture) {
        let downscale = UtilityPreferences.standard.bool(forKey: DefaultsKey.screenshotDownscale)
        guard let folder = ScreenshotSupport.copiedFilesDirectory() else {
            NSSound.beep()
            return
        }
        let name = ScreenshotSupport.fileName(prefix: strings.fileNamePrefix, date: Date())
        autoCopyTask?.cancel()
        let generation = autoCopyState.begin(latestCaptureToken)
        let pasteboardChangeCount = NSPasteboard.general.changeCount
        autoCopyTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.autoCopyState.finish(generation) { self.autoCopyTask = nil }
            }
            let output = await Task.detached(priority: .userInitiated) {
                guard let export = Self.flatten(capture, downscaleTo1x: downscale) else {
                    return nil as (URL, ScreenshotEditorController.ClipboardPayload)?
                }
                let payload = ScreenshotEditorController.clipboardPayload(from: export)
                guard let png = payload.png,
                      let url = try? ScreenshotSupport.copiedFile(
                        data: png, name: name, directory: folder) else { return nil }
                return (url, payload)
            }.value
            guard let output else {
                if !Task.isCancelled { NSSound.beep() }
                return
            }
            guard let self, !Task.isCancelled,
                  self.autoCopyState.accepts(generation),
                  pasteboardChangeCount == NSPasteboard.general.changeCount,
                  AppFeature.screenshot.isAvailable
            else {
                try? FileManager.default.removeItem(at: output.0)
                return
            }
            guard ScreenshotEditorController.copyFile(output.0, payload: output.1)
            else {
                try? FileManager.default.removeItem(at: output.0)
                NSSound.beep()
                return
            }
            ScreenshotSupport.pruneCopiedFiles(in: folder, preserving: output.0)
        }
    }

    /// The shelf gets a copy of its own, not the file a Save wrote, which can
    /// later be deleted or moved to the Trash outside Vorssaint. A saved
    /// capture lends its bytes and name, so nothing is encoded twice. Any
    /// other is encoded off the main thread. Each capture owns its task so
    /// taking another capture cannot lose one still being prepared. Quiet on
    /// success like the automatic copy; a shelf that refuses it beeps.
    private func autoShelve(_ capture: ScreenshotSelectionController.Capture, saved: URL?) {
        autoShelvedItem = nil
        guard ScreenshotSupport.addsCapturesToShelf() else { return }
        let token = latestCaptureToken
        let downscale = UtilityPreferences.standard.bool(forKey: DefaultsKey.screenshotDownscale)
        let name = saved?.lastPathComponent
            ?? ScreenshotSupport.fileName(prefix: strings.fileNamePrefix, date: Date())
        autoShelfTasks[token] = Task { @MainActor [weak self] in
            let work = Task.detached(priority: .userInitiated) { () -> Data? in
                guard !Task.isCancelled else { return nil }
                if let saved { return try? Data(contentsOf: saved) }
                guard let export = Self.flatten(capture, downscaleTo1x: downscale),
                      !Task.isCancelled else { return nil }
                return ScreenshotRenderer.pngData(from: export.image, scale: export.scale)
            }
            let png = await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }
            guard let self else { return }
            self.autoShelfTasks[token] = nil
            guard !Task.isCancelled, AppFeature.screenshot.isAvailable,
                  ScreenshotSupport.addsCapturesToShelf() else { return }
            guard let png, let item = ShelfService.shared.shelveGeneratedFile(png, named: name) else {
                NSSound.beep()
                return
            }
            if self.latestCaptureToken == token {
                self.autoShelvedItem = (token, item)
            }
        }
    }

    private func shareDirect(_ capture: ScreenshotSelectionController.Capture,
                             duration: ScreenshotShareDuration,
                             canShare: @escaping () -> Bool,
                             completion: @escaping @MainActor (ScreenshotShareRecord?) -> Void) {
        let downscale = UtilityPreferences.standard.bool(forKey: DefaultsKey.screenshotDownscale)
        Task { @MainActor [weak self] in
            guard let self else {
                completion(nil)
                return
            }
            guard canShare() else { completion(nil); return }
            let data = await Task.detached(priority: .userInitiated) {
                guard let export = Self.flatten(capture, downscaleTo1x: downscale) else {
                    return nil as Data?
                }
                return ScreenshotRenderer.pngData(from: export.image, scale: export.scale)
            }.value
            guard canShare() else { completion(nil); return }
            guard let data else {
                QuickToolHUD.show(icon: "link", message: self.strings.shareFailedHUD)
                completion(nil)
                return
            }
            do {
                let record = try await ScreenshotShareService.shared.createLink(
                    pngData: data, duration: duration)
                guard canShare() else {
                    try? await ScreenshotShareService.shared.delete(record)
                    completion(nil)
                    return
                }
                completion(record)
            } catch {
                QuickToolHUD.show(icon: "link", message: self.strings.shareFailedHUD)
                NSSound.beep()
                completion(nil)
            }
        }
    }

    @discardableResult
    private func copyDirect(_ capture: ScreenshotSelectionController.Capture) -> Bool {
        guard let export = flatten(capture) else { return false }
        guard ScreenshotEditorController.copyImage(
            export, fileNamePrefix: strings.fileNamePrefix) else {
            NSSound.beep()
            return false
        }
        QuickToolHUD.show(icon: "camera.viewfinder", message: strings.copiedHUD)
        return true
    }

    private func saveDirect(_ capture: ScreenshotSelectionController.Capture) -> SaveOutcome? {
        guard let export = flatten(capture),
              let data = ScreenshotRenderer.pngData(from: export.image, scale: export.scale)
        else { return nil }
        let (url, consumedNumber) = Self.saveDestination(strings: strings)
        do {
            try data.write(to: url, options: .atomic)
            ScreenshotSupport.markAsScreenCapture(url)
            QuickToolHUD.show(icon: "camera.viewfinder",
                              message: String(format: strings.savedHUDFormat,
                                              url.deletingLastPathComponent().lastPathComponent))
            return SaveOutcome(url: url, consumedNumber: consumedNumber)
        } catch {
            if let consumedNumber {
                Self.rewindNumberSequence(toReuse: consumedNumber)
            }
            NSSound.beep()
            return nil
        }
    }

    /// The copy half is reported honestly: when the pasteboard write fails
    /// the HUD keeps the plain saved message, so the caller leaves the Copy
    /// button available instead of claiming work that never happened.
    private func saveAndCopyDirect(_ capture: ScreenshotSelectionController.Capture)
        -> (outcome: SaveOutcome, copied: Bool)? {
        guard let export = flatten(capture),
              let data = ScreenshotRenderer.pngData(from: export.image, scale: export.scale)
        else { return nil }
        let (url, consumedNumber) = Self.saveDestination(strings: strings)
        do {
            try data.write(to: url, options: .atomic)
            ScreenshotSupport.markAsScreenCapture(url)
        } catch {
            if let consumedNumber {
                Self.rewindNumberSequence(toReuse: consumedNumber)
            }
            NSSound.beep()
            return nil
        }

        let copied = ScreenshotEditorController.copyFile(
            url, payload: ScreenshotEditorController.clipboardPayload(from: export, png: data))
        let format = copied ? strings.savedAndCopiedHUDFormat : strings.savedHUDFormat
        QuickToolHUD.show(icon: "camera.viewfinder",
                          message: String(format: format,
                                          url.deletingLastPathComponent().lastPathComponent))
        return (SaveOutcome(url: url, consumedNumber: consumedNumber), copied)
    }

    /// Direct outputs go through the same pipeline as the editor so the 1x
    /// downscale preference applies everywhere; no backdrop, no rounding and
    /// no watermark, a direct capture is the raw pixels.
    private func flatten(_ capture: ScreenshotSelectionController.Capture)
        -> ScreenshotRenderer.Export? {
        Self.flatten(
            capture,
            downscaleTo1x: UtilityPreferences.standard.bool(forKey: DefaultsKey.screenshotDownscale))
    }

    private static func flatten(_ capture: ScreenshotSelectionController.Capture,
                                downscaleTo1x: Bool) -> ScreenshotRenderer.Export? {
        ScreenshotRenderer.renderExport(
            baseImage: capture.image,
            annotations: [],
            blurSources: .none,
            scale: capture.scale,
            annotationShadowsEnabled: false,
            watermark: ScreenshotSupport.WatermarkStyle(),
            watermarkImage: nil,
            style: ScreenshotSupport.BackdropStyle(kind: .none, cornerRadius: 0),
            fill: .none,
            downscaleTo1x: downscaleTo1x)
    }

    /// Vends a full-resolution PNG for dragging into a folder or another app.
    /// The temporary write begins only when the person starts the drag.
    static func dragItemProvider(image: CGImage,
                                 scale: CGFloat,
                                 strings: ScreenshotFeatureStrings) -> NSItemProvider? {
        guard let url = temporaryExportFile(image: image, scale: scale, strings: strings) else {
            return nil
        }
        guard let provider = NSItemProvider(contentsOf: url) else {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            return nil
        }
        return provider
    }

    /// A dated PNG in its own temporary folder, for a drag or the system
    /// share sheet. The receiving side reads the file after the gesture ends,
    /// so the folder stays for an hour before it is removed.
    static func temporaryExportFile(image: CGImage,
                                    scale: CGFloat,
                                    strings: ScreenshotFeatureStrings) -> URL? {
        guard let data = ScreenshotRenderer.pngData(from: image, scale: scale) else {
            return nil
        }
        let name = ScreenshotSupport.fileName(prefix: strings.fileNamePrefix, date: Date())
        guard let url = try? ScreenshotSupport.temporaryDragFile(data: data, name: name) else {
            return nil
        }
        let folder = url.deletingLastPathComponent()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 60 * 60) {
            try? FileManager.default.removeItem(at: folder)
        }
        return url
    }

    // MARK: - Save location

    /// The configured folder when it still exists, otherwise the Desktop,
    /// with a unique dated file name.
    static func saveDestination(strings: ScreenshotFeatureStrings) -> (url: URL, consumedNumber: Int?) {
        let manager = FileManager.default
        var folder: URL?
        let stored = UtilityPreferences.standard.string(forKey: DefaultsKey.screenshotSaveFolder) ?? ""
        if !stored.isEmpty {
            let expanded = (stored as NSString).expandingTildeInPath
            var isDirectory: ObjCBool = false
            if manager.fileExists(atPath: expanded, isDirectory: &isDirectory),
               isDirectory.boolValue {
                folder = URL(fileURLWithPath: expanded)
            }
        }
        var destination = folder
            ?? manager.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? manager.homeDirectoryForCurrentUser
        let subfolderPattern = UtilityPreferences.standard.string(forKey: DefaultsKey.screenshotSaveSubfolder) ?? ""
        let subfolder = ScreenshotSupport.expandSaveSubfolder(subfolderPattern, date: Date())
        if !subfolder.isEmpty {
            let dated = destination.appendingPathComponent(subfolder, isDirectory: true)
            // Only descend into the dated subfolder if we can actually create
            // it; otherwise fall back to the base folder rather than losing
            // the screenshot.
            if (try? manager.createDirectory(at: dated, withIntermediateDirectories: true)) != nil {
                destination = dated
            }
        }
        let (name, consumedNumber) = Self.fileName(strings: strings)
        let unique = ScreenshotSupport.uniqueFileName(name) { candidate in
            manager.fileExists(atPath: destination.appendingPathComponent(candidate).path)
        }
        return (destination.appendingPathComponent(unique), consumedNumber)
    }

    /// The default localized "Screenshot yyyy-MM-dd at HH.mm.ss.png" name
    /// when no pattern is set, otherwise the pattern with date tokens and
    /// an optional "%#" number sequence expanded. Advances and persists the
    /// number sequence when the pattern actually uses it.
    private static func fileName(strings: ScreenshotFeatureStrings) -> (name: String, consumedNumber: Int?) {
        let defaults = UtilityPreferences.standard
        let pattern = (defaults.string(forKey: DefaultsKey.screenshotFileNamePattern) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pattern.isEmpty else {
            return (ScreenshotSupport.fileName(prefix: strings.fileNamePrefix, date: Date()), nil)
        }

        if ScreenshotSupport.fileNamePatternUsesNumber(pattern) {
            let number = defaults.integer(forKey: DefaultsKey.screenshotFileNumberNext)
            let expanded = ScreenshotSupport.expandFileNamePattern(pattern, date: Date(), number: number)
            defaults.set(number + 1, forKey: DefaultsKey.screenshotFileNumberNext)
            return (expanded + ".png", number)
        } else {
            let expanded = ScreenshotSupport.expandFileNamePattern(pattern, date: Date(), number: 0)
            return (expanded + ".png", nil)
        }
    }

    /// Gives a consumed "%#" number back after its save failed or was
    /// deleted — but only while nothing else advanced the sequence since,
    /// so a rewind can never undo another capture's number.
    static func rewindNumberSequence(toReuse consumed: Int) {
        let defaults = UtilityPreferences.standard
        guard defaults.integer(forKey: DefaultsKey.screenshotFileNumberNext) == consumed + 1 else {
            return
        }
        defaults.set(consumed, forKey: DefaultsKey.screenshotFileNumberNext)
    }
}

/// One discardable PNG on disk keeps this shortcut useful across launches
/// without holding a full-resolution screenshot in memory while the app rests.
enum ScreenshotLastCaptureStore {
    enum Identity: Hashable {
        case tagged(UUID)
        case legacyDigest(Data)
    }
    struct Record {
        let capture: ScreenshotSelectionController.Capture
        let historyID: UUID?
        var cacheIdentity: Identity?
    }
    private static let writeQueue = DispatchQueue(
        label: "com.vorssaint.utils.latest-screenshot",
        qos: .utility)
    private static let stateLock = NSLock()
    private static var generation = 0
    private static var pendingCapture: Record?
    private static var discardGate = ScreenshotLastCaptureDiscardGate()
    #if ANCHOR_UTILITIES_DEVELOPMENT
    private static var testingDirectory: URL?
    static func useTestingDirectory(_ directory: URL?) {
        // No queued operation may fall through to the real cache on reset.
        writeQueue.sync {}
        stateLock.lock(); defer { stateLock.unlock() }
        generation += 1
        pendingCapture = nil
        testingDirectory = directory
    }
    #endif

    private static var fileURL: URL? {
        #if ANCHOR_UTILITIES_DEVELOPMENT
        stateLock.lock()
        let directory = testingDirectory
        stateLock.unlock()
        if let directory { return directory.appendingPathComponent("LatestScreenshot.png") }
        #endif
        guard let base = FileManager.default.urls(for: .cachesDirectory,
                                                  in: .userDomainMask).first,
              let bundleID = Bundle.main.bundleIdentifier
        else { return nil }
        return base
            .appendingPathComponent(bundleID, isDirectory: true)
            .appendingPathComponent("LatestScreenshot.png")
    }

    /// Present while the stored capture was discarded or went through an
    /// editor, so the upload shortcut keeps it back after a relaunch too.
    private static var withheldURL: URL? {
        fileURL?.deletingLastPathComponent().appendingPathComponent("LatestScreenshot.withheld")
    }

    static var isWithheld: Bool {
        guard let withheldURL else { return false }
        return FileManager.default.fileExists(atPath: withheldURL.path)
    }

    static func withhold() {
        guard let withheldURL else { return }
        try? FileManager.default.createDirectory(at: withheldURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: withheldURL.path, contents: nil)
    }

    static func save(_ capture: ScreenshotSelectionController.Capture, historyID: UUID) {
        guard let fileURL else { return }
        // A new capture starts out as the one the person kept.
        if let withheldURL { try? FileManager.default.removeItem(at: withheldURL) }
        stateLock.lock()
        generation += 1
        let operation = generation
        pendingCapture = Record(capture: capture, historyID: historyID, cacheIdentity: .tagged(historyID))
        // Publish the queue ordering under the same lock as the pending image,
        // so a concurrent discard cannot overtake this save.
        writeQueue.async {
            guard let data = ScreenshotRenderer.pngData(
                from: capture.image, scale: capture.scale, historyID: historyID),
                  identity(of: data) == .tagged(historyID)
            else {
                finish(operation, fileURL: fileURL, removeFile: true)
                return
            }
            guard isCurrent(operation) else { return }
            do {
                try FileManager.default.createDirectory(
                    at: fileURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true)
                try data.write(to: fileURL, options: .atomic)
                guard isCurrent(operation) else {
                    try? FileManager.default.removeItem(at: fileURL)
                    return
                }
                finish(operation, fileURL: fileURL, removeFile: false)
            } catch {
                finish(operation, fileURL: fileURL, removeFile: true)
            }
        }
        stateLock.unlock()
    }

    static func load(beforeAcceptingDiskRecord: () -> Void = {}) -> Record? {
        // Retry once when the record changed during a disk read, so an
        // unrelated discard or a replacement save can still return the latest.
        for _ in 0..<2 {
            stateLock.lock()
            if let pendingCapture {
                let result = discardGate.blocks(pendingCapture.cacheIdentity) ? nil : pendingCapture
                stateLock.unlock()
                return result
            }
            let saveGeneration = generation
            let discardRevision = discardGate.revision
            stateLock.unlock()

            guard let fileURL,
                  let data = try? Data(contentsOf: fileURL, options: .mappedIfSafe),
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  var record = decode(source) else { return nil }
            record.cacheIdentity = record.historyID.map { .tagged($0) }
                ?? .legacyDigest(Data(SHA256.hash(data: data)))
            beforeAcceptingDiskRecord()

            stateLock.lock()
            // Mapped PNG bytes can outlive a successful removal. Checking
            // only the current set of discards could return a removed image.
            let unchanged = generation == saveGeneration && discardGate.revision == discardRevision
            let blocked = discardGate.blocks(record.cacheIdentity)
            stateLock.unlock()
            if unchanged { return blocked ? nil : record }
        }
        return nil
    }

    static func decode(_ source: CGImageSource) -> Record? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as NSDictionary?,
              let dpi = properties[kCGImagePropertyDPIWidth] as? NSNumber,
              let scale = ScreenshotSupport.captureScale(fromDPI: dpi.doubleValue)
        else { return nil }
        let imageOptions = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, imageOptions) else { return nil }
        let capture = ScreenshotSelectionController.Capture(image: image, scale: scale, anchorRect: .zero)
        let png = properties[kCGImagePropertyPNGDictionary] as? NSDictionary
        let description = png?[kCGImagePropertyPNGDescription] as? String
        let prefix = ScreenshotRenderer.lastCaptureIDPrefix
        let historyID = description.flatMap { value -> UUID? in
            guard value.hasPrefix(prefix) else { return nil }
            return UUID(uuidString: String(value.dropFirst(prefix.count)))
        }
        return Record(capture: capture, historyID: historyID, cacheIdentity: historyID.map { .tagged($0) })
    }

    static func beginDiscard(_ identity: Identity) {
        stateLock.lock()
        defer { stateLock.unlock() }
        discardGate.begin(identity)
    }

    static func endDiscard(_ identity: Identity) {
        stateLock.lock()
        defer { stateLock.unlock() }
        discardGate.end(identity)
    }

    /// Serializing with saves means an older discard cannot remove a newer
    /// queued write. Block the matching shortcut while removal is pending.
    static func discard(_ identity: Identity, completion: @escaping (Bool) -> Void) {
        stateLock.lock()
        discardGate.begin(identity)
        writeQueue.async {
            let success = fileURL.map { removeMatching(identity, at: $0) } ?? false
            endDiscard(identity)
            DispatchQueue.main.async { completion(success) }
        }
        stateLock.unlock()
    }

    /// The caller's queue must serialize app-owned saves and removals.
    static func removeMatching(_ identity: Identity, at url: URL) -> Bool {
        do {
            var original = stat()
            guard url.path.withCString({ lstat($0, &original) }) == 0 else { return errno == ENOENT }
            guard original.st_mode & S_IFMT == S_IFREG else { return false }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            guard let current = Self.identity(of: data) else { return false }
            guard current == identity else { return true }
            var rechecked = stat()
            guard url.path.withCString({ lstat($0, &rechecked) }) == 0 else { return errno == ENOENT }
            guard rechecked.st_mode & S_IFMT == S_IFREG,
                  original.st_dev == rechecked.st_dev,
                  original.st_ino == rechecked.st_ino else { return false }
            try FileManager.default.removeItem(at: url)
            return true
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return true
        } catch {
            return false
        }
    }

    static func identity(of data: Data) -> Identity? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as NSDictionary? else { return nil }
        let png = properties[kCGImagePropertyPNGDictionary] as? NSDictionary
        let description = png?[kCGImagePropertyPNGDescription] as? String
        let prefix = ScreenshotRenderer.lastCaptureIDPrefix
        let id = description.flatMap { value -> UUID? in
            guard value.hasPrefix(prefix) else { return nil }
            return UUID(uuidString: String(value.dropFirst(prefix.count)))
        }
        return id.map { .tagged($0) } ?? .legacyDigest(Data(SHA256.hash(data: data)))
    }

    static func clear() {
        stateLock.lock()
        generation += 1
        pendingCapture = nil
        stateLock.unlock()
        if let withheldURL { try? FileManager.default.removeItem(at: withheldURL) }
        guard let fileURL else { return }
        try? FileManager.default.removeItem(at: fileURL)
    }

    private static func isCurrent(_ operation: Int) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return generation == operation
    }

    private static func finish(_ operation: Int, fileURL: URL, removeFile: Bool) {
        guard isCurrent(operation) else { return }
        if removeFile {
            try? FileManager.default.removeItem(at: fileURL)
        }
        stateLock.lock()
        if generation == operation {
            pendingCapture = nil
        }
        stateLock.unlock()
    }
}

/// Multiple editors may discard the same capture while another capture is
/// already pending; block only matching shortcut loads until all finish.
struct ScreenshotLastCaptureDiscardGate {
    private(set) var revision = 0
    private var counts: [ScreenshotLastCaptureStore.Identity: Int] = [:]

    mutating func begin(_ identity: ScreenshotLastCaptureStore.Identity) {
        revision &+= 1
        counts[identity, default: 0] += 1
    }

    mutating func end(_ identity: ScreenshotLastCaptureStore.Identity) {
        guard let count = counts[identity] else { return }
        revision &+= 1
        if count > 1 { counts[identity] = count - 1 }
        else { counts.removeValue(forKey: identity) }
    }

    func blocks(_ identity: ScreenshotLastCaptureStore.Identity?) -> Bool {
        guard let identity else { return false }
        return (counts[identity] ?? 0) > 0
    }
}
