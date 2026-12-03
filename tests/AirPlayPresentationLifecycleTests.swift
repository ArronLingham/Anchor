import Foundation

/// Keeps the detached submission boundary controllable without sending an AppleEvent.
@MainActor
enum AppleScriptHelper {
    struct Call {
        let script: String
        let allowed: @Sendable () -> Bool
        let continuation: CheckedContinuation<NSAppleEventDescriptor?, Error>

        func unpause(returning descriptor: NSAppleEventDescriptor? = nil) {
            if allowed() {
                continuation.resume(returning: descriptor)
            } else {
                continuation.resume(throwing: CancellationError())
            }
        }
    }

    static var pending: [Call] = []

    static func execute(_ script: String, whileAllowed: @escaping @Sendable () -> Bool) async throws -> NSAppleEventDescriptor? {
        try await withCheckedThrowingContinuation { continuation in
            pending.append(Call(script: script, allowed: whileAllowed, continuation: continuation))
        }
    }

    static func executeVoid(_ script: String, whileAllowed: @escaping @Sendable () -> Bool) async throws {
        _ = try await execute(script, whileAllowed: whileAllowed)
    }

    static func nextCall() async -> Call {
        for _ in 0..<500 {
            if !pending.isEmpty { return pending.removeFirst() }
            try? await Task.sleep(for: .milliseconds(1))
        }
        fatalError("A current AirPlay operation failed to reach submission")
    }
}

@main
struct AirPlayPresentationLifecycleTests {
    @MainActor
    static func main() async {
        let manager = AppleMusicAirPlayManager()
        let first = AirPlayPresentation()
        let second = AirPlayPresentation()
        let oldDiscovery = Task { await manager.refreshDevices(for: first) }
        let oldRead = await AppleScriptHelper.nextCall()
        precondition(oldRead.allowed())
        await manager.refreshDevices(for: second)
        // Simulate discovery already submitted before the presentation closed.
        manager.retire(first)
        oldRead.continuation.resume(returning: discovery(name: "Retired result"))
        let newRead = await AppleScriptHelper.nextCall()
        precondition(manager.devices.isEmpty && newRead.allowed())
        newRead.unpause(returning: discovery())
        await oldDiscovery.value
        precondition(manager.devices.map(\.name) == ["Great Room", "Office"])

        let windowScope = AirPlayPresentation()
        let queuedToggleOwner = AirPlayPresentation(parent: windowScope)
        let device = manager.devices[0]
        let toggle = Task { await manager.toggleDevice(device, for: queuedToggleOwner) }
        let queuedToggle = await AppleScriptHelper.nextCall()
        precondition(queuedToggle.script.contains("set selected"))
        windowScope.retire()
        precondition(!queuedToggle.allowed() && second.isActive)
        queuedToggle.unpause()
        await toggle.value
        precondition(AppleScriptHelper.pending.isEmpty)

        let acceptedToggleOwner = AirPlayPresentation()
        let acceptedToggle = Task { await manager.toggleDevice(device, for: acceptedToggleOwner) }
        let activeToggle = await AppleScriptHelper.nextCall()
        precondition(activeToggle.allowed())
        activeToggle.unpause()
        manager.retire(acceptedToggleOwner)
        await acceptedToggle.value
        precondition(AppleScriptHelper.pending.isEmpty)

        // A waypoint and destination are in the same already-admitted submission.
        manager.setVolume(20, for: device.id, owner: second)
        let activeVolume = await AppleScriptHelper.nextCall()
        precondition(activeVolume.allowed())
        precondition(activeVolume.script.contains("volume of targetDevice to 45\n"))
        precondition(activeVolume.script.contains("volume of targetDevice to 20"))
        let retiredSlider = AirPlayPresentation()
        let replacementSlider = AirPlayPresentation()
        manager.setVolume(65, for: device.id, owner: retiredSlider)
        manager.setVolume(13, for: device.id, owner: replacementSlider)
        precondition(manager.currentVolume(for: device.id) == 13)
        manager.retire(retiredSlider)
        activeVolume.unpause()
        let replacementVolume = await AppleScriptHelper.nextCall()
        precondition(replacementVolume.script.contains("volume of targetDevice to 13"))
        manager.retire(replacementSlider)
        precondition(!replacementVolume.allowed())
        replacementVolume.unpause()

        let fresh = AirPlayPresentation()
        manager.setVolume(27, for: device.id, owner: fresh)
        let freshVolume = await AppleScriptHelper.nextCall()
        precondition(freshVolume.allowed())
        precondition(freshVolume.script.contains("volume of targetDevice to 27"))
        freshVolume.unpause()

        let emptyDiscovery = Task { await manager.refreshDevices(for: fresh) }
        let emptyRead = await AppleScriptHelper.nextCall()
        emptyRead.unpause(returning: NSAppleEventDescriptor.list())
        await emptyDiscovery.value
        precondition(manager.devices.isEmpty)
        print("AirPlay stale discovery, independent owners, queued toggles, volume transactions and empty discovery passed.")
    }

    private static func discovery(name: String = "Great Room") -> NSAppleEventDescriptor {
        let list = NSAppleEventDescriptor.list()
        for (index, item) in [(name, 75), ("Office", 45)].enumerated() {
            let (name, volume) = item
            let entry = NSAppleEventDescriptor.list()
            entry.insert(NSAppleEventDescriptor(string: name), at: 1)
            entry.insert(NSAppleEventDescriptor(string: "AirPlay device"), at: 2)
            entry.insert(NSAppleEventDescriptor(boolean: true), at: 3)
            entry.insert(NSAppleEventDescriptor(string: name), at: 4)
            entry.insert(NSAppleEventDescriptor(int32: Int32(volume)), at: 5)
            list.insert(entry, at: index + 1)
        }
        return list
    }
}
