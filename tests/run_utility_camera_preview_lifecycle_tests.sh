#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
output=$(mktemp -d)
trap 'rm -rf "$output"' EXIT
python3 - "$output/CameraPreviewMethods.swift" <<'PY'
from pathlib import Path
import sys

source = Path("Packages/AnchorUtilities/Sources/AnchorUtilities/Services/QuickTools/CameraPreviewService.swift").read_text()
hide = source[source.index("    func hide() {"):source.index("    // MARK: - Capture")]
admission = source[source.index("    func acceptsPresentation("):source.index("    private func beginCapture()")]
selection = source[source.index("    func selectCamera("):source.index("    private func refreshDevices()")]
selection = selection[:selection.index("        sessionQueue.async")] + """
        precondition(acceptsPresentation(id) && self.session == session)
        sessionChanges += 1
    }
"""
hotplug = source[source.index("    private func installDeviceObservers("):source.index("    // MARK: - Panel")]
hotplug = hotplug.replace("NotificationCenter.default", "CameraNotificationCenter.shared")
Path(sys.argv[1]).write_text(
    "import Foundation\nextension CameraPreviewFixture {\n"
    + (hide + admission + selection + hotplug).replace("private func", "func")
    + "}\n"
)
PY
xcrun swiftc -swift-version 5 -module-cache-path "$output/module-cache" "$output/CameraPreviewMethods.swift" tests/UtilityCameraPreviewLifecycleTests.swift -o "$output/check"
"$output/check"
