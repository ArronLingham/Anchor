// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit

enum AppExitAction: String {
    case quit = "quitting Anchor"
    case restart = "restarting Anchor"
    case uninstall = "uninstalling Anchor"
}

/// A write already accepted by a utility has the same protection wherever
/// the user tries to stop its owner or the whole app.
enum ProtectedUtilityOperation: CaseIterable {
    case appUpdate, appRemoval, homebrew, cleanup, whatsapp, spaces, diskImageInstall, finderTransfer, transientPaste

    var feature: AppFeature? {
        switch self {
        case .appUpdate: return .appUpdates
        case .appRemoval: return .uninstaller
        case .homebrew: return .homebrew
        case .cleanup, .whatsapp: return .cleaner
        case .spaces: return .spacesOrder
        // Accepted file operations can finish after their observers are off.
        case .diskImageInstall, .finderTransfer, .transientPaste: return nil
        }
    }

    var instruction: String {
        switch self {
        case .appUpdate: return "Finish the app update"
        case .appRemoval: return "Finish removing the app"
        case .homebrew: return "Finish or cancel the package operation"
        case .cleanup: return "Finish the cleanup"
        case .whatsapp: return "Finish the WhatsApp file operation"
        case .spaces: return "Wait for the Spaces setting to finish changing"
        case .diskImageInstall: return "Wait for the disk image installation to finish"
        case .finderTransfer: return "Wait for the Finder transfer to finish"
        case .transientPaste: return "Wait for the clipboard paste to finish"
        }
    }

    var disableReason: String? {
        switch self {
        case .appUpdate: return "\(instruction) before disabling App Updates."
        case .appRemoval: return "\(instruction) before disabling the Uninstaller."
        case .homebrew: return "\(instruction) before disabling Homebrew."
        case .cleanup, .whatsapp: return "\(instruction) before disabling the Cleaner."
        case .spaces: return "\(instruction) before disabling it."
        case .diskImageInstall, .finderTransfer, .transientPaste: return nil
        }
    }

    func exitReason(_ action: AppExitAction) -> String {
        "\(instruction) before \(action.rawValue)."
    }

    static func blocking(feature: AppFeature? = nil, isActive: (Self) -> Bool) -> Self? {
        allCases.first { (feature == nil || $0.feature == feature) && isActive($0) }
    }
}

/// Keep each feature available until its own open capture work is resolved.
enum CaptureDisablementGuard {
    static func sharedCaptureReason(for feature: AppFeature, sharedCapture: Bool, enabling: Bool) -> String? {
        guard sharedCapture, [.screenshot, .screenRecorder, .colorPicker, .screenOCR].contains(feature) else { return nil }
        return enabling
            ? "Wait for the current capture to finish before enabling this feature."
            : "Wait for the current capture to finish before disabling this feature."
    }

    static func reason(for feature: AppFeature, screenshotEditor: Bool = false,
                       recorderEditor: Bool = false, mediaEditor: Bool = false,
                       recording: Bool = false, screenshotPreview: Bool = false,
                       screenshotWork: Bool = false, sharedCapture: Bool = false) -> String? {
        if let reason = sharedCaptureReason(for: feature, sharedCapture: sharedCapture, enabling: false) { return reason }
        switch feature {
        case .screenshot where screenshotEditor:
            return "Save or close the open screenshot editor before disabling Screenshot."
        case .screenshot where screenshotPreview:
            return "Save or close the screenshot preview before disabling Screenshot."
        case .screenshot where screenshotWork:
            return "Wait for the screenshot to finish processing before disabling Screenshot."
        case .screenRecorder where recording:
            return "Finish or cancel the recording before disabling Screen Recorder."
        case .screenRecorder where recorderEditor:
            return "Save or close the open recording editor before disabling Screen Recorder."
        case .mediaTools where mediaEditor:
            return "Save or close the open media recording editor before disabling Media Tools."
        default:
            return nil
        }
    }

    static func relaunchReason(recording: Bool = false, editorOpen: Bool = false,
                               screenshotPreview: Bool = false, captureInProgress: Bool = false,
                               action: AppExitAction = .restart) -> String? {
        let ending = "before \(action.rawValue)."
        if recording { return "Finish or cancel the recording \(ending)" }
        if editorOpen { return "Save or close the capture editor \(ending)" }
        if screenshotPreview { return "Save or close the screenshot preview \(ending)" }
        if captureInProgress { return "Wait for the current capture to finish \(ending)" }
        return nil
    }
}

/// Bridges the pure feature catalog to the live singletons. Every binding is
/// a closure, so merely mentioning a feature never instantiates its service:
/// a service only comes to life when its binding runs, and syncAtLaunch skips
/// unavailable features entirely — switched off in the hub means nothing
/// loads and nothing runs after the next launch. Main thread only, like the
/// services it drives.
final class FeatureRuntime: ObservableObject {
    static let shared = FeatureRuntime()

    /// Bumped on every availability change; views observing the runtime
    /// re-read the catalog when it moves.
    @Published private(set) var revision = 0

