#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

python3 - "$work" <<'PY'
from pathlib import Path
import sys

source = Path("Packages/AnchorUtilities/Sources/AnchorUtilities/Services/Cleaner/CleanerScheduler.swift").read_text()
generation = source.index("struct CleanerSchedulerGeneration")
generation_end = source.index("\n}", generation) + len("\n}")
run = source.index("    private func runAutomaticCleanup()")
run_end = source.index("    private func finishRun(", run)
Path(sys.argv[1], "CleanerScheduler.swift").write_text(
    "import Combine\nimport Foundation\n" + source[generation:generation_end] + '''

final class CleanerScheduler {
    var isEnabled = true
    var generation = CleanerSchedulerGeneration()
    var activeRun: UUID?
    var runObserver: AnyCancellable?
    var acceptedMove = false
    var retryCount = 0
    var finishedMoves = 0

    private func stop() { fatalError("Unexpected disarm") }
    private func schedule(at fireDate: Date) { retryCount += 1 }
    private func scheduleNext() { fatalError("Unexpected reschedule") }
    private func finishRun(freed: Int64, failed: Int, ticket: Int) {
        finishedMoves += 1
        activeRun = nil
        runObserver = nil
    }
''' + source[run:run_end].replace("private func runAutomaticCleanup", "func runAutomaticCleanup", 1) + "}\n")
PY

swiftc "$work/CleanerScheduler.swift" tests/CleanerSchedulerDisablementTests.swift -o "$work/check"
"$work/check"
