#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Compile the native manager with fixture preferences and battery events.
sed '/^import Defaults$/d' Anchor/Managers/System/SystemAlertManager.swift > "$work/Manager.swift"
cat tests/SystemAlertDisableLifecycleTests.swift >> "$work/Manager.swift"
xcrun swiftc -swift-version 5 -parse-as-library "$work/Manager.swift" -o "$work/check"
"$work/check"