    /// Tracks bindings actually visited in this process. Heavy on-demand
    /// services release through FeatureServicePool; stable system callback
    /// bridges can finish unloading with a restart.
    private var loadedThisSession = Set<AppFeature>()

    /// What was installed when the app came up and has not been installed
    /// again since. A feature installed later in the session, a reinstall
    /// included, has not had its chance yet, so it is never offered for
    /// uninstalling as unused until the next launch.
    private var offerableThisSession = Set(AppFeature.allCases.filter(\.isAvailable))

    private var appliedAvailability = Set(AppFeature.allCases.filter(\.isAvailable))

    private let serviceBindings: [AppFeature: () -> Void]
    private let isOperationActive: (ProtectedUtilityOperation) -> Bool
    private let reserveHostTermination: () -> UtilityWorkspace.HostTerminationReservation
    private var terminationPreauthorized = false
    private var releaseHostTermination: (() -> Void)?
    private var deferredActionGenerations: [AppFeature: UUID] = [:]
    let systemActions = SystemActionExitGate()

    /// Main-thread mutation entry points check this before publishing their
    /// busy state. Exit preflight samples the same state on the main thread.
    var canStartProtectedOperation: Bool {
        releaseHostTermination == nil && !terminationPreauthorized && !SelfUninstall.isUninstalling
    }

    /// A main-thread action handed between two tools survives ordinary UI
    /// dismissal, but must belong to the same enabled sessions when run.
    func deferredAction(from source: AppFeature, to target: AppFeature,
                        run: @escaping () -> Void) -> (() -> Void)? {
        guard let exit = systemActions.capture(),
              let isCurrent = deferredFeatureAdmission(from: source, to: target) else { return nil }
        return { [weak self] in
            guard self?.systemActions.accepts(exit) == true, isCurrent() else { return }
            run()
        }
    }

    func deferredFeatureAdmission(from source: AppFeature, to target: AppFeature) -> (() -> Bool)? {
        let owners: Set<AppFeature> = [source, target]
        guard owners.allSatisfy(\.isAvailable) else { return nil }
        let tickets = owners.map { feature in
            let generation = deferredActionGenerations[feature] ?? UUID()
            deferredActionGenerations[feature] = generation
            return (feature, generation)
        }
        return { [weak self] in
            guard let self else { return false }
            return tickets.allSatisfy { $0.0.isAvailable && self.deferredActionGenerations[$0.0] == $0.1 }
        }
    }

    /// Injected bindings keep lifecycle tests independent of input hooks,
    /// camera permissions and other real hardware.
    init(bindings: [AppFeature: () -> Void]? = nil,
         isOperationActive: ((ProtectedUtilityOperation) -> Bool)? = nil,
         reserveHostTermination: (() -> UtilityWorkspace.HostTerminationReservation)? = nil) {
        serviceBindings = bindings ?? Self.bindings
        self.isOperationActive = isOperationActive ?? Self.readOperationStatus
        self.reserveHostTermination = reserveHostTermination ?? {
            UtilityWorkspace.shared.onReserveHostTermination?() ?? .ready(release: {})
        }
    }

    /// True while something that loaded this session is now uninstalled, so
    /// a restart would actually unload it. Features already uninstalled when
    /// the app came up never loaded, so they need no restart.
    var needsRestartToUnload: Bool {
        let unloadable: Set<AppFeature> = [.quickLauncher, .colorPicker, .screenOCR,
            .mediaTools, .cleaner, .uninstaller, .homebrew, .appUpdates, .screenshot,
            .cameraPreview, .scratchpad, .commandBar, .screenRecorder, .clipboardHistory,
            .killProcess, .portManager]
        return FeatureServicePool.shared.needsRestartToRelease
            || loadedThisSession.contains { !$0.isAvailable && !unloadable.contains($0) }
    }

    /// Relaunches the app in place: a detached helper waits for this process
    /// to be gone and only then reopens it, so the fresh instance starts
    /// without the uninstalled features.
    ///
    /// It waits for the process rather than for a fixed moment because
    /// quitting flushes the clipboard history and every other pending write
    /// first: a reopen that arrives while the app is still here does nothing,
    /// and the restart ends as a plain quit.
    func relaunchApp(beforeTermination: () -> Void = {}) {
        if let reason = reserveTermination(for: .restart) {
            QuickToolHUD.show(icon: "exclamationmark.triangle", message: reason)
            return
        }
        if let reason = Self.prepareRelaunch(blockedReason: nil,
                                             startHelper: startRelaunchHelper,
                                             beforeTermination: beforeTermination) {
            cancelTerminationReservation()
            QuickToolHUD.show(icon: "exclamationmark.triangle", message: reason)
            return
        }
        terminateAfterPreflight()
    }

    /// Import writes its preferences only after the safety check and after a
    /// helper is ready to reopen the app.
    static func prepareRelaunch(blockedReason: String?, startHelper: () -> Bool,
                                beforeTermination: () -> Void) -> String? {
        if let blockedReason { return blockedReason }
        guard startHelper() else { return "Anchor could not start its restart helper. Try again." }
        beforeTermination()
        return nil
    }

