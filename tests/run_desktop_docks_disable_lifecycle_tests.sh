#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
output=$(mktemp -d)
trap 'rm -rf "$output"' EXIT
python3 - "$output/WorkspaceManager.swift" <<'PY'
from pathlib import Path
import sys

source = Path("Anchor/Managers/Workspace/DesktopWorkspaceManager.swift").read_text()
lifecycle = source[:source.index("    func recentApps(")]
schedule = source[source.index("    func toggleShowAllDocks()"):source.index("    private func evaluateEnvironment()")]
shortcut = source[source.index("    private func cancelModeApply()"):source.index("    func captureLayout(")]
shortcut = shortcut.replace('"/usr/bin/shortcuts"', '"/bin/sleep"').replace('["run", name]', '[name]')
isolated = (lifecycle + schedule + shortcut).replace("    private var ", "    var ")
for callback in ("scheduleModeObservation", "runEnvironmentCheck", "runShortcut"):
    isolated = isolated.replace(f"    private func {callback}", f"    func {callback}")
# Keep the power observer context private in the fixture as in production.
isolated = isolated.replace("    var powerObservation:", "    private var powerObservation:")
Path(sys.argv[1]).write_text(isolated + "    var environmentScans = 0\n    func evaluateEnvironment() { environmentScans += 1 }\n}\n")
PY
xcrun swiftc -swift-version 5 "$output/WorkspaceManager.swift" tests/DesktopDocksDisableLifecycleTests.swift -o "$output/check"
"$output/check"
