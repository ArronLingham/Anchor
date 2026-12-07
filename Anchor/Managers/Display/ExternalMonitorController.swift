import AppKit
import Combine
import Darwin

/// Session-only display disconnection. No polling, helper process, or Lunar dependency.
@MainActor
final class ExternalMonitorController: ObservableObject {
    struct BlackoutPlacement: Codable {
        let uuid: String
        let x: Int32
        let y: Int32
        let mode: Int32?
        let mirrors: String?
    }

    static let shared = ExternalMonitorController()
    @Published private(set) var isChangingDisplays = false
    @Published private(set) var displayControlMessage = ""
    private let savedKey = "Anchor.disconnectedExternalDisplayUUIDs"
    // Private macOS API: resolve dynamically and fail gracefully if macOS removes it.
    private typealias GetDisplayList = @convention(c) (UInt32, UnsafeMutablePointer<CGDirectDisplayID>, UnsafeMutablePointer<UInt32>) -> Int32
    private typealias ConfigureEnabled = @convention(c) (CGDisplayConfigRef, CGDirectDisplayID, Bool) -> Int32
    private let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private var configureEnabled: ConfigureEnabled? {
        guard let skyLight, let symbol = dlsym(skyLight, "SLSConfigureDisplayEnabled") else { return nil }
        return unsafeBitCast(symbol, to: ConfigureEnabled.self)
    }

