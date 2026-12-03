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

import Combine
import Foundation
import os

struct AirPlayDevice: Identifiable, Equatable {
    let id: String // network address or name as fallback
    let name: String
    let kind: String
    var isSelected: Bool
    var volume: Int // 0-100

    var iconName: String {
        switch kind {
        case "HomePod":
            return "homepodmini"
        case "AirPort Express":
            return "airport.express"
        case "computer":
            return "laptopcomputer"
        case "AirPlay device":
            let normalizedName = name.lowercased()
            if normalizedName.contains("tv") || normalizedName.contains("theatre") || normalizedName.contains("theater") {
                return "appletv"
            }
            return "airplayaudio"
        default:
            return "airplayaudio"
        }
    }
}

/// One presentation's authority to submit work to Music.
final class AirPlayPresentation: Hashable, Sendable {
    private let active: OSAllocatedUnfairLock<Bool>
    private let parent: AirPlayPresentation?

    init(active: Bool = true, parent: AirPlayPresentation? = nil) {
        self.active = OSAllocatedUnfairLock(initialState: active)
        self.parent = parent
    }

    var isActive: Bool { active.withLock { $0 } && (parent?.isActive ?? true) }

    func retire() {
        active.withLock { $0 = false }
    }

    static func == (lhs: AirPlayPresentation, rhs: AirPlayPresentation) -> Bool { lhs === rhs }

    func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(self))
    }
}

@MainActor
final class AppleMusicAirPlayManager: ObservableObject {
    static let shared = AppleMusicAirPlayManager()

    @Published private(set) var devices: [AirPlayDevice] = []
    @Published private(set) var isLoading = false

    private var isToggling = false
    private var pendingRefreshes: Set<AirPlayPresentation> = []

    private struct VolumeRequest {
        let value: Int
        let device: AirPlayDevice
        let owner: AirPlayPresentation
        let order: UInt64
    }

    private struct Slider: Hashable {
        let deviceID: String
        let owner: AirPlayPresentation
    }

    // MARK: - Volume commit pipeline
    // Slider values are written to userSetVolume (non-@Published) and drained
    // at throttled intervals into a serialised AppleScript commit queue.
    // This avoids triggering SwiftUI re-renders that would reset the Slider.

    private var userSetVolume: [Slider: VolumeRequest] = [:]
    private var throttleActive: Set<Slider> = []
    private var lastCommittedVolume: [String: Int] = [:]
    private var submittingVolume: VolumeRequest?
    private var volumeOrder: UInt64 = 0
    private var pendingVolumeCommits: [VolumeRequest] = []

    // MARK: - Device management

    func retire(_ owner: AirPlayPresentation) {
        owner.retire()
        pendingRefreshes.remove(owner)
        userSetVolume = userSetVolume.filter { $0.key.owner != owner }
        pendingVolumeCommits.removeAll { $0.owner == owner }
    }

    func refreshDevices(for owner: AirPlayPresentation) async {
        guard owner.isActive else { return }
        pendingRefreshes.insert(owner)
        await drainRefreshes()
    }

    private func drainRefreshes() async {
        guard !pendingRefreshes.isEmpty, !isLoading, !isToggling else { return }
        isLoading = true
        defer { isLoading = false }
        while !pendingRefreshes.isEmpty {
            let next = pendingRefreshes.removeFirst()
            guard next.isActive else { continue }
            await fetchDevices(for: next)
        }
    }

    private func fetchDevices(for owner: AirPlayPresentation) async {

        let script = """
        tell application "Music"
            try
                set deviceList to {}
                set allDevices to AirPlay devices
                repeat with d in allDevices
                    set deviceName to name of d
                    set deviceKind to kind of d as string
                    set deviceActive to selected of d
                    set deviceAddr to network address of d
                    set deviceVol to sound volume of d
                    set end of deviceList to {deviceName, deviceKind, deviceActive, deviceAddr, deviceVol}
                end repeat
                return deviceList
            on error
                return {}
            end try
        end tell
        """

        guard let result = try? await AppleScriptHelper.execute(script, whileAllowed: { owner.isActive }),
              owner.isActive else { return }

        var fetched: [AirPlayDevice] = []
        for index in 0..<result.numberOfItems {
            let i = index + 1
            guard let item = result.atIndex(i) else { continue }
            let name = item.atIndex(1)?.stringValue ?? "Unknown"
            let kind = item.atIndex(2)?.stringValue ?? "AirPlay device"
            let selected = item.atIndex(3)?.booleanValue ?? false
            let addr = item.atIndex(4)?.stringValue ?? ""
            let volume = Int(item.atIndex(5)?.int32Value ?? 50)
            let id = addr.isEmpty ? name : addr
            fetched.append(AirPlayDevice(id: id, name: name, kind: kind, isSelected: selected, volume: volume))
        }
        devices = fetched
        for device in fetched {
            lastCommittedVolume[device.id] = device.volume
        }
    }

