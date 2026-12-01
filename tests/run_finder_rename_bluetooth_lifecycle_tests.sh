#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
output=$(mktemp -d)
trap 'rm -rf "$output"' EXIT
services=Packages/AnchorUtilities/Sources/AnchorUtilities/Services
xcrun swiftc -swift-version 5 \
    "$services/Bluetooth/BluetoothSleepService.swift" \
    "$services/Bluetooth/BluetoothSleepSupport.swift" \
    "$services/Finder/FinderRenameService.swift" \
    "$services/Finder/FinderRenameSupport.swift" \
    tests/FinderRenameBluetoothLifecycleTests.swift -o "$output/check"
"$output/check"
