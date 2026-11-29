#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
output=$(mktemp -d)
trap 'rm -rf "$output"' EXIT
sed '/^import Defaults$/d' Anchor/Managers/Productivity/TimerManager.swift > "$output/TimerManager.swift"
xcrun swiftc -swift-version 5 "$output/TimerManager.swift" tests/MirroredTimerLifecycleTests.swift -o "$output/check"
"$output/check"