    private func displayIDs(active: Bool) -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 64)
        var count: UInt32 = 0
        let result: Int32
        if active {
            result = CGGetActiveDisplayList(64, &ids, &count).rawValue
        } else if let skyLight, let symbol = dlsym(skyLight, "SLSGetDisplayList") {
            // CoreGraphics omits software-disconnected displays; SkyLight retains them.
            let getAll = unsafeBitCast(symbol, to: GetDisplayList.self)
            result = getAll(64, &ids, &count)
        } else {
            result = CGGetOnlineDisplayList(64, &ids, &count).rawValue
        }
        guard result == 0 else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    private func uuid(_ id: CGDirectDisplayID) -> String? {
        guard let value = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, value) as String
    }

    private func onlineDisplayIDs() -> [CGDirectDisplayID]? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 64)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(64, &ids, &count) == .success else { return nil }
        return Array(ids.prefix(Int(count)))
    }

    func toggleExternalMonitors() {
        guard !isChangingDisplays else { return }
        let active = Set(displayIDs(active: true).filter { CGDisplayIsBuiltin($0) == 0 })
        let available = Set(displayIDs(active: false))
        let tracked = savedExternalDisplayIDs().intersection(available)
        if Self.shouldReconnect(activeExternal: active, trackedExternal: tracked) {
            reconnectMonitors()
        } else {
            disconnectExternalMonitors()
        }
    }

    static func shouldReconnect(activeExternal: Set<CGDirectDisplayID>,
                                trackedExternal: Set<CGDirectDisplayID>) -> Bool {
        activeExternal.isEmpty || !trackedExternal.isSubset(of: activeExternal)
    }

    func disconnectExternalMonitors() {
        guard !isChangingDisplays else { return }
        let active = displayIDs(active: true)
        guard active.contains(where: { CGDisplayIsBuiltin($0) != 0 }) else {
            fail("Open the MacBook lid before disconnecting external monitors.")
            return
        }
        let external = active.filter { CGDisplayIsBuiltin($0) == 0 }
        guard !external.isEmpty else { fail("No connected external monitor was found."); return }
        // Save hardware identities before committing so reconnect survives an Anchor restart.
        var saved = UserDefaults.standard.stringArray(forKey: savedKey) ?? []
        for id in external {
            guard let identity = uuid(id) else { fail("Could not identify the external monitor safely."); return }
            if !saved.contains(identity) { saved.append(identity) }
        }
        UserDefaults.standard.set(saved, forKey: savedKey)
        apply(external, enabled: false)
    }

    func reconnectMonitors() {
        guard !isChangingDisplays else { return }
        var targets = Set(displayIDs(active: false).filter { CGDisplayIsBuiltin($0) == 0 })
        targets.formUnion(savedExternalDisplayIDs())
        guard !targets.isEmpty else { fail("No monitor is available to reconnect. Check that the hub and VGA cable are plugged in."); return }
        apply(Array(targets), enabled: true)
    }

    private func savedExternalDisplayIDs() -> Set<CGDirectDisplayID> {
        let saved = UserDefaults.standard.stringArray(forKey: savedKey) ?? []
        return Set(saved.compactMap { identity in
            guard let uuid = CFUUIDCreateFromString(nil, identity as CFString) else { return nil }
            let id = CGDisplayGetDisplayIDFromUUID(uuid)
            return id != 0 && CGDisplayIsBuiltin(id) == 0 ? id : nil
        })
    }

    /// Capture only outputs online now. Blackout must never reconnect a display
    /// that was already switched off by the user or another feature.
    func blackoutTargets() -> [String]? {
        guard !isChangingDisplays,
              displayIDs(active: true).contains(where: { CGDisplayIsBuiltin($0) != 0 }),
              let online = onlineDisplayIDs() else { return nil }
        // Online includes mirrored or asleep outputs that are not drawing a desktop.
        let outputs = online.filter { CGDisplayIsBuiltin($0) == 0 }
        guard Set(outputs).isSubset(of: Set(displayIDs(active: false))) else { return nil }
        let identities = outputs.compactMap(uuid)
        guard identities.count == outputs.count, outputs.isEmpty || configureEnabled != nil else { return nil }
        return identities
    }

    func blackoutPlacement() -> [BlackoutPlacement]? {
        guard let online = onlineDisplayIDs() else { return nil }
        let placement = online.compactMap { id -> BlackoutPlacement? in
            guard let identity = uuid(id) else { return nil }
            let origin = CGDisplayBounds(id).origin
            let mirrored = CGDisplayMirrorsDisplay(id)
            return BlackoutPlacement(uuid: identity, x: Int32(origin.x), y: Int32(origin.y),
                                     mode: CGDisplayCopyDisplayMode(id)?.ioDisplayModeID,
                                     mirrors: mirrored == kCGNullDirectDisplay ? nil : uuid(mirrored))
        }
        return placement.count == online.count ? placement : nil
    }

    /// Reapply the saved arrangement only if the same screens are back.
    /// A different cable or display topology keeps its current configuration.
    func restoreBlackoutPlacement(_ placement: [BlackoutPlacement]) {
        guard placement.count > 1, let online = onlineDisplayIDs() else { return }
        var ids: [String: CGDirectDisplayID] = [:]
        for id in online {
            if let identity = uuid(id) { ids[identity] = id }
        }
        guard Set(ids.keys) == Set(placement.map(\.uuid)) else { return }

        var configuration: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&configuration) == .success, let configuration else { return }
        var changed = false
        for saved in placement {
            guard let id = ids[saved.uuid] else { continue }
            let mirror = saved.mirrors.flatMap { ids[$0] } ?? kCGNullDirectDisplay
            if CGDisplayMirrorsDisplay(id) != mirror {
                if CGConfigureDisplayMirrorOfDisplay(configuration, id, mirror) == .success { changed = true }
            }
            guard mirror == kCGNullDirectDisplay else { continue }
            if let modeID = saved.mode, CGDisplayCopyDisplayMode(id)?.ioDisplayModeID != modeID,
               let modes = CGDisplayCopyAllDisplayModes(id, nil) as? [CGDisplayMode],
               let mode = modes.first(where: { $0.ioDisplayModeID == modeID }) {
                if CGConfigureDisplayWithDisplayMode(configuration, id, mode, nil) == .success { changed = true }
            }
            let origin = CGDisplayBounds(id).origin
            if origin.x != CGFloat(saved.x) || origin.y != CGFloat(saved.y) {
                if CGConfigureDisplayOrigin(configuration, id, saved.x, saved.y) == .success { changed = true }
            }
        }
        if changed { CGCompleteDisplayConfiguration(configuration, .forSession) }
        else { CGCancelDisplayConfiguration(configuration) }
    }

    /// Returns the identities that could not be confirmed. They remain in
    /// Blackout's recovery record and can be retried after plugging a cable in.
    func setBlackoutConnection(_ identities: [String], enabled: Bool) async -> [String] {
        guard !identities.isEmpty else { return [] }
        guard !isChangingDisplays else { return identities }
        isChangingDisplays = true
        defer { isChangingDisplays = false }

        func externalIDs() -> [String: CGDirectDisplayID] {
            var result: [String: CGDirectDisplayID] = [:]
            for id in displayIDs(active: false) where CGDisplayIsBuiltin(id) == 0 {
                if let identity = uuid(id) { result[identity] = id }
            }
            return result
        }
        guard let online = onlineDisplayIDs(),
              enabled || displayIDs(active: true).contains(where: { CGDisplayIsBuiltin($0) != 0 })
        else { return identities }
        let connected = Set(online)
        let known = externalIDs()
        let changes = identities.compactMap { known[$0] }.filter { connected.contains($0) != enabled }
        if !changes.isEmpty, configure(changes, enabled: enabled) != nil { return identities }

        for attempt in 0...12 {
            guard let online = onlineDisplayIDs(),
                  enabled || displayIDs(active: true).contains(where: { CGDisplayIsBuiltin($0) != 0 })
            else { return identities }
            let connectedIdentities = Set(online.compactMap(uuid))
            let remaining = identities.filter { connectedIdentities.contains($0) != enabled }
            if remaining.isEmpty || attempt == 12 || Task.isCancelled { return remaining }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return identities
    }

    /// One session-only Display Services transaction for both entry points.
    private func configure(_ ids: [CGDirectDisplayID], enabled: Bool) -> String? {
        guard let configureEnabled else { return "This macOS version does not support monitor disconnection." }
        var configuration: CGDisplayConfigRef?
        let begin = CGBeginDisplayConfiguration(&configuration)
        guard begin == .success, let configuration else {
            return "Could not begin display configuration (\(begin.rawValue))."
        }
        for id in ids {
            let result = configureEnabled(configuration, id, enabled)
            guard result == 0 else {
                CGCancelDisplayConfiguration(configuration)
                return "Could not change the monitor connection (\(result))."
            }
        }
        let result = CGCompleteDisplayConfiguration(configuration, .forSession)
        return result == .success ? nil : "Could not apply display configuration (\(result.rawValue))."
    }

    private func apply(_ ids: [CGDirectDisplayID], enabled: Bool) {
        if let error = configure(ids, enabled: enabled) { fail(error); return }
        isChangingDisplays = true
        displayControlMessage = enabled ? "Reconnecting monitors…" : "Disconnecting external monitors…"
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            let active = Set(self.displayIDs(active: true))
            let confirmed = enabled ? ids.allSatisfy { active.contains($0) } : ids.allSatisfy { !active.contains($0) }
            self.isChangingDisplays = false
            if confirmed {
                self.displayControlMessage = enabled ? "Monitors reconnected" : "External monitors disconnected"
                if enabled { UserDefaults.standard.removeObject(forKey: self.savedKey) }
            } else {
                self.fail("The monitor connection change could not be confirmed. Try Reconnect Monitors, or unplug and reconnect the display cable.")
            }
        }
    }

    private func fail(_ message: String) {
        displayControlMessage = message
        let alert = NSAlert()
        alert.messageText = "Monitor connection"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}
