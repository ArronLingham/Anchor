#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

python3 - "$work" <<'PY'
from pathlib import Path
import sys

source = Path("Anchor/Managers/Clipboard/ClipboardPanelManager.swift").read_text()
start = source.index("struct ClipboardPanelPresentationGate")
end = source.index("class ClipboardPanelManager")
Path(sys.argv[1], "Gate.swift").write_text(source[start:end])
PY

python3 - "$work" <<'PY'
from pathlib import Path
import sys

Path(sys.argv[1], "Tests.swift").write_text('''
@main
struct ClipboardPanelLifecycleTests {
    static func main() {
        var gate = ClipboardPanelPresentationGate()
        precondition(gate.capture(enabled: false) == nil)

        let first = gate.capture(enabled: true)!
        precondition(gate.accepts(first, enabled: true))
        precondition(!gate.accepts(first, enabled: false))

        gate.revoke()
        precondition(!gate.accepts(first, enabled: true), "disable must retire an in-flight biometric reply")

        let second = gate.capture(enabled: true)!
        precondition(gate.accepts(second, enabled: true))
        precondition(!gate.accepts(first, enabled: true), "off-on must not revive the old request")

        gate.revoke()
        precondition(!gate.accepts(second, enabled: true), "hide or a newer request must retire the prior request")
        print("Native clipboard panel request lifecycle passed")
    }
}
''')
PY

swiftc "$work/Gate.swift" "$work/Tests.swift" -o "$work/check"
"$work/check"

python3 - <<'PY'
from pathlib import Path

launcher = Path("Anchor/Managers/Launcher/LauncherCommand.swift").read_text()
dashboard = Path("Anchor/Components/Dashboard/DashboardView.swift").read_text()
manager = Path("Anchor/Managers/Clipboard/ClipboardPanelManager.swift").read_text()

assert 'guard Defaults[.enableClipboardManager] else { return }' in launcher
assert 'candidates.removeAll { $0.id == "anchor.clipboard" }' in launcher
assert '$0 != .clipboard || clipboardEnabled' in dashboard
assert 'presentationGate.accepts(ticket, enabled: Defaults[.enableClipboardManager])' in manager
assert 'self?.hideClipboardPanel()' in manager
print("Native clipboard panel route guards passed")
PY
