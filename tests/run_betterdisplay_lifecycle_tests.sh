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
epoch = source[source.index("private final class BetterDisplaySettingsEpoch"):].replace("private final", "final", 1)
Path(sys.argv[1]).write_text("import Foundation\n" + epoch + "extension BetterDisplayFixture {\n" +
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

@MainActor
final class BetterDisplayFixture {
    static let osdNotificationName = Notification.Name("BetterDisplayFixture")
    let settingsEpoch = BetterDisplaySettingsEpoch()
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
    exit(0)
}
dispatchMain()
SWIFT
xcrun swiftc -swift-version 5 -module-cache-path "$output/modules" "$output/main.swift" -o "$output/check"
"$output/check"