    func shouldAllowTermination() -> Bool {
        if terminationPreauthorized { return true }
        guard let reason = reserveTermination(for: .quit) else { return true }
        QuickToolHUD.show(icon: "exclamationmark.triangle", message: reason)
        return false
    }

    /// A successful reservation closes native and utility admission before
    /// any exit helper is staged.
    func reserveTermination(for action: AppExitAction) -> String? {
        if let reason = terminationBlockedReason(for: action) { return reason }
        switch reserveHostTermination() {
        case .blocked(let reason): return reason
        case .ready(let release):
            // A worker may have entered a system call after the preflight
            // sampled it. Reserving here makes the final decision atomic.
            guard systemActions.reserveExit() else {
                release()
                return systemActionExitReason(for: action)
            }
            releaseHostTermination = release
            return nil
        }
    }

    func cancelTerminationReservation() {
        let release = releaseHostTermination
        releaseHostTermination = nil
        if release != nil { systemActions.cancelExit() }
        release?()
    }

    /// The delegate must not repeat preflight after a settings import has
    /// committed its preferences or an exit helper is already staged.
    func terminateAfterPreflight(_ terminate: () -> Void = { NSApp.terminate(nil) }) {
        terminationPreauthorized = true
        defer {
            terminationPreauthorized = false
            cancelTerminationReservation()
        }
        terminate()
    }

    func terminationBlockedReason(for action: AppExitAction) -> String? {
        if action == .quit, terminationPreauthorized { return nil }
        if SelfUninstall.isUninstalling { return "Wait for Anchor to finish uninstalling." }
        if releaseHostTermination != nil { return "Anchor is already preparing to close." }
        if systemActions.hasActiveAction { return systemActionExitReason(for: action) }
        let recorder = ScreenRecorderService.existing
        let screenshot = ScreenshotService.existing
        if let reason = CaptureDisablementGuard.relaunchReason(
            recording: recorder?.hasActiveCapture == true,
            editorOpen: screenshot?.hasOpenEditors == true
                || recorder?.hasOpenEditors(ownedBy: .screenRecorder) == true
                || recorder?.hasOpenEditors(ownedBy: .mediaTools) == true,
            screenshotPreview: screenshot?.hasOpenPreview == true,
            captureInProgress: screenshot?.hasInFlightCaptureWork == true
                || ScreenCaptureService.existing?.hasCommittedCapture == true,
            action: action) {
            return reason
        }
        if let operation = ProtectedUtilityOperation.blocking(isActive: isOperationActive) {
            return operation.exitReason(action)
        }
        let ending = "before \(action.rawValue)."
        if ScratchpadService.existing?.prepareForDisable() == false {
            return "Close any Scratchpad dialog and save its changes \(ending)"
        }
        if RecentCaptureService.existing?.prepareForDisable() == false {
            return "Recent captures could not be saved. Retry \(ending)"
        }
        if ClipboardHistoryService.existing?.prepareForDisable() == false {
            return "Clipboard history could not be saved. Retry \(ending)"
        }
        return nil
    }

    private func systemActionExitReason(for action: AppExitAction) -> String {
        "Wait for the current system action to finish before \(action.rawValue)."
    }

    private static func readOperationStatus(_ operation: ProtectedUtilityOperation) -> Bool {
        switch operation {
        case .appUpdate: return AppUpdatesService.existing?.isApplyingUpdates == true
        case .appRemoval: return AppUninstaller.existing?.isRemoving == true
        case .homebrew:
            return HomebrewManager.existing?.operation != nil || HomebrewManager.existing?.isTrustingTap == true
        case .cleanup: return JunkCleaner.existing?.phase == .cleaning
        case .whatsapp:
            return WhatsAppDownloadManager.existing?.phase == .cleaning
                || WhatsAppDownloadOrganizer.existing?.isBusy == true
        case .spaces: return NativeSpacesOrder.existing?.isApplying == true
        case .diskImageInstall: return DiskImageInstallerService.existing?.isInstalling == true
        case .finderTransfer: return FinderCutPaste.hasActiveTransfer
        case .transientPaste: return TransientPaste.hasActivePaste
        }
    }

    private func startRelaunchHelper() -> Bool {
        let path = Bundle.main.bundlePath
        // Its own session: the reopen fires after we terminate, so the child
        // has to outlive the session it was started from. It gives up if we
        // are somehow still here after twenty seconds, so a quit that never
        // happens cannot reopen the app long afterwards.
        let script = """
            waited=0
            while kill -0 "$1" 2>/dev/null && [ "$waited" -lt 100 ]; do
                sleep 0.2
                waited=$((waited + 1))
            done
            kill -0 "$1" 2>/dev/null || /usr/bin/open "$2"
            """
        let pid = String(ProcessInfo.processInfo.processIdentifier)
        return (try? DetachedProcess.spawn(
            "/bin/sh", ["-c", script, "vorssaint-relaunch", pid, path])) != nil
    }

