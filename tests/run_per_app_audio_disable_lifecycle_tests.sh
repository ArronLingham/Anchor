#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
output=$(mktemp -d)
trap 'rm -rf "$output"' EXIT
# Use the production manager with isolated defaults and fake HAL resources.
sed -e '/^import Defaults$/d' -e '/^import AudioToolbox$/d' \
    Anchor/Audio/PerAppAudioManager.swift > "$output/PerAppAudioManager.swift"
xcrun swiftc -swift-version 5 -module-cache-path "$output/cache" \
    "$output/PerAppAudioManager.swift" tests/PerAppAudioDisableLifecycleTests.swift -o "$output/check"
"$output/check"
