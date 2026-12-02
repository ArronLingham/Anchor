#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
output=$(mktemp -d)
trap 'rm -rf "$output"' EXIT
xcrun swiftc -swift-version 5 -module-cache-path "$output/modules" \
    Packages/AnchorUtilities/Sources/AnchorUtilities/Services/Switcher/WindowServerCaptureQueue.swift \
    tests/ScreenCaptureRequestQueueTests.swift -o "$output/check"
"$output/check"
