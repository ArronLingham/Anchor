#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
output=$(mktemp -d)
trap 'if test -f "$output/check"; then unlink "$output/check"; fi; rmdir "$output"' EXIT
xcrun swiftc Anchor/Components/Music/CadenceLayout/DesktopPlayerPreset.swift tests/DesktopPlayerPresetTests.swift -o "$output/check"
"$output/check"
