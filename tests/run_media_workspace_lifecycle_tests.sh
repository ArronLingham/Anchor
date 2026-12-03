#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
output=$(mktemp -d)
trap 'rm -rf "$output"' EXIT
python3 - "$output/WorkspaceMethods.swift" <<'PY'
from pathlib import Path
import sys

source = Path("Packages/AnchorUtilities/Sources/AnchorUtilities/UI/Media/MediaWorkspaceView.swift").read_text()
parts = [
    source[source.index("    private func workspaceAdmission()"):source.index("    private var layout:")],
    source[source.index("    private static var activePanel:"):source.index("    private func setInputs(")],
]
methods = "".join(parts).replace("private ", "")
# Swift extensions cannot store the static panel slot.
methods = "\n".join(line for line in methods.splitlines()
                    if not line.strip().startswith("static var activePanel:"))
Path(sys.argv[1]).write_text("import Foundation\nimport UniformTypeIdentifiers\n" +
                            "extension MediaWorkspaceFixture {\n" + methods + "\n}\n")
PY
xcrun swiftc -swift-version 5 -module-cache-path "$output/module-cache" \
  "$output/WorkspaceMethods.swift" tests/MediaWorkspaceLifecycleTests.swift \
  Packages/AnchorUtilities/Sources/AnchorUtilities/App/SystemActionExitGate.swift -o "$output/check"
"$output/check"
