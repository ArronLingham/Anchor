#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
output=$(mktemp -d)
trap 'rm -rf "$output"' EXIT
utility=Packages/AnchorUtilities/Sources/AnchorUtilities
python3 - "$utility/Services/QuitProtection/QuitProtectionService.swift" \
    "$utility/Services/Switcher/AppSwitcher.swift" "$output/Confirmation.swift" <<'PY'
from pathlib import Path
import sys
source = Path(sys.argv[1]).read_text()
sections = [
    ("    func syncWithPreferences()", "    func exceptions("),
    ("    private func observeSession(", "    private func start()"),
    ("    private func stop(", "    private func watchForLostReleases()"),
    ("    private func finishDrainIfPossible()", "    private func removeTap()"),
    ("    func suspend()", "    private func installTap()"),
    ("    private func acceptsConfirmation(", "    private func cancelPending()"),
    ("    struct SelectionConfirmation", "    /// The same panel"),
]
def extract(source, sections):
    return "".join(source[source.index(start):source.index(end, source.index(start))]
                   for start, end in sections).replace("private func", "func").replace("private struct", "struct")

switcher = Path(sys.argv[2]).read_text()
switcher_sections = [
    ("    private struct PendingLetterConfirmation", "    private var pendingLetterConfirmation"),
    ("    private func runProtectedLetterAction(", "    private func performLetterAction("),
    ("    func cancelLetterConfirmation(", "    /// Closes the highlighted window"),
]
Path(sys.argv[3]).write_text(
    "import Foundation\nextension QuitProtectionFixture {\n" + extract(source, sections) + "}\n"
    + "extension AppSwitcher {\n" + extract(switcher, switcher_sections) + "}\n"
)
PY
xcrun swiftc -swift-version 5 "$utility/Core/QuitProtectionSupport.swift" \
    "$output/Confirmation.swift" tests/QuitProtectionDisableTests.swift -o "$output/check"
"$output/check"
