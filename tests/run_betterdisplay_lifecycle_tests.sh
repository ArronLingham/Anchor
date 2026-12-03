#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
output=$(mktemp -d)
trap 'rm -rf "$output"' EXIT
python3 - "$output/main.swift" <<'PY'
from pathlib import Path
import sys
source = Path("Anchor/Managers/Display/BetterDisplayManager.swift").read_text()
methods = source[source.index("    private func startListening()"):source.index("    // MARK: - OSD Handling")]
can_send = next(line for line in source.splitlines() if "private var canSendRequest:" in line)
epoch = source[source.index("final class DDCIntegrationEpoch"):]
lunar = Path("Anchor/Managers/Display/LunarManager.swift").read_text()
osd_override = lunar[lunar.index("private final class LunarOSDOverride"):]
admission = lunar[lunar.index("    private var acceptsIntegrationWork:"):lunar.index("    private init()")]
Path(sys.argv[1]).write_text("import Foundation\n" + epoch + osd_override + "extension LunarFixture {\n" +
                            admission.replace("private var", "var") + "}\n" + "extension BetterDisplayFixture {\n" +
                            methods.replace("private func", "func") + can_send + "\n}\n")
PY
cat >> "$output/main.swift" <<'SWIFT'

final class DistributedNotificationCenter {
    static let shared = DistributedNotificationCenter()
    static func `default`() -> DistributedNotificationCenter { shared }
    private(set) var callback: ((Notification) -> Void)?

    func addObserver(forName: Notification.Name, object: Any?, queue: OperationQueue?,
                     using callback: @escaping (Notification) -> Void) -> NSObjectProtocol {
        self.callback = callback
        return NSObject()
    }

    func removeObserver(_ observer: NSObjectProtocol) { callback = nil }
}

final class LunarFixture {
    let settingsEpoch = DDCIntegrationEpoch()
    var appliedSettingsEpoch: UUID?
    var isTerminating = false
    var isLunarIntegrationEnabled = true
}

@MainActor
final class BetterDisplayFixture {
    static let osdNotificationName = Notification.Name("BetterDisplayFixture")
    let settingsEpoch = DDCIntegrationEpoch()
    var osdObserver: NSObjectProtocol?
    var osdRegistration: (id: UUID, settings: UUID)?
    var isBetterDisplayIntegrationEnabled = true
    var isRunning = true
    var delivered = 0

    func handleOSDNotification(_ notification: Notification) { delivered += 1 }

    static func run() async {
        let manager = BetterDisplayFixture()
        let note = Notification(name: osdNotificationName)
        manager.startListening()
        let retiredSettings = DistributedNotificationCenter.shared.callback!
        retiredSettings(note)
        manager.settingsEpoch.retire()
        manager.settingsEpoch.retire()
        await drain()
        precondition(manager.delivered == 0, "Rapid changes must reject queued OSD even before reconciliation")
        manager.startListening()
        let retiredObserver = DistributedNotificationCenter.shared.callback!
        manager.stopListening()
        manager.startListening()
        retiredObserver(note)
        DistributedNotificationCenter.shared.callback!(note)
        await drain()
        precondition(manager.delivered == 1, "An old observer cannot act in a replacement registration")
        manager.isBetterDisplayIntegrationEnabled = false
        DistributedNotificationCenter.shared.callback!(note)
        await drain()
        precondition(!manager.canSendRequest && manager.delivered == 1,
                     "Retiring BetterDisplay must stop both requests and HUD delivery")
        manager.stopListening()
        print("BetterDisplay queued delivery, observer replacement, and request admission passed")
    }

    private static func drain() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}

Task { @MainActor in
    await BetterDisplayFixture.run()
    let lunar = LunarFixture()
    lunar.appliedSettingsEpoch = lunar.settingsEpoch.current
    precondition(lunar.acceptsIntegrationWork)
    lunar.settingsEpoch.retire()
    lunar.settingsEpoch.retire()
    precondition(!lunar.acceptsIntegrationWork, "An off-on round trip retires the previous connection")
    lunar.appliedSettingsEpoch = lunar.settingsEpoch.current
    precondition(lunar.acceptsIntegrationWork)
    lunar.isTerminating = true
    precondition(!lunar.acceptsIntegrationWork)
    let domain = "Anchor.tests.LunarOSD.\(UUID())"
    let preferences = UserDefaults(suiteName: domain)!
    let lease = LunarOSDOverride()

    preferences.set(true, forKey: "hideOSD")
    lease.release()
    lease.acquire(domain: domain)
    lease.release()
    precondition(preferences.bool(forKey: "hideOSD"), "Do not overwrite an existing true preference")

    preferences.removeObject(forKey: "hideOSD")
    lease.acquire(domain: domain)
    precondition(preferences.bool(forKey: "hideOSD"))
    lease.release()
    precondition(preferences.object(forKey: "hideOSD") == nil, "Restore an absent preference")

    preferences.set(false, forKey: "hideOSD")
    lease.acquire(domain: domain)
    lease.release()
    precondition(preferences.object(forKey: "hideOSD") as? Bool == false)

    preferences.removeObject(forKey: "hideOSD")
    lease.acquire(domain: domain)
    preferences.set(false, forKey: "hideOSD")
    lease.release()
    precondition(preferences.object(forKey: "hideOSD") as? Bool == false, "Preserve an outside change")
    preferences.removePersistentDomain(forName: domain)
    print("Lunar OSD preference ownership and restoration passed")
    exit(0)
}
dispatchMain()
SWIFT
xcrun swiftc -swift-version 5 -module-cache-path "$output/modules" "$output/main.swift" -o "$output/check"
"$output/check"
