#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
output=$(mktemp -d)
trap 'rm -rf "$output"' EXIT
sources=Packages/AnchorUtilities/Sources/AnchorUtilities/Services
python3 - "$sources" "$output" <<'PY'
from pathlib import Path
import sys

sources, output = map(Path, sys.argv[1:])
source = (sources / "Audio/PreciseVolumeRollerService.swift").read_text()
# Substitute only the tap and permission backend. Keep the callback, sync,
# stop, and login observer implementations intact.
start = source.index("    private func start()")
end = source.index("    private func handle(", start)
source = source[:start] + """
    private func start() {
        guard tap == nil else { return }
        tap = CFMachPortCreate(nil, nil, nil, nil)!
        tapID = UUID()
    }
""" + source[end:]
source = source.replace("AXIsProcessTrusted()", "true")
source = source.replace("CGEvent.tapEnable(tap: tap, enable: false)", "_ = tap")
source = source.replace("CGEvent.tapEnable(tap: tap, enable: true)", "_ = tap; Self.fixtureRearms += 1")
source += """
extension PreciseVolumeRollerService {
    static var fixtureRearms = 0
    var fixtureTapID: UUID? { tapID }
    var fixtureRouteGeneration: UUID { notchRouteGeneration }
    var fixtureObservesSession: Bool { sessionObservation != nil }
    func fixtureAcceptsRoute(_ tapID: UUID, _ route: UUID) -> Bool {
        acceptsNotchWork(tapID: tapID, routeGeneration: route)
    }
    func fixtureVolumeUp() {
        let event = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: [],
                                       timestamp: 0, windowNumber: 0, context: nil,
                                       subtype: 8, data1: 0xA00, data2: -1)!
        precondition(handle(type: CGEventType(rawValue: 14)!, event: event.cgEvent!) == nil)
    }
    func fixtureTimeout() {
        _ = handle(type: .tapDisabledByTimeout, event: CGEvent(source: nil)!)
    }
}
"""
(output / "PreciseVolumeRollerService.swift").write_text(source)
session = (sources / "SessionActivity.swift").read_text()
session = session.replace("static let shared = SessionActivity()", "static let shared = SessionActivity(center: .default, initialIsActive: { true })")
(output / "SessionActivity.swift").write_text(session)
PY
swiftc -module-cache-path "$output/cache" -swift-version 5 \
    "$output/PreciseVolumeRollerService.swift" "$output/SessionActivity.swift" \
    "$sources/Audio/PreciseVolumeRollerSupport.swift" "$sources/Notch/NotchVolumeKeyGate.swift" \
    "$sources/SessionActivitySupport.swift" tests/PreciseVolumeLifecycleTests.swift -o "$output/check"
"$output/check"