    func isAvailable(_ feature: AppFeature) -> Bool { feature.isAvailable }

    var availableCount: Int { AppFeature.allCases.filter(\.isAvailable).count }

    /// How many features this Mac can end up with. Counting against the whole
    /// catalog instead would leave the hub's install-all button forever one
    /// short of its own disabled condition on a Mac missing some hardware.
    /// An install that predates the check still counts, so the tally can
    /// never read more installed than installable.
    var installableCount: Int {
        AppFeature.allCases.filter { $0.isHardwareSupported || $0.isAvailable }.count
    }

    /// The one gate every install passes, whichever surface asks: the hub
    /// row, the hub's install-all button, a preset and the first-run picker
    /// all decide here. A feature the Mac cannot run never installs, so a
    /// disabled row cannot be walked around from the button above it.
    ///
    /// Unsupported hardware cannot be enabled. Disabling also waits for a
    /// protected write transaction, so Off never discards unsaved work.
    private func mayFlip(_ feature: AppFeature, to available: Bool) -> Bool {
        guard feature.isAvailable != available else { return false }
        if available, let reason = CaptureDisablementGuard.sharedCaptureReason(
            for: feature, sharedCapture: ScreenCaptureService.existing?.hasCommittedCapture == true, enabling: true) {
            UtilityWorkspace.shared.reportFeatureNotice(reason)
            return false
        }
        if !available, let reason = disableBlockedReason(feature) {
            UtilityWorkspace.shared.reportFeatureNotice(reason)
            return false
        }
        return !available || feature.isHardwareSupported
    }

    /// Preserve an in-progress package transaction or an unsaved document.
    /// This is a visible refusal to turn off, never a false Off indicator.
    private func disableBlockedReason(_ feature: AppFeature) -> String? {
        switch feature {
        case .screenshot, .screenRecorder, .mediaTools, .colorPicker, .screenOCR:
            let recorder = ScreenRecorderService.existing
            if let reason = CaptureDisablementGuard.reason(
                for: feature,
                screenshotEditor: ScreenshotService.existing?.hasOpenEditors == true,
                recorderEditor: recorder?.hasOpenEditors(ownedBy: .screenRecorder) == true,
                mediaEditor: recorder?.hasOpenEditors(ownedBy: .mediaTools) == true,
                recording: recorder?.hasActiveCapture == true,
                screenshotPreview: ScreenshotService.existing?.hasOpenPreview == true,
                screenshotWork: ScreenshotService.existing?.hasInFlightCaptureWork == true,
                sharedCapture: ScreenCaptureService.existing?.hasCommittedCapture == true) {
                return reason
            }
        default: break
        }
        if let reason = ProtectedUtilityOperation.blocking(feature: feature, isActive: isOperationActive)?.disableReason {
            return reason
        }
        switch feature {
        case .scratchpad:
            if ScratchpadService.existing?.prepareForDisable() == false {
                return "Scratchpad could not save its edits. Close any open dialog and retry saving before disabling it."
            }
        case .clipboardHistory:
            if ClipboardHistoryService.existing?.prepareForDisable() == false {
                return "Clipboard history could not be saved. Retry before disabling it."
            }
        case .screenshot, .screenRecorder:
            if RecentCaptureService.existing?.prepareForDisable() == false {
                return "Recent captures could not be saved. Retry before disabling capture tools."
            }
        default: break
        }
        return nil
    }

    /// Flipping availability runs each feature's binding immediately, in the
    /// order given: off tears every resource down on the spot, while a first
    /// install turns on the feature's main control. Saved choices survive a
    /// reinstall. One row, the "all" buttons and the Dynamic Island leaving
    /// with its extensions all pass through here, with one revision bump.
    /// Install all leaves enable keys alone: it would otherwise switch on
    /// intrusive features nobody picked, such as focus follows mouse.
    func setAvailable(_ features: [AppFeature], _ available: Bool,
                      enablingFirstInstalls: Bool = true) {
        UtilityWorkspace.shared.clearFeatureNotice()
        var changed = false
        let firstIslandInstall = available && features.contains(.notch)
            && mayFlip(.notch, to: true)
            && !UtilityPreferences.standard.bool(forKey: DefaultsKey.notchInitialExtensionsInstalled)
        let savedValues = savedPreferences()
        // A parent switch never opts into companions. Each extension has
        // its own switch; presets are the explicit way to enable a group.
        for feature in features where mayFlip(feature, to: available) {
            if available && enablingFirstInstalls {
                feature.enableOnFirstInstall(in: UtilityPreferences.standard, savedValues: savedValues)
            }
            UtilityPreferences.standard.set(available, forKey: feature.availabilityKey)
            if !available { deferredActionGenerations.removeValue(forKey: feature) }
            if available {
                if serviceBindings[feature] != nil && feature != .quickToggles { loadedThisSession.insert(feature) }
                offerableThisSession.remove(feature)
            }
            UtilityWorkspace.shared.prepareOwnership()
            serviceBindings[feature]?()
            changed = true
        }
        if firstIslandInstall && AppFeature.notch.isAvailable {
            UtilityPreferences.standard.set(true, forKey: DefaultsKey.notchInitialExtensionsInstalled)
        }
        if changed { finishAvailabilityChange() }
    }

