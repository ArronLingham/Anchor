// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import ServiceManagement

/// Clears the app's own footprint on the system, for a clean uninstall.
///
/// Security note: every operation here is scoped to THIS app and nothing else.
/// The bundle id is a constant identifier (never user input), so the `tccutil`
/// call cannot be steered elsewhere; the login item and sudoers rule are the
/// app's own. The helper moves the app bundle to the Trash and removes
/// its preference domains and app-specific paths only after the app exits.
enum SelfUninstall {
    private(set) static var isUninstalling = false
    private static var bundleID: String { Bundle.main.bundleIdentifier ?? "com.arronlingham.Anchor" }

    /// Resets every TCC permission the app holds, drops the login item and the
    /// optional closed-lid sudoers rule, and leaves the app in place. Calls back
    /// on the main queue with whether the rule and permissions were removed.
    /// Used by "Clear all permissions".
    static func clearPermissions(completion: @escaping (Bool) -> Void) {
        func stop(sleepRestored: Bool = false) {
            DispatchQueue.main.async {
                if sleepRestored { KeepAwakeManager.shared.resumeAfterSystemTeardown() }
                Permissions.shared.refresh()
                FeatureRuntime.shared.sync(AppFeature.allCases)
                BrightnessService.shared.resumeInputTaps()
                completion(false)
            }
        }
        // Stop every input interceptor FIRST (on the main thread), then revoke.
        // Revoking Accessibility while a tap is live makes the tap callback hang
        // on an AX call and freezes the whole machine's input — see the note on
        // `suspendInputInterceptors`.
        DispatchQueue.main.async {
            guard FeatureRuntime.shared.canStartProtectedOperation else {
                completion(false)
                return
            }
            // Mouse acceleration keeps its recovery journal and guard here.
            // Only a full uninstall deletes that journal, so only it must wait
            // for a disconnected device to be restored.
            _ = suspendInputInterceptors()
            DispatchQueue.global(qos: .userInitiated).async {
                guard restoreSleepBeforeRemoval() else { stop(); return }
                guard detachFromSystem() else {
                    stop(sleepRestored: true)
                    return
                }
                removeSudoersRuleIfPresent { ruleRemoved in    // may show one admin prompt
                    let reset = resetTCC()
                    DispatchQueue.main.async {
                        // The published permissions still say granted. Read the
                        // reset state now, or a grant made before the next poll
                        // looks unchanged and the suspended taps never resume.
                        Permissions.shared.refresh()
                        // Sleep was restored directly, so the closed-lid session
                        // state is stale whether or not the reset finished.
                        KeepAwakeManager.shared.resumeAfterSystemTeardown()
                        if !ruleRemoved || !reset {
                            FeatureRuntime.shared.sync(AppFeature.allCases)
                        }
                        BrightnessService.shared.resumeInputTaps()
                        completion(ruleRemoved && reset)
                    }
                }
            }
        }
    }

