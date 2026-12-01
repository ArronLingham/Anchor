#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
output=$(mktemp -d)
trap 'rm -rf "$output"' EXIT
utility=Packages/AnchorUtilities/Sources/AnchorUtilities
python3 - "$utility/Services/QuitProtection/QuitProtectionService.swift" "$output/Confirmation.swift" <<'PY'
from pathlib import Path
import sys
source = Path(sys.argv[1]).read_text()
start = source.index("    private func acceptsConfirmation(")
end = source.index("    private func cancelPending()", start)
methods = source[start:end].replace("private func", "func")
Path(sys.argv[2]).write_text("import Foundation\nextension QuitProtectionFixture {\n" + methods + "}\n")
PY
xcrun swiftc -swift-version 5 "$utility/Core/QuitProtectionSupport.swift" \
    "$output/Confirmation.swift" tests/QuitProtectionDisableTests.swift -o "$output/check"
"$output/check"
