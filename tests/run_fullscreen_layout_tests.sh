#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
task_tmp=$(mktemp -d)
trap 'rm -rf "$task_tmp"' EXIT
swiftc Anchor/Components/Music/CadenceLayout/{FullScreenPlayerLayout,FullScreenMouseShake}.swift tests/FullscreenLayoutTests.swift -o "$task_tmp/tests"
"$task_tmp/tests"