    /// Clears permissions, removes preferences and saved state, sends the app
    /// bundle to the Trash and quits. Used by "Uninstall Vorssaint completely".
    /// A failure passes the message explaining what stopped it.
    static func uninstallCompletely(onFailure: @escaping (String) -> Void) {
        // A failed reset may have changed some grants. Recheck them before
        // rearming services in the app that remains installed.
        func stop(_ body: String, sleepRestored: Bool = false) {
            DispatchQueue.main.async {
                isUninstalling = false
                FeatureRuntime.shared.cancelTerminationReservation()
                if sleepRestored { KeepAwakeManager.shared.resumeAfterSystemTeardown() }
                Permissions.shared.refresh()
                FeatureRuntime.shared.sync(AppFeature.allCases)
                BrightnessService.shared.resumeInputTaps()
                onFailure(body)
            }
        }
        DispatchQueue.main.async {
            let app = Bundle.main.bundleURL.standardizedFileURL
            guard let identifier = Bundle.main.bundleIdentifier,
                  app.pathExtension == "app", Bundle.main.executableURL != nil else {
                onFailure(L10n.shared.s.advancedUninstallFailedBody)
                return
            }
            if let reason = FeatureRuntime.shared.reserveTermination(for: .uninstall) {
                onFailure(reason)
                return
            }
            isUninstalling = true
            guard suspendInputInterceptors() else {
                stop(L10n.shared.s.advancedUninstallFailedBody)
                return
            }
            DispatchQueue.global(qos: .userInitiated).async {
                // Sleep may still be restored through the rule, and a refused
                // rule removal must stop before anything else is removed. The
                // Adopt any legacy Space arrangement journal before removing it.
                guard LegacySpacesOrderRecovery.adopt(), restoreSleepBeforeRemoval() else {
                    stop(L10n.shared.s.advancedUninstallFailedBody)
                    return
                }
                removeSudoersRuleIfPresent { ruleRemoved in
                    guard ruleRemoved else {
                        stop(L10n.shared.s.advancedClearFailed, sleepRestored: true)
                        return
                    }
                    // The helper must be safely removed before permissions go;
                    // a failure here keeps the app's existing grants intact.
                    let fanHelperWasRegistered = FanControlService.hasRegisteredHelperForRemoval
                    guard detachFanControl() else {
                        stop(L10n.shared.s.advancedUninstallFailedBody, sleepRestored: true)
                        return
                    }
                    guard resetTCC() else {
                        // The app stays installed, so restore a helper that was
                        // registered before the attempted uninstall.
                        let fanReady = !fanHelperWasRegistered
                            || FanControlService.restoreRegistrationAfterFailedRemoval()
                        if fanReady {
                            stop(L10n.shared.s.advancedClearFailed, sleepRestored: true)
                        } else {
                            let warning = FeatureStrings.fanControl(L10n.shared.language).helperUnavailable
                            stop("\(L10n.shared.s.advancedClearFailed)\n\(warning)", sleepRestored: true)
                        }
                        return
                    }
                    do {
                        try stageRemoval(of: app, identifier: identifier)
                    } catch {
                        let fanReady = !fanHelperWasRegistered
                            || FanControlService.restoreRegistrationAfterFailedRemoval()
                        let message = L10n.shared.s.advancedUninstallFailedBody
                        let warning = FeatureStrings.fanControl(L10n.shared.language).helperUnavailable
                        stop(fanReady ? message : "\(message)\n\(warning)", sleepRestored: true)
                        return
                    }
                    // Preserve the saved login choice if the Trash move fails
                    // and the helper needs to reopen the installed app.
                    try? SMAppService.mainApp.unregister()
                    DispatchQueue.main.async { FeatureRuntime.shared.terminateAfterPreflight() }
                }
            }
        }
    }

    // MARK: - Steps (each scoped to this app only)

    /// Tears down every Accessibility-backed input interceptor. MUST run on the
    /// main thread and BEFORE permissions are reset: otherwise revoking
    /// Accessibility while an event tap is still live makes the tap's callback
    /// block on an AX call, which stalls the OS input queue and freezes the
    /// keyboard and clicks (only the mouse cursor keeps moving). Each `stop`/
    /// `suspend`/`deactivate` is idempotent, so calling it when a service is
    /// already off is a no-op.
    private static func suspendInputInterceptors() -> Bool {
        // Deactivating Cleaning Mode re-syncs the services it paused back to
        // their preferences, so it has to happen before the suspends below,
        // or it would re-arm the very taps this teardown just stopped.
        CleaningModeManager.shared.deactivateForSystemTeardown()
        ScrollInverter.shared.suspend()
        FocusFollowsMouseService.shared.stop()
        SmoothScrollService.shared.suspend()
        // Its machine-local recovery journal is deleted by a full uninstall,
        // so the uninstall cannot continue until every HID value is restored.
        let mouseAccelerationRestored = MouseAccelerationService.shared.stop()
        MouseNavigationService.shared.suspend()
        MouseButtonShortcutService.shared.suspend()
        WindowMaximizer.shared.stop(finishAcceptedChanges: false)
        WindowLayoutService.shared.suspend()
        PointerDisplayService.shared.suspend()
        AppSwitcher.shared.suspend()
        DockPreviewService.shared.stop()
        BrightnessService.shared.suspendInputTaps()
        AutoQuitService.shared.suspend()
        FinderCutPaste.shared.suspend()
        FinderRenameService.shared.suspend()
        KeyboardDebounceService.shared.suspend()
        MouseClickDebounceService.shared.suspend()
        // Also takes the Super key mapping back out, synchronously, so the
        // key is never left remapped behind a tap that is about to die.
        SuperKeyService.shared.suspend()
        DockClickService.shared.suspend()
        MiddleClickService.shared.suspend()
        QuitProtectionService.shared.suspend()
        PastePlainService.shared.suspend()
        SnippetLibraryService.shared.suspend()
        TextSnippetService.shared.suspend()
        ScreenCaptureService.shared.suspend()
        RecentCaptureService.shared.suspend()
        QuickLauncherService.shared.suspend()
        ScreenTextService.shared.suspend()
        CameraPreviewService.shared.suspend()
        RadialMenuService.shared.suspend()
        ScratchpadService.shared.suspend()
        CommandBarService.shared.suspend()
        PreciseVolumeRollerService.shared.suspend()
        // Leaving the mic cut after the app is gone would strand the user
        // with a silent input and no indicator anywhere.
        MicMuteService.shared.unmuteForTeardown()
        MicMuteService.shared.suspend()
        return mouseAccelerationRestored
    }