    /// Applies a hub preset: its features become the installed set, with
    /// their enable keys switched on so they work right away, and everything
    /// else uninstalls. Nothing is deleted, so any feature returns with one
    /// click, settings intact.
    func apply(_ preset: FeaturePreset) {
        replaceAvailable(with: preset.features, enabling: preset.enableKeys)
    }

    /// Replaces the installed set after the first-run picker. It uses the same
    /// availability layer as the hub, so unselected features disappear without
    /// losing any of their settings.
    func replaceAvailable(with selected: Set<AppFeature>, enabling keys: [String] = []) {
        UtilityWorkspace.shared.clearFeatureNotice()
        for key in keys {
            UtilityPreferences.standard.set(true, forKey: key)
        }
        let savedValues = savedPreferences()
        for feature in AppFeature.allCases
        where mayFlip(feature, to: selected.contains(feature)) {
            let joins = selected.contains(feature)
            if joins {
                feature.enableOnFirstInstall(in: UtilityPreferences.standard, savedValues: savedValues)
            }
            UtilityPreferences.standard.set(joins, forKey: feature.availabilityKey)
            if !joins { deferredActionGenerations.removeValue(forKey: feature) }
            if joins {
                if serviceBindings[feature] != nil && feature != .quickToggles { loadedThisSession.insert(feature) }
                offerableThisSession.remove(feature)
            }
            UtilityWorkspace.shared.prepareOwnership()
            serviceBindings[feature]?()
        }
        // Features that stayed installed still need a sync: their enable
        // keys may have just flipped on. Syncs are idempotent, so a repeat
        // for the ones handled above costs nothing. A selected feature the
        // gate refused is not installed, so it is skipped like any other
        // unavailable one and its service never comes to life.
        for feature in selected where feature.isAvailable {
            UtilityWorkspace.shared.prepareOwnership()
            serviceBindings[feature]?()
        }
        if selected.contains(.notch) && AppFeature.notch.isAvailable {
            UtilityPreferences.standard.set(true, forKey: DefaultsKey.notchInitialExtensionsInstalled)
        }
        finishAvailabilityChange()
    }

    /// Installed switches that were never once turned on, for the Features
    /// page to offer as one batch, minus the ones the person chose to keep.
    func neverSwitchedOnFeatures() -> [AppFeature] {
        let saved = savedPreferences()
        let kept = Self.keptFeatures()
        return AppFeature.neverSwitchedOn(isAvailable: \.isAvailable,
                                          boolFor: UtilityPreferences.standard.bool(forKey:),
                                          isSaved: { saved[$0] != nil })
            .filter { offerableThisSession.contains($0) && !kept.contains($0) }
    }

    /// Stops offering these features as unused. A later one that turns out
    /// never used is still offered, on its own merits.
    func keep(_ features: [AppFeature]) {
        let kept = Self.keptFeatures().union(features)
        UtilityPreferences.standard.set(kept.map(\.rawValue).sorted().joined(separator: ","),
                                  forKey: DefaultsKey.featureHubKeptFeatures)
    }

    private static func keptFeatures() -> Set<AppFeature> {
        Set((UtilityPreferences.standard.string(forKey: DefaultsKey.featureHubKeptFeatures) ?? "")
            .split(separator: ",")
            .compactMap { AppFeature(rawValue: String($0)) })
    }

    /// Bulk install or uninstall for the hub's "all" buttons.
    func setAllAvailable(_ available: Bool) {
        setAvailable(AppFeature.allCases, available, enablingFirstInstalls: false)
    }

    func savedPreferences() -> [String: Any] {
        let domain = UtilityPreferences.domainName
        return UtilityPreferences.standard.persistentDomain(forName: domain) ?? [:]
    }

    /// Launch path: replaces the old unconditional sync block. Only available
    /// features get their binding run, so nothing else even instantiates.
    func syncAtLaunch() {
        // Recovery is independent of feature availability: a disconnected
        // microphone previously muted by Anchor still needs its level back.
        MicMuteService.recoverAtLaunchIfNeeded()
        BluetoothSleepService.recoverAtLaunchIfNeeded()
        SuperKeyService.recoverAtLaunchIfNeeded()
        if !DockAutohideHold.reconcilePendingRecovery() {
            UtilityWorkspace.shared.reportFeatureNotice(DockAutohideHold.recoveryNotice)
        }
        appliedAvailability = Set(AppFeature.allCases.filter(\.isAvailable))
        for feature in AppFeature.allCases where feature.isAvailable {
            // Quick Toggles' binding only advances a lightweight session gate;
            // it does not construct its on-demand service or require restart.
            if serviceBindings[feature] != nil && feature != .quickToggles { loadedThisSession.insert(feature) }
            UtilityWorkspace.shared.prepareOwnership()
            serviceBindings[feature]?()
        }
    }

