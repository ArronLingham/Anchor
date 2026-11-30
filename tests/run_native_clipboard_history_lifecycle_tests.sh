#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
python3 - "$work" <<'PY'
from pathlib import Path
import sys

out = Path(sys.argv[1])
manager = Path("Anchor/Managers/Clipboard/ClipboardManager.swift").read_text()
manager = manager.replace("import Defaults\n", "")
manager = manager.replace("UserDefaults.standard", "HistoryFixture.defaults")
manager = manager.replace("NSPasteboard.general", "HistoryFixture.pasteboard")
manager = manager.replace("NSWorkspace.shared.frontmostApplication", "HistoryFixture.frontmost")
manager += """
extension ClipboardManager {
    var expiryForTest: DispatchWorkItem? { expiryWorkItem }
    var pollTimerForTest: Timer? { timer }
    func pollForTest() { pollClipboard() }
}
"""
(out / "ClipboardManager.swift").write_text(manager)
policy = Path("Anchor/Models/ProductivityWorkflows.swift").read_text()
policy = policy[policy.index("enum ClipboardCapturePolicy"):policy.index("struct ClipboardSearchDocument")]
(out / "ClipboardCapturePolicy.swift").write_text("import Foundation\n" + policy)
PY
swiftc -swift-version 5 -D DEBUG "$work"/{ClipboardManager,ClipboardCapturePolicy}.swift \
    tests/NativeClipboardHistoryLifecycleTests.swift -o "$work/check"
ANCHOR_TEST_SUPPORT_DIRECTORY="$work/data" "$work/check"
