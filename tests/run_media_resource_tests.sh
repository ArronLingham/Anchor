#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
media_test_output=$(mktemp -d)
trap 'rm -rf "$media_test_output"' EXIT
swiftc -swift-version 5 Anchor/Models/PlaybackState.swift Anchor/MediaControllers/MediaControllerProtocol.swift \
  'Anchor/MediaControllers/YouTube Music Controller/YouTubeMusicModels.swift' \
  'Anchor/MediaControllers/YouTube Music Controller/YouTubeMusicController.swift' \
  tests/YouTubeMusicResourceTests.swift -o "$media_test_output/check"
"$media_test_output/check"
{
  printf 'import Foundation\n'
  sed -n '/^final class MediaAdapterLifetime {/,$p' Anchor/MediaControllers/NowPlayingController.swift
} > "$media_test_output/JSONLinesPipeHandler.swift"
swiftc -swift-version 5 "$media_test_output/JSONLinesPipeHandler.swift" \
  Anchor/Models/PlaybackState.swift Anchor/MediaControllers/MediaControllerProtocol.swift \
  Anchor/Helpers/AppleScriptHelper.swift tests/MediaAdapterPipeLifecycleTests.swift -o "$media_test_output/pipe-check"
"$media_test_output/pipe-check"