    /// Re-syncs a set of features (used by the permission sinks); skips
    /// unavailable ones so their singletons never come to life.
    func sync(_ features: [AppFeature]) {
        for feature in features where feature.isAvailable {
            UtilityWorkspace.shared.prepareOwnership()
            serviceBindings[feature]?()
        }
    }

    func reconcileAvailability() {
        let current = Set(AppFeature.allCases.filter(\.isAvailable))
        let changed = appliedAvailability.symmetricDifference(current)
        guard !changed.isEmpty else { return }
        for feature in AppFeature.allCases where changed.contains(feature) {
            if !feature.isAvailable { deferredActionGenerations.removeValue(forKey: feature) }
            if feature.isAvailable, let reason = CaptureDisablementGuard.sharedCaptureReason(
                for: feature, sharedCapture: ScreenCaptureService.existing?.hasCommittedCapture == true, enabling: true) {
                UtilityPreferences.standard.set(false, forKey: feature.availabilityKey)
                UtilityWorkspace.shared.reportFeatureNotice(reason)
                continue
            }
            if !feature.isAvailable, let reason = disableBlockedReason(feature) {
                UtilityPreferences.standard.set(true, forKey: feature.availabilityKey)
                UtilityWorkspace.shared.reportFeatureNotice(reason)
                if feature == .cleaner {
                    // Child switches may have changed while Cleaner briefly
                    // appeared off; apply their current state after restoring it.
                    UtilityWorkspace.shared.prepareOwnership()
                    serviceBindings[feature]?()
                }
                if feature == .screenshot {
                    // A transient external Off may already have invalidated
                    // queued presentations before protected work restored On.
                    ScreenshotService.existing?.syncWithPreferences()
                }
                continue
            }
            UtilityWorkspace.shared.prepareOwnership()
            serviceBindings[feature]?()
        }
        finishAvailabilityChange()
    }

    /// One bump for Settings, and the Command Bar drops rows of features that
    /// just left the hub so a pin cannot linger as a bare id.
    private func finishAvailabilityChange() {
        let current = Set(AppFeature.allCases.filter(\.isAvailable))
        let disabled = !appliedAvailability.subtracting(current).isEmpty
        appliedAvailability = current
        UtilityWorkspace.shared.releaseDisabledFeatureViews(disabling: disabled)
        revision += 1
        // Updating the library must never initialize an off Command Bar.
        CommandBarService.existing?.noteHubChange()
        if AppFeature.notch.isAvailable { serviceBindings[.notch]?() }
        FeatureServicePool.shared.releaseUnused()
    }

