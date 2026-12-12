/*
 * Anchor
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * The per-app audio engine this drives is derived from FineTune
 * (github.com/ronitsingh10/FineTune), Copyright (C) 2026 Ronit Singh.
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
import AudioToolbox
import Combine
import Defaults
import Foundation

/// What Anchor is doing to one app's audio.
///
/// Keyed by bundle identifier rather than PID so it survives the app being
/// relaunched, which a PID does not.
struct PerAppAudioState: Codable, Equatable, Defaults.Serializable {
    var volume: Float = 1
    var isMuted: Bool = false
    var eqBandGains: [Float] = Array(repeating: 0, count: EQSettings.bandCount)
    var eqEnabled: Bool = false

    /// Where this app's audio is sent, as a device UID. `nil` follows the
    /// system default output, which is what every app does until the user
    /// routes one somewhere else.
    ///
    /// A UID rather than an `AudioDeviceID`: IDs are assigned per boot and per
    /// connection, so a stored ID points at a different device — or nothing —
    /// after exactly the reconnect this needs to survive. The same reasoning
    /// already governs the pinned input device.
    var outputDeviceUID: String?

    var eqSettings: EQSettings {
        EQSettings(bandGains: eqBandGains, isEnabled: eqEnabled)
    }

    var needsSignalProcessing: Bool {
        isMuted || abs(volume - 1) > 0.001
            || (eqEnabled && eqBandGains.contains { $0.isFinite && abs($0) > 0.01 })
    }

    var needsProcessing: Bool { needsSignalProcessing || outputDeviceUID != nil }

    /// Preserve the saved pin, but bypass a route identical to the system output.
    func needsProcessing(defaultOutputUID: String?) -> Bool {
        needsSignalProcessing || (outputDeviceUID != nil && outputDeviceUID != defaultOutputUID)
    }

}

/// Per-app volume, mute and EQ.
///
/// ## How this works
///
/// CoreAudio has no per-process volume — `kAudioProcessProperty*` covers a
/// process's PID, bundle identifier, devices and whether it is running, and
/// nothing else. Gain therefore means: tap the process with
/// `muteBehavior = .mutedWhenTapped` so its audio stops reaching the device but
/// still reaches us, build a private aggregate device out of the real output
/// plus that tap, and run an IOProc that reads the tap and re-renders it.
///
/// The engine that does this is `ProcessTapController`, ported from FineTune.
/// An earlier hand-written attempt lived here and did not work; what it got
/// wrong is worth recording, because each mistake looked reasonable:
///
/// - **It tapped one process object, not all of them.** `AudioApp` carries
///   `processObjectIDs` — *plural*. Spotify and Chrome route audio through
///   helper processes, so a tap on the main process's single object taps a
///   process that is not making any sound.
/// - **It started the IOProc immediately.** An aggregate device is not ready
///   when `AudioHardwareCreateAggregateDevice` returns; the engine waits on
///   `waitUntilReady(timeout:)` first.
/// - **It omitted `kAudioAggregateDeviceTapAutoStartKey` and
///   `kAudioAggregateDeviceClockDeviceKey`.**
/// - **It applied gain instantly**, where the engine ramps over 30 ms — an
///   instant change on a live buffer is an audible click.
/// - **It ignored drift compensation.** The engine turns sub-tap drift
///   compensation *off* for Bluetooth outputs, where tap and output share a
///   clock; leaving it on makes the HAL insert or delete a sample every ~0.7 s,
///   which is the rhythmic crackle on calls.
///
/// ## Cost
///
/// Nothing runs until an app is muted, moved off 100%, or given an EQ curve.
/// Taps and aggregate devices are owned by this process, so if Anchor exits or
/// crashes every app returns to normal on its own.
@MainActor
final class PerAppAudioManager: ObservableObject {
    static let shared = PerAppAudioManager()

    /// Apps currently producing audio.
    @Published private(set) var apps: [AudioApp] = []

    /// What we are doing to each of them, keyed by `persistenceIdentifier`.
    @Published private(set) var states: [String: PerAppAudioState] = [:]

    /// Set when the engine could not start, so the UI can say so rather than
    /// showing a slider that silently does nothing.
    @Published private(set) var lastFailure: String?

    /// Whether macOS has granted audio capture. Without it a tap is created
    /// with `noErr` and an unusable ID, so this must be checked, not assumed.
    @Published private(set) var permission: AudioCapturePermissionStatus = .unknown

    private let processMonitor = AudioProcessMonitor()
    private let deviceMonitor = AudioDeviceMonitor()
    private var permissionChecker: AudioRecordingPermission?

    private var controllers: [pid_t: ProcessTapController] = [:]
    private var routeSwitches: [pid_t: (id: UUID, task: Task<Void, Never>)] = [:]
    private var session: UUID?

    private var isAvailable: Bool {
        Defaults[.enablePerAppAudio] && !UtilityIntegration.shared.owners.contains("mixer")
    }

    private func acceptsWork(in session: UUID) -> Bool {
        self.session == session && isAvailable
    }

    /// Held so the listener can be removed again: CoreAudio matches on the
    /// block itself, so dropping the reference leaks the registration.
    private var defaultOutputListener: AudioObjectPropertyListenerBlock?
    private var defaultOutputAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)

    private init() {
        states = Defaults[.perAppAudioStates]
    }

    // MARK: - Lifecycle

    /// Starts watching the audio process list. Cheap: CoreAudio property
    /// listeners, no timer.
    func start() {
        guard isAvailable, session == nil else { return }
        let session = UUID()
        self.session = session
        let permissionChecker = AudioRecordingPermission()
        self.permissionChecker = permissionChecker
        permission = permissionChecker.status
        permissionChecker.onStatusChanged = { [weak self] status in
            guard let self, self.acceptsWork(in: session) else { return }
            self.permission = status
        }

        deviceMonitor.start()

        processMonitor.onAppsChanged = { [weak self] apps in
            MainActor.assumeIsolated {
                guard let self, self.acceptsWork(in: session) else { return }
                self.appsChanged(apps)
            }
        }
        processMonitor.start()

        // A device change invalidates every aggregate device, since each was
        // built around whichever output was default at the time.
        deviceMonitor.onDeviceDisconnected = { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, self.acceptsWork(in: session) else { return }
                self.rebuildAll()
            }
        }
        deviceMonitor.onDeviceConnected = { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, self.acceptsWork(in: session) else { return }
                self.rebuildAll()
            }
        }

        deviceMonitor.onOutputDeviceSampleRateChanged = { [weak self] uid, _ in
            guard let self, self.acceptsWork(in: session) else { return }
            // Build fresh rate-specific processors and queues. No filter delay
            // state is reset underneath a running callback.
            for app in self.apps where self.controllers[app.id]?.currentDeviceUIDs.contains(uid) == true {
                self.removeController(for: app.id)
                self.syncController(for: app)
            }
        }
        installDefaultOutputListener(for: session)
    }

    func refresh() {
        guard isAvailable else { return }
        start()
        permissionChecker?.refreshStatus()
    }

    func requestPermission() {
        guard isAvailable, session != nil else { return }
        permissionChecker?.request()
    }

    private func appsChanged(_ newApps: [AudioApp]) {
        apps = newApps.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        let live = Set(newApps.map(\.id))
        for pid in controllers.keys where !live.contains(pid) {
            removeController(for: pid)
        }

        // An app that has just appeared and has stored settings gets them back.
        for app in newApps where state(for: app).needsProcessing {
            syncController(for: app)
        }
    }

    // MARK: - Reading state

    func state(for app: AudioApp) -> PerAppAudioState {
        states[app.persistenceIdentifier] ?? PerAppAudioState()
    }

    func isMuted(_ pid: pid_t) -> Bool {
        guard let app = apps.first(where: { $0.id == pid }) else { return false }
        return state(for: app).isMuted
    }

    func volume(for app: AudioApp) -> Float { state(for: app).volume }

    func eq(for app: AudioApp) -> EQSettings { state(for: app).eqSettings }

    /// True while the engine is actually running for this app.
    func isEngaged(_ pid: pid_t) -> Bool { controllers[pid] != nil }

    /// Live output level, for the meter. Zero when nothing is engaged.
    func audioLevel(_ pid: pid_t) -> Float { controllers[pid]?.audioLevel ?? 0 }

    // MARK: - Writing state

    func setVolume(_ volume: Float, for app: AudioApp) {
        mutate(app) { $0.volume = max(0, min(2, volume)) }
    }

    func toggleMute(_ app: AudioApp) {
        mutate(app) { $0.isMuted.toggle() }
    }

    func setMuted(_ muted: Bool, for app: AudioApp) {
        mutate(app) { $0.isMuted = muted }
    }

    /// Sends one app's audio to `uid`, or back to the system default with `nil`.
    ///
    /// Rebuilds that app's controller: the output device is part of the
    /// aggregate description, not a live parameter.
    func setOutputDevice(_ uid: String?, for app: AudioApp) {
        mutate(app) { $0.outputDeviceUID = uid }
    }

    /// Where this app is routed, or `nil` when it follows the system default.
    func outputDevice(for app: AudioApp) -> String? { state(for: app).outputDeviceUID }

    /// Output devices this app can be routed to.
    var availableOutputDevices: [AudioDevice] { deviceMonitor.outputDevices }

    private func outputUIDFor(_ state: PerAppAudioState) -> String {
        state.outputDeviceUID ?? currentOutputUID() ?? ""
    }

    func setEQ(_ settings: EQSettings, for app: AudioApp) {
        mutate(app) {
            $0.eqBandGains = settings.bandGains
            $0.eqEnabled = settings.isEnabled
        }
    }

    func applyPreset(_ preset: EQPreset, to app: AudioApp) {
        mutate(app) {
            $0.eqBandGains = preset.settings.bandGains
            $0.eqEnabled = true
        }
    }

    /// Returns every app to normal. Called on quit — belt and braces, since
    /// macOS destroys our taps with the process anyway.
    /// Tears the engine down and leaves every app playing normally.
    ///
    /// The master switch used to be read once at launch, so turning it off
    /// mid-session removed the UI (SettingsMedia hides the list) while the
    /// engine kept running — an app left muted stayed muted with no control
    /// anywhere to unmute it. Stopping has to hand the audio back, not just
    /// stop drawing.
    func stop() {
        guard session != nil else { return }
        session = nil
        permissionChecker?.stop()
        permissionChecker = nil
        permission = .unknown
        resetAll()
        deviceMonitor.onOutputDeviceSampleRateChanged = nil
        deviceMonitor.onDeviceConnected = nil
        deviceMonitor.onDeviceDisconnected = nil
        deviceMonitor.stop()
        processMonitor.onAppsChanged = nil
        processMonitor.stop()
        removeDefaultOutputListener()
        apps = []
        lastFailure = nil
    }

    private func resetAll() {
        for pid in Array(controllers.keys) { removeController(for: pid) }
    }

    private func removeController(for pid: pid_t) {
        routeSwitches.removeValue(forKey: pid)?.task.cancel()
        controllers.removeValue(forKey: pid)?.invalidate()
    }

    /// Kept for the termination handler's existing call site.
    func unmuteAll() { stop() }

    private func mutate(_ app: AudioApp, _ change: (inout PerAppAudioState) -> Void) {
        guard let session, acceptsWork(in: session),
              let app = apps.first(where: {
                  $0.id == app.id && $0.persistenceIdentifier == app.persistenceIdentifier
              }) else { return }
        var current = state(for: app)
        change(&current)

        if current == PerAppAudioState() {
            states.removeValue(forKey: app.persistenceIdentifier)
        } else {
            states[app.persistenceIdentifier] = current
        }
        Defaults[.perAppAudioStates] = states

        syncController(for: app)
    }

    // MARK: - Engine

    /// Brings the engine into line with the stored state for one app: starts
    /// it, updates it, or tears it down.
    private func syncController(for app: AudioApp) {
        guard let session, acceptsWork(in: session) else { return }
        let wanted = state(for: app)

        guard wanted.needsProcessing(defaultOutputUID: currentOutputUID()) else {
            removeController(for: app.id)
            return
        }

        // A tap is built from the process objects that existed when it was
        // made — `CATapDescription` takes them by value and the controller's
        // `app` is a `let`, so the set is frozen at activation. Spotify and
        // Chrome both spawn playback helpers, and a helper that appears after
        // the tap is not tapped at all: its audio bypasses the gain and is
        // audible straight through a mute. `AudioProcessMonitor` already
        // fingerprints the object IDs and fires `onAppsChanged` when they
        // move, so the change is detected — it just was not acted on. There is
        // no crossfade path for this, because `switchDevice` would rebuild
        // from the same stale `app`, so it is a teardown.
        if let existing = controllers[app.id], existing.app.processObjectIDs != app.processObjectIDs {
            removeController(for: app.id)
        }

        if let existing = controllers[app.id] {
            // Volume, mute and EQ are live parameters on the running IOProc.
            existing.volume = wanted.volume
            existing.isMuted = wanted.isMuted
            existing.updateEQSettings(wanted.eqSettings)

            let target = outputUIDFor(wanted)
            guard existing.targetDeviceUIDs != [target], !target.isEmpty else { return }

            // Moving an app to another device goes through switchDevice, which
            // builds the second tap and aggregate, crossfades between them and
            // then destroys the first — the equal-power path
            // run_crossfade_tests pins. Tearing the controller down and
            // rebuilding, which this used to do, drops the audio for as long as
            // activation takes.
            routeSwitches[app.id]?.task.cancel()
            let switchID = UUID()
            let task = Task { @MainActor [weak self] in
                guard let self else { return }
                defer {
                    if self.routeSwitches[app.id]?.id == switchID {
                        self.routeSwitches.removeValue(forKey: app.id)
                    }
                }
                guard !Task.isCancelled, self.acceptsWork(in: session),
                      self.controllers[app.id] === existing else { return }
                do {
                    try await existing.switchDevice(to: target, preferredTapSourceDeviceUID: target)
                } catch {
                    // A failed crossfade leaves the controller on its old
                    // device; rebuild rather than silently ignoring the
                    // routing the user asked for.
                    guard !Task.isCancelled, self.acceptsWork(in: session),
                          self.controllers[app.id] === existing else { return }
                    self.removeController(for: app.id)
                    self.syncController(for: app)
                }
            }
            routeSwitches[app.id] = (id: switchID, task: task)
            return
        }

        // The per-app override wins over the system default. Routing is done by
        // building the aggregate against that device — there is no CoreAudio
        // property that moves a process's audio.
        guard let outputUID = wanted.outputDeviceUID ?? currentOutputUID() else {
            lastFailure = String(localized: "No output device available")
            return
        }

        let controller = ProcessTapController(
            app: app,
            targetDeviceUID: outputUID,
            deviceMonitor: deviceMonitor,
            preferredTapSourceDeviceUID: outputUID)

        do {
            controller.volume = wanted.volume
            controller.isMuted = wanted.isMuted
            try controller.activate(initial: TapInitialState(eqSettings: wanted.eqSettings))
            controllers[app.id] = controller
            lastFailure = nil
        } catch {
            // Failing leaves the app on normal system audio at full volume.
            // Muted-with-nothing-replacing-it is the one outcome that would
            // read as broken hardware, so it is never a failure mode here.
            controller.invalidate()
            lastFailure = error.localizedDescription
            Logger.log(
                "Per-app audio engine failed for \(app.name): \(error.localizedDescription)",
                category: .error)
        }
    }

    /// Follows the system output device.
    ///
    /// An app with no explicit override is routed to whatever is default, but
    /// the aggregate was built around the device that was default at the time.
    /// Neither `onDeviceConnected` nor `onDeviceDisconnected` fires when the
    /// user switches output in Control Centre — both devices stay connected
    /// and only the *default* moves — so without this the app carries on
    /// playing out of the old one while everything else follows.
    private func installDefaultOutputListener(for session: UUID) {
        guard defaultOutputListener == nil else { return }

        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, self.acceptsWork(in: session) else { return }
                self.defaultOutputDeviceChanged()
            }
        }
        let status = AudioObjectAddPropertyListenerBlock(
            .system, &defaultOutputAddress, .main, block)
        guard status == noErr else {
            Logger.log(
                "Per-app audio could not observe the default output device (status \(status))",
                category: .error)
            return
        }
        defaultOutputListener = block
    }

    private func removeDefaultOutputListener() {
        guard let block = defaultOutputListener else { return }
        AudioObjectRemovePropertyListenerBlock(
            .system, &defaultOutputAddress, .main, block)
        defaultOutputListener = nil
    }

    /// `syncController` resolves the target through `outputUIDFor`, which reads
    /// the default afresh — so re-syncing is all that is needed, and it routes
    /// through the equal-power crossfade rather than dropping the audio. An app
    /// pinned to a device explicitly resolves to the same UID and is left
    /// alone, which is the whole point of pinning.
    private func defaultOutputDeviceChanged() {
        for app in apps where state(for: app).needsProcessing || controllers[app.id] != nil {
            syncController(for: app)
        }
    }

    /// Rebuilds every engaged app against the current output device.
    private func rebuildAll() {
        let engaged = Array(controllers.keys)
        for pid in engaged {
            removeController(for: pid)
        }
        for app in apps where state(for: app).needsProcessing {
            syncController(for: app)
        }
    }

    private func currentOutputUID() -> String? {
        guard let deviceID = try? AudioObjectID.readDefaultOutputDevice(),
              let uid = try? deviceID.readDeviceUID()
        else { return nil }
        return uid
    }
}
