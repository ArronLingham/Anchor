#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

python3 - "$work/Service.swift" <<'PY'
from pathlib import Path
import sys

services = Path("Packages/AnchorUtilities/Sources/AnchorUtilities/Services")
service = (services / "FocusFollowsMouse/FocusFollowsMouseService.swift").read_text()
service = service[service.index("final class FocusFollowsMouseService"):service.index("    private func finishEvaluation")]
reset = (services / "FocusFollowsMouse/FocusFollowsMouseService.swift").read_text().split("    private func resetMovement()", 1)[1].split("    /// Nothing held down:", 1)[0]
state = (services / "FocusFollowsMouse/FocusFollowsMouseSupport.swift").read_text().split("struct FocusFollowsMouseEvaluation", 1)[1]
activity = (services / "SessionActivity.swift").read_text().replace("import AppKit\n", "")
fixture = Path("tests/UtilityFocusFollowsMouseLifecycleTests.swift").read_text()
Path(sys.argv[1]).write_text("import Foundation\nimport CoreGraphics\n" + activity + service + "    private func resetMovement()" + reset + "}\nstruct FocusFollowsMouseEvaluation" + state + fixture)
PY
xcrun swiftc -swift-version 5 -parse-as-library "$work/Service.swift" -o "$work/check"
"$work/check"
