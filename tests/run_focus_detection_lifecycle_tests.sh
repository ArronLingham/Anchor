#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
output=$(mktemp -d)
trap 'rm -rf "$output"' EXIT
python3 - "$output/main.swift" <<'PY'
from pathlib import Path
import sys

source = Path("Anchor/Managers/System/DoNotDisturbManager.swift").read_text()
session = source[source.index("private final class FocusMonitoringSession"):source.index("private final class FocusLogStream")]
Path(sys.argv[1]).write_text("import Darwin\nimport Foundation\n" + session)
PY
cat >> "$output/main.swift" <<'SWIFT'
if CommandLine.arguments.dropFirst().first == "park" {
    if CommandLine.arguments.contains("--ignore-terminate") { signal(SIGTERM, SIG_IGN) }
    let marker = URL(fileURLWithPath: CommandLine.arguments[2])
    try String(getpid()).write(to: marker, atomically: true, encoding: .utf8)
    while true { pause() }
}

private let session = FocusMonitoringSession()
private let executable = URL(fileURLWithPath: CommandLine.arguments[0])
private let marker = URL(fileURLWithPath: CommandLine.arguments[1])

func awaitPID() -> pid_t {
    for _ in 0..<300 {
        if let data = try? String(contentsOf: marker, encoding: .utf8),
           let pid = pid_t(data) { return pid }
        Thread.sleep(forTimeInterval: 0.01)
    }
    fatalError("Fixture child did not start")
}

func expectExited(_ pid: pid_t) {
    for _ in 0..<300 {
        if kill(pid, 0) == -1 && errno == ESRCH { return }
        Thread.sleep(forTimeInterval: 0.01)
    }
    fatalError("Fixture child survived cancellation")
}

let original = session.replace(active: true)!
let completed = DispatchSemaphore(value: 0)
DispatchQueue.global().async {
    precondition(session.readHistory(ticket: original, arguments: ["park", marker.path], executable: executable) == nil)
    completed.signal()
}
let child = awaitPID()
session.replace(active: false)
let replacement = session.replace(active: true)!
precondition(replacement != original)
precondition(completed.wait(timeout: .now() + 3) == .success)
expectExited(child)
try FileManager.default.removeItem(at: marker)

precondition(session.readHistory(ticket: original, arguments: ["park", marker.path], executable: executable) == nil)
precondition(!FileManager.default.fileExists(atPath: marker.path))

// A large output stream must be drained while the child is running. The last
// matching line must remain available once the bounded buffer has rolled over.
let output = session.readHistory(ticket: replacement,
                                 arguments: ["-c", "/usr/bin/yes synthetic | /usr/bin/head -n 50000; printf 'final\\n'"],
                                 executable: URL(fileURLWithPath: "/bin/sh"))
precondition(output?.count == 256 * 1024)
precondition(output?.suffix(6) == Data("final\n".utf8))

precondition(session.readHistory(ticket: replacement, arguments: ["park", marker.path, "--ignore-terminate"],
                                 executable: executable, timeout: .seconds(1)) == nil)
expectExited(awaitPID())
precondition(session.ticket == replacement)
print("Focus history retired-launch, running-child cancellation, bounded-output, and timeout checks passed")
SWIFT
xcrun swiftc -swift-version 5 -module-cache-path "$output/modules" "$output/main.swift" -o "$output/check"
"$output/check" "$output/child"