    /// What each feature must re-evaluate when its availability (or a
    /// permission it depends on) changes. Most on-demand tools have no binding;
    /// Media only binds so uninstalling it can cancel work already in flight.
    private static let bindings: [AppFeature: () -> Void] = [
        .switcher: {
            WindowUseTracker.shared.syncWithFeatures()
            AppSwitcher.shared.syncWithPreferences()
        },
        .dockPreview: { DockPreviewService.shared.syncWithPreferences() },
        .dockClick: { DockClickService.shared.syncWithPreferences() },
        .windowMaximizer: { WindowMaximizer.shared.syncWithPreferences() },
        .windowLayout: {
            WindowUseTracker.shared.syncWithFeatures()
            WindowLayoutService.shared.syncWithPreferences()
        },
        .autoQuit: { AutoQuitService.shared.syncWithPreferences() },
        .spacesOrder: {
            if AppFeature.spacesOrder.isAvailable { NativeSpacesOrder.shared.start() }
            else { NativeSpacesOrder.shared.stop() }
        },
        .scrollInverter: { ScrollInverter.shared.syncWithPreferences() },
        .scrollHorizontal: { ScrollInverter.shared.syncWithPreferences() },
        .focusFollowsMouse: { FocusFollowsMouseService.shared.syncWithPreferences() },
        .smoothScroll: { SmoothScrollService.shared.syncWithPreferences() },
        .linearScroll: { ScrollInverter.shared.syncWithPreferences() },
        .mouseAcceleration: { MouseAccelerationService.shared.syncWithPreferences() },
        .mouseNavigation: { MouseNavigationService.shared.syncWithPreferences() },
        .mouseButtonShortcuts: { MouseButtonShortcutService.shared.syncWithPreferences() },
        .middleClick: { MiddleClickService.shared.syncWithPreferences() },
        .mouseClickDebounce: { MouseClickDebounceService.shared.syncWithPreferences() },
        .keyboardDebounce: { KeyboardDebounceService.shared.syncWithPreferences() },
        .quitWindowProtection: { QuitProtectionService.shared.syncWithPreferences() },
        .superKey: { SuperKeyService.shared.syncWithPreferences() },
        .textSnippets: {
            TextSnippetService.shared.syncWithPreferences()
            SnippetLibraryService.shared.syncWithPreferences()
        },
        .clipboardHistory: {
            ClipboardHistoryService.noteAvailabilityChange()
            // Auto-clear can be enabled without recording history. Do not read
            // the saved history or retain its caches just to start that tool.
            if AppFeature.clipboardHistory.isAvailable,
               UtilityPreferences.standard.bool(forKey: DefaultsKey.clipboardHistoryEnabled) {
                ClipboardHistoryService.shared.syncWithPreferences()
            } else {
                ClipboardHistoryService.existing?.syncWithPreferences()
            }
            // Auto clear rides the clipboard feature's availability but not its
            // capture toggle: uninstalling the feature stops it, turning history
            // off does not.
            ClipboardAutoClearService.shared.syncWithPreferences()
        },
        .cleaningMode: {
            CleaningModeManager.syncAvailability()
            if !AppFeature.cleaningMode.isAvailable { CleaningModeManager.existing?.deactivate() }
        },
        .uninstaller: {
            DeletedAppWatcher.shared.sync()
            if !AppFeature.uninstaller.isAvailable { AppUninstaller.existing?.reset() }
        },
        .homebrew: {
            if !AppFeature.homebrew.isAvailable,
               !AppFeature.appUpdates.isAvailable, !AppFeature.uninstaller.isAvailable {
                _ = HomebrewManager.existing?.releaseResources()
            }
        },
        .portManager: {
            if !AppFeature.portManager.isAvailable { _ = PortManagerService.existing?.releaseResources() }
        },
        .killProcess: {
            if !AppFeature.killProcess.isAvailable { _ = KillProcessService.existing?.releaseResources() }
        },
        .mediaTools: {
            NotchFileToolsService.shared.syncWithPreferences()
            guard !AppFeature.mediaTools.isAvailable else { return }
            MediaService.shared.cancel()
            ScreenRecorderService.shared.closeEditors(ownedBy: .mediaTools)
        },
        .pastePlain: { PastePlainService.shared.syncWithPreferences() },
        .finderCutPaste: { FinderCutPaste.shared.syncWithPreferences() },
        .finderRename: { FinderRenameService.shared.syncWithPreferences() },
        .shelf: {
            ShelfService.syncRuntime()
            NotchFileToolsService.shared.syncWithPreferences()
        },
        .urlCleaner: { URLCleanerService.shared.syncWithPreferences() },
        .diskImageInstaller: { DiskImageInstallerService.shared.syncWithPreferences() },
        .mixer: {
            PreciseVolumeRollerService.shared.syncWithPreferences()
            AppVolumeMixer.shared.syncWithPreferences()
            AudioInputDeviceManager.shared.syncWithPreferences()
        },
        .soundOutputSwitcher: {
            AppVolumeMixer.shared.syncWithPreferences()
            SoundOutputSwitcher.shared.syncWithPreferences()
        },
        .audioPriority: {
            // Priority owns no sibling CoreAudio listener stack. Keep the
            // shared system-device observers alive even when Volume mixer is
            // not installed, then start/stop the policy that consumes them.
            AppVolumeMixer.shared.syncWithPreferences()
            AudioInputDeviceManager.shared.syncWithPreferences()
            AudioPriorityService.shared.syncWithPreferences()
        },
        .micMute: { MicMuteService.shared.syncWithPreferences() },
        .musicBlock: { MusicLaunchBlocker.shared.syncWithPreferences() },
        .keepAwake: {
            KeepAwakeManager.shared.syncWithFeatures()
            HotkeyManager.shared.syncWithPreferences()
        },
        .brightness: { BrightnessService.shared.syncWithPreferences() },
        .extraBrightness: { ExtraBrightnessService.shared.syncWithPreferences() },
        .bluetoothSleep: { BluetoothSleepService.shared.syncWithPreferences() },
        .quickLauncher: { QuickLauncherService.syncAvailability() },
        .quickToggles: { QuickTogglesService.syncAvailability() },
        .colorPicker: {
            ScreenCaptureService.shared.syncWithPreferences()
        },
        .screenOCR: {
            ScreenCaptureService.shared.syncWithPreferences()
            ScreenTextService.shared.syncWithPreferences()
        },
        .screenshot: {
            ScreenCaptureService.shared.syncWithPreferences()
            ScreenshotService.shared.syncWithPreferences()
            RecentCaptureService.shared.syncWithPreferences()
        },
        .screenRecorder: {
            ScreenCaptureService.shared.syncWithPreferences()
            ScreenRecorderService.shared.syncWithPreferences()
            RecentCaptureService.shared.syncWithPreferences()
        },
        .cameraPreview: { CameraPreviewService.shared.syncWithPreferences() },
        .wallpaper: { WallpaperService.shared.syncWithPreferences() },
        .radialMenu: { RadialMenuService.shared.syncWithPreferences() },
        .notch: { NotchService.shared.syncWithPreferences() },
        .notchGestures: {
            if AppFeature.notch.isAvailable { NotchService.shared.syncWithPreferences() }
        },
        .notchTimer: {
            if AppFeature.notch.isAvailable { NotchService.shared.syncWithPreferences() }
            else { NotchTimerService.shared.stop() }
        },
        .notchAccessories: {
            if AppFeature.notch.isAvailable { NotchService.shared.syncWithPreferences() }
            else { NotchAccessoryService.shared.stop() }
        },
        .notchLyrics: {
            if !NotchLyricsSupport.isEnabled() { NotchLyricsService.shared.stop() }
        },
        .notchQueue: { NotchMusicService.shared.syncQueuePreference() },
        .notchLiveEqualizer: { NotchAudioLevelService.shared.syncWithPreferences() },
        .notchNotifications: {
            if AppFeature.notch.isAvailable { NotchService.shared.syncWithPreferences() }
            else { NotchNotificationService.shared.stop() }
        },
        .notchDownloads: {
            if AppFeature.notch.isAvailable { NotchService.shared.syncWithPreferences() }
            else { NotchDownloadService.shared.stop() }
        },
        .notchCalendar: {
            if AppFeature.notch.isAvailable { NotchService.shared.syncWithPreferences() }
            else { NotchCalendarService.shared.stop() }
        },
        .notchAgents: {
            if AppFeature.notch.isAvailable { NotchService.shared.syncWithPreferences() }
            else { AgentUsageService.shared.stop() }
        },
        .notchWatch: {
            if AppFeature.notch.isAvailable { NotchService.shared.syncWithPreferences() }
            else { NotchWatchService.shared.stop() }
        },
        // Leaving folds the wings it rests in, and coming back greets.
        .notchMascot: {
            if AppFeature.notch.isAvailable { NotchService.shared.syncWithPreferences() }
        },
        .scratchpad: { ScratchpadService.shared.syncWithPreferences() },
        .commandBar: { CommandBarService.shared.syncWithPreferences() },
        .cleaner: {
            if !AppFeature.cleaner.isAvailable { JunkCleaner.existing?.reset() }
            CleanerScheduler.shared.syncWithPreferences()
            WhatsAppDownloadScheduler.shared.syncWithPreferences()
            WhatsAppDownloadOrganizer.shared.syncWithPreferences()
            if !AppFeature.cleaner.isAvailable || !WhatsAppDownloadSupport.isEnabled {
                WhatsAppDownloadManager.shared.reset()
                WhatsAppDownloadOrganizer.shared.stop()
            }
        },
        .appUpdates: {
            AppUpdatesService.shared.syncWithPreferences()
            if !AppFeature.appUpdates.isAvailable { _ = AppUpdatesService.existing?.releaseResources() }
        },
        .monitorCPU: { FeatureRuntime.syncMonitor() },
        .monitorGPU: { FeatureRuntime.syncMonitor() },
        .monitorMemory: { FeatureRuntime.syncMonitor() },
        .monitorNetwork: { FeatureRuntime.syncMonitor() },
        .monitorDisk: { FeatureRuntime.syncMonitor() },
        .monitorPower: { FeatureRuntime.syncMonitor() },
        .connectedDevices: { SystemMonitor.shared.planDidChange() },
        .fanControl: {
            SystemMonitor.shared.planDidChange()
            let defaults = UtilityPreferences.standard
            let needsRecovery = defaults.bool(forKey: DefaultsKey.fanControlRecoveryNeeded)
            let hasRegisteredHelper = !(defaults.string(forKey: DefaultsKey.fanControlHelperVersion) ?? "").isEmpty
            if needsRecovery || (!AppFeature.fanControl.isAvailable && hasRegisteredHelper) {
                FanControlService.shared.syncWithPreferences()
            }
        },
    ]

