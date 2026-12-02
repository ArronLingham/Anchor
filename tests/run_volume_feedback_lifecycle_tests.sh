#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
output=$(mktemp -d)
trap 'rm -rf "$output"' EXIT
python3 - "$output/VolumeFeedbackLifecycle.swift" <<'PY'
from pathlib import Path
import sys
source = Path("Anchor/Managers/System/SystemChangesObserver.swift").read_text()
player = source[source.index("private final class VolumeFeedbackPlayer"):].replace(
    'Bundle.main.url(forResource: "audio-feedback", withExtension: "m4a")',
    'Optional(URL(fileURLWithPath: "/fixture-audio"))',
)
fixture = Path("tests/VolumeFeedbackLifecycleTests.swift").read_text()
Path(sys.argv[1]).write_text(fixture + "\n" + player)
PY
xcrun swiftc -parse-as-library -swift-version 5 -module-cache-path "$output/cache" \
    "$output/VolumeFeedbackLifecycle.swift" -o "$output/check"
"$output/check"
