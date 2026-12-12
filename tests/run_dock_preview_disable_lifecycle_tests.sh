#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
output=$(mktemp -d)
trap 'rm -rf "$output"' EXIT
python3 - "$output/DockPreviewMethods.swift" <<'PY'
from pathlib import Path
import sys

source = Path("Packages/AnchorUtilities/Sources/AnchorUtilities/Services/DockPreview/DockPreviewService.swift").read_text()

def methods(start, end):
    offset = source.index(start)
    return source[offset:source.index(end, offset)]

lifecycle = methods("    func stop()", "    func preview(")
close = methods("    func closeWindow(", "    func toggleMinimized(")
pointer = methods("    private func stopTap()", "    /// The synchronous twin")
teardown = methods("    private func endSession()", "    private func cancelPendingHover()")
confirmation = methods("    private func finishClosing(", "    private func applyClosedWindowRemoval(")
fixture_methods = (lifecycle + close + pointer + teardown + confirmation).replace("private func", "func")
Path(sys.argv[1]).write_text("import AppKit\n\nextension DockPreviewFixture {\n" + fixture_methods + "}\n")
PY
xcrun swiftc -swift-version 5 "$output/DockPreviewMethods.swift" tests/DockPreviewDisableLifecycleTests.swift -o "$output/check"
"$output/check"