    func toggleDevice(_ device: AirPlayDevice, for owner: AirPlayPresentation) async {
        guard owner.isActive, !isToggling, !isLoading else { return }
        isToggling = true

        let newState = !device.isSelected
        let escapedName = escapedDeviceName(device.name)
        let script = """
        tell application "Music"
            try
                set targetDevice to first AirPlay device whose name is "\(escapedName)"
                set selected of targetDevice to \(newState)
            end try
        end tell
        """
        if (try? await AppleScriptHelper.executeVoid(script, whileAllowed: { owner.isActive })) != nil {
            try? await Task.sleep(for: .milliseconds(200))
            if owner.isActive {
                pendingRefreshes.insert(owner)
            }
        }
        isToggling = false
        await drainRefreshes()
    }

    // MARK: - Volume control

    /// Returns the most recent volume the user set for a device, whether it's
    /// still pending, already committed, or (as fallback) the last fetched value.
    func currentVolume(for deviceID: String) -> Int {
        let candidates = Array(userSetVolume.values) + pendingVolumeCommits + [submittingVolume].compactMap { $0 }
        if let latest = candidates.filter({ $0.device.id == deviceID && $0.owner.isActive })
            .max(by: { $0.order < $1.order }) {
            return latest.value
        }
        if let committed = lastCommittedVolume[deviceID] { return committed }
        return devices.first { $0.id == deviceID }?.volume ?? 0
    }

    /// Called by the slider on every drag value change.
    /// Does NOT mutate any @Published property — this is critical to prevent
    /// SwiftUI from recreating the slider view and resetting its @State.
    func setVolume(_ volume: Int, for deviceID: String, owner: AirPlayPresentation) {
        guard owner.isActive, let device = devices.first(where: { $0.id == deviceID }) else { return }
        let slider = Slider(deviceID: deviceID, owner: owner)
        volumeOrder &+= 1
        userSetVolume[slider] = VolumeRequest(
            value: min(max(volume, 0), 100), device: device, owner: owner, order: volumeOrder)
        guard throttleActive.insert(slider).inserted else { return }

        Task { [weak self] in
            guard let self else { return }
            defer { self.throttleActive.remove(slider) }

            while owner.isActive, let request = self.userSetVolume.removeValue(forKey: slider) {
                await self.enqueueVolumeCommit(request)
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
    }

    /// Serializes volume changes, coalescing updates from the same control and device.
    private func enqueueVolumeCommit(_ request: VolumeRequest) async {
        guard request.owner.isActive else { return }
        pendingVolumeCommits.removeAll { $0.owner == request.owner && $0.device.id == request.device.id }
        pendingVolumeCommits.append(request)
        guard submittingVolume == nil else { return }

        defer { submittingVolume = nil }
        while !pendingVolumeCommits.isEmpty {
            let next = pendingVolumeCommits.removeFirst()
            guard next.owner.isActive else { continue }
            submittingVolume = next
            await commitVolume(next)
        }
    }

    /// Commits a volume change via AppleScript.
    ///
    /// Apple Music internally rebalances other AirPlay devices when one device's
    /// volume drops past another device's volume in a single call. To prevent this,
    /// when moving DOWN past the highest other selected device's volume, we first
    /// set to that device's volume (waypoint), then to the actual target — at most
    /// two commands in one AppleScript submission.
    private func commitVolume(_ request: VolumeRequest) async {
        let volume = request.value
        let deviceID = request.device.id
        let escapedName = escapedDeviceName(request.device.name)
        let current = lastCommittedVolume[deviceID] ?? volume

        let otherMaxVolume = devices
            .filter { $0.id != deviceID && $0.isSelected }
            .map { lastCommittedVolume[$0.id] ?? $0.volume }
            .max() ?? 0

        // Waypoint needed when crossing below another device's volume
        if current > otherMaxVolume && volume < otherMaxVolume && otherMaxVolume > 0 {
            let waypoint = volumeCommand(otherMaxVolume)
            let destination = volumeCommand(volume)
            await sendVolumeScript(waypoint + "\n" + destination, device: escapedName, request: request)
        } else {
            await sendVolumeScript(volumeCommand(volume), device: escapedName, request: request)
        }
    }

    private func escapedDeviceName(_ name: String) -> String {
        name.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    private func volumeCommand(_ volume: Int) -> String {
        "set sound volume of targetDevice to \(volume)"
    }

    private func sendVolumeScript(_ commands: String, device: String, request: VolumeRequest) async {
        let script = """
        tell application "Music"
            try
                set targetDevice to first AirPlay device whose name is "\(device)"
                \(commands)
            end try
        end tell
        """
        let owner = request.owner
        if (try? await AppleScriptHelper.executeVoid(script, whileAllowed: { owner.isActive })) != nil {
            lastCommittedVolume[request.device.id] = request.value
        }
    }
}