    @discardableResult
    private static func detachFromSystem() -> Bool {
        guard detachFanControl() else { return false }
        detachLoginItem()
        return true
    }

    private static func detachFanControl() -> Bool {
        FanControlService.restoreAndUnregisterForRemoval()
    }

    private static func detachLoginItem() {
        // Unregister the login item (scoped to our bundle id). The stored
        // intent goes with it, or the startup repair would quietly register
        // the item again after the user asked for a clean detach.
        UtilityPreferences.standard.set(false, forKey: DefaultsKey.launchAtLoginWanted)
        try? SMAppService.mainApp.unregister()
    }

    /// Puts normal sleep back before the app goes.
    ///
    /// `KeepAwakeManager` is allowed to give up on a failed revert when the app
    /// is merely quitting, because "the next start repairs a revert that was
    /// missed". Removal is the one exit with no next start, and the flag that
    /// would trigger that repair is deleted with the rest of the preferences a
    /// moment later — so a reinstall does not fix it either, since recovery
    /// reads the flag before it reads the setting. This is the last chance
    /// anything has, which is why it may ask for the password the launch-time
    /// recovery would have asked for.
    private static func restoreSleepBeforeRemoval() -> Bool {
        guard UtilityPreferences.standard.bool(forKey: DefaultsKey.sleepDisabledFlag) else { return true }
        // The flag can outlive the setting, so a stale one must not put a
        // password dialog in front of someone uninstalling. Only a reading that
        // answered, and answered "off", is allowed to skip the rest: a probe
        // that failed says nothing. Going on then costs a no-op call, and a
        // dialog only if that call fails too — the case where sleep really may
        // still be off with nothing else left to put it back.
        let probe = Shell.run("/usr/bin/pmset", ["-g"])
        if probe.status == 0, !SudoersSupport.sleepDisabled(inPmsetOutput: probe.output) {
            return true
        }
        if Sudoers.pmsetDisableSleep(false) { return true }
        guard AdminShell.runSync("pmset disablesleep 0",
                                 prompt: L10n.shared.s.adminPromptRecover) else { return false }
        let verification = Shell.run("/usr/bin/pmset", ["-g"])
        return verification.status == 0
            && !SudoersSupport.sleepDisabled(inPmsetOutput: verification.output)
    }

    private static func removeSudoersRuleIfPresent(then: @escaping (Bool) -> Void) {
        guard Sudoers.ruleFilesPresent || Sudoers.isConfigured() else { then(true); return }
        Sudoers.remove(completion: then)            // shows the admin password prompt
    }

    /// `tccutil reset All <bundle id>` clears Accessibility, Screen Recording,
    /// Full Disk Access, Automation and the rest, for this app only. The bundle
    /// id is a constant, so there is nothing to inject.
    @discardableResult
    private static func resetTCC() -> Bool {
        Shell.run("/usr/bin/tccutil", ["reset", "All", bundleID]).status == 0
    }

    private static func stageRemoval(of app: URL, identifier: String) throws {
        let pid = ProcessInfo.processInfo.processIdentifier
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("anchor-uninstall-\(pid)-\(UUID().uuidString)", isDirectory: true)
        let scriptURL = directory.appendingPathComponent("uninstall.sh")
        guard PrivateFileStore.createDirectory(at: directory, container: directory),
              PrivateFileStore.write(Data(SelfUninstallSupport.script.utf8), to: scriptURL) else {
            try? FileManager.default.removeItem(at: directory)
            throw CocoaError(.fileWriteUnknown)
        }
        do {
            try DetachedProcess.spawn("/bin/sh", [scriptURL.path, app.path, "\(pid)",
                                                  identifier, NSHomeDirectory()])
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }
}
