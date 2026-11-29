#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
output=$(mktemp -d)
trap 'rm -rf "$output"' EXIT
manager=Anchor/Managers/Media/FullScreenArtworkWindowManager.swift
{
    printf 'import Foundation\nstruct WallpaperRecovery {\n'
    sed -n '/    private nonisolated static func backupItemIfNeeded/,/^    }$/p' "$manager" |
        sed 's/private nonisolated static func/static func/'
    sed -n '/    private func restoreLiveWallpaperResource(_ destination:/,/^    }$/p' "$manager" |
        sed 's/private func/func/'
    printf '}\n'
} > "$output/WallpaperRecovery.swift"
xcrun swiftc -swift-version 5 "$output/WallpaperRecovery.swift" tests/LockScreenWallpaperRecoveryTests.swift -o "$output/check"
"$output/check"