    private static func syncMonitor() {
        SystemMonitor.shared.planDidChange()
        MonitorAlertService.shared.syncWithPreferences()
    }
}

/// Hardware a feature needs and this Mac may not have. One switch answers
/// both questions, so a feature can never be unsupported without a reason to
/// show for it, and a feature added here can never grey a row silently.
/// It lives beside the runtime rather than in the catalog because the answer
/// comes from a service, and the catalog stays a pure description.
extension AppFeature {
    /// Why this Mac cannot run the feature, ready to show. `nil` when it can,
    /// or when the feature depends on no hardware at all.
    var hardwareUnsupportedReason: String? {
        switch self {
        case .fanControl:
            return FanControlHardware.hasControllableFan
                ? nil : FeatureStrings.fanControl(L10n.shared.language).noFans
        default:
            return nil
        }
    }

    var isHardwareSupported: Bool { hardwareUnsupportedReason == nil }

    /// Why a feature list must refuse to install this feature, ready to show
    /// as a tooltip. `nil` once it is installed: the check reads hardware and
    /// can be wrong, so it is never allowed to strand an existing install
    /// behind a greyed row. Both the hub and the first-run picker read this,
    /// so neither can drift from the gate in `FeatureRuntime`.
    var installBlockedReason: String? {
        isAvailable ? nil : hardwareUnsupportedReason
    }
}
