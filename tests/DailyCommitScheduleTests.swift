import AppKit
import AnchorUtilities
import Defaults
import Foundation

enum Logger {
    enum Category { case lifecycle }
    static func log(_ message: String, category: Category) {}
}

@main
struct DailyCommitScheduleTests {
    @MainActor static func main() async throws {
        var failures = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String) {
            if !condition() { failures += 1; print("FAIL: \(message)") }
        }
        let now = Date()
        let calendar = Calendar.current
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
        Defaults[.gitDailyCommitCount] = 2
        Defaults[.gitDailyCommitRandomCount] = false
        check(GitCommitManager.dailyTarget(on: now) == 2, "fixed count stays unchanged")
        Defaults[.gitDailyCommitRandomCount] = true
        Defaults[.gitDailyCommitCountSeed] = 81273
        Defaults[.gitDailyCommitMinimumCount] = 3
        Defaults[.gitDailyCommitMaximumCount] = 7
        let target = GitCommitManager.dailyTarget(on: now)
        check((3...7).contains(target), "random target is inclusive")
        check(target == GitCommitManager.dailyTarget(on: now), "re-reading today's target is stable")
        Defaults[.gitDailyCommitLastRun] = now
        Defaults[.gitDailyCommitDoneToday] = target - 1
        check(!GitCommitManager.quotaUsedForToday(), "quota allows the last scheduled slot")
        Defaults[.gitDailyCommitDoneToday] = target
        check(GitCommitManager.quotaUsedForToday(), "quota stops at the random target")
        let next = GitCommitManager.shared.nextFireDate(after: now)!
        check(calendar.isDate(next, inSameDayAs: tomorrow), "completed quota schedules tomorrow")
        let tomorrowTarget = GitCommitManager.dailyTarget(on: tomorrow)
        let start = 21.0 * 3600 + 7 * 60
        let end = min(start + 4 * 3600, 24 * 3600 - 60)
        let expectedRandomDay = tomorrow.addingTimeInterval(start + (end - start) / Double(tomorrowTarget) * 0.5)
        check(abs(next.timeIntervalSince(expectedRandomDay)) < 0.001, "tomorrow uses its own target for slot spacing")
        let lateToday = calendar.startOfDay(for: now).addingTimeInterval(20 * 3600)
        Defaults[.gitDailyCommitHour] = 1
        Defaults[.gitDailyCommitMinute] = 0
        Defaults[.gitDailyCommitLastRun] = lateToday
        Defaults[.gitDailyCommitDoneToday] = 1
        let catchUp = GitCommitManager.shared.nextFireDate(after: lateToday)!
        check(catchUp >= lateToday.addingTimeInterval(60), "overdue remaining slots do not fire immediately together")
        let midday = calendar.startOfDay(for: now).addingTimeInterval(12 * 3600)
        Defaults[.gitDailyCommitRandomCount] = false
        Defaults[.gitDailyCommitCount] = 25
        Defaults[.gitDailyCommitRandomTime] = true
        Defaults[.gitDailyCommitWindowStartHour] = 9
        Defaults[.gitDailyCommitWindowEndHour] = 22
        Defaults[.gitDailyCommitLastRun] = midday
        Defaults[.gitDailyCommitDoneToday] = 1
        let spreadNext = GitCommitManager.shared.nextFireDate(after: midday)!
        check(spreadNext > midday.addingTimeInterval(60), "missed slots are spread instead of creating a restart burst")
        check(spreadNext < calendar.startOfDay(for: midday).addingTimeInterval(22 * 3600), "catch-up stays within the configured window")
        Defaults[.gitDailyCommitRandomTime] = false
        Defaults[.gitDailyCommitLastRun] = now
        Defaults[.gitDailyCommitRandomCount] = false
        Defaults[.gitDailyCommitCount] = 1
        Defaults[.gitDailyCommitHour] = 9
        Defaults[.gitDailyCommitMinute] = 17
        Defaults[.gitDailyCommitRandomTime] = false
        Defaults[.gitDailyCommitDoneToday] = 1
        let fixedNext = GitCommitManager.shared.nextFireDate(after: now)!
        let expected = calendar.date(bySettingHour: 9, minute: 17, second: 0, of: tomorrow)!
        check(fixedNext == expected, "tomorrow's single fixed slot uses tomorrow and the configured time")
        Defaults[.gitDailyCommitLastRun] = nil
        let past = calendar.date(bySettingHour: 9, minute: 17, second: 0, of: calendar.startOfDay(for: now))!
        check(GitCommitManager.shared.nextFireDate(after: now) == past, "an overdue slot stays on the current day for catch-up")
        Defaults[.gitDailyCommitRandomCount] = true
        Defaults[.gitDailyCommitMinimumCount] = 0
        Defaults[.gitDailyCommitMaximumCount] = 0
        check(GitCommitManager.quotaUsedForToday(), "a zero target permits no commits")
        check(GitCommitManager.shared.nextFireDate(after: now) == nil, "an all-zero range schedules no timer")
        Defaults[.gitDailyCommitMaximumCount] = 1
        let zeroPair = (0..<90).compactMap { offset -> Date? in
            let day = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now))!
            let next = calendar.date(byAdding: .day, value: 1, to: day)!
            return GitCommitManager.dailyTarget(on: day) == 0 && GitCommitManager.dailyTarget(on: next) == 0 ? day : nil
        }.first!
        let zeroTomorrow = calendar.date(byAdding: .day, value: 1, to: zeroPair)!
        let nextCheck = GitCommitManager.shared.nextFireDate(after: zeroPair.addingTimeInterval(12 * 3600))
        check(nextCheck == zeroTomorrow.addingTimeInterval(1), "consecutive zero days schedule a midnight recheck without a commit")
        let temporaryRepo = FileManager.default.temporaryDirectory.appendingPathComponent("anchor-commit-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: temporaryRepo, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryRepo) }
        for key in ProcessInfo.processInfo.environment.keys where key.hasPrefix("GIT_") {
            unsetenv(key)
        }
        setenv("GIT_CONFIG_GLOBAL", "/dev/null", 1)
        setenv("GIT_CONFIG_SYSTEM", "/dev/null", 1)
        func git(_ args: [String], in directory: URL? = nil) throws -> String {
            let result = BoundedProcessRunner.runSeparatedInNewSession(
                "/usr/bin/git", ["-C", (directory ?? temporaryRepo).path] + args,
                timeout: 3, maxOutputBytes: 4096)
            guard result.status == 0 else { throw NSError(domain: "DailyCommitTest", code: Int(result.status)) }
            return String(decoding: result.standardOutput, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        _ = try git(["init", "-q", "--template="])
        _ = try git(["config", "user.name", "Anchor Test"])
        _ = try git(["config", "user.email", "anchor-test@example.invalid"])
        _ = try git(["config", "commit.gpgsign", "false"])
        Defaults[.gitDailyCommitRepos] = [temporaryRepo.path]
        Defaults[.gitDailyCommitEnabled] = true
        Defaults[.gitDailyCommitRandomCount] = true
        Defaults[.gitDailyCommitMinimumCount] = 0
        Defaults[.gitDailyCommitMaximumCount] = 0
        Defaults[.gitDailyCommitDoneToday] = 0
        Defaults[.gitDailyCommitLastRun] = nil
        let manager = GitCommitManager.shared
        await manager.performRun(trigger: "test-zero")
        let zeroCommits = try git(["rev-list", "--count", "--all"])
        check(zeroCommits == "0", "a zero target creates no commit in the isolated repository")
        Defaults[.gitDailyCommitMinimumCount] = 1
        Defaults[.gitDailyCommitMaximumCount] = 1
        async let first: Void = manager.performRun(trigger: "test")
        async let second: Void = manager.performRun(trigger: "test")
        _ = await (first, second)
        let commitCount = try git(["rev-list", "--count", "HEAD"])
        check(commitCount == "1", "overlapping callbacks create only one commit in an isolated repository")
        check(Defaults[.gitDailyCommitDoneToday] == 1, "the daily count increments once")

        let other = temporaryRepo.appendingPathComponent("another")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        _ = try git(["init", "-q", "--template="], in: other)
        _ = try git(["config", "user.name", "Anchor Test"], in: other)
        _ = try git(["config", "user.email", "anchor-test@example.invalid"], in: other)
        _ = try git(["config", "commit.gpgsign", "false"], in: other)
        let hook = temporaryRepo.appendingPathComponent(".git/hooks/pre-commit")
        try FileManager.default.createDirectory(at: hook.deletingLastPathComponent(), withIntermediateDirectories: true)
        let entered = temporaryRepo.appendingPathComponent(".git/anchor-entered")
        let release = temporaryRepo.appendingPathComponent(".git/anchor-release")
        try Data("existing staged work".utf8).write(to: temporaryRepo.appendingPathComponent("staged.txt"))
        _ = try git(["add", "--", "staged.txt"])
        let stagedTree = try git(["write-tree"])
        let initialTree = try git(["rev-parse", "HEAD^{tree}"])
        try """
        #!/bin/sh
        touch .git/anchor-entered
        remaining=100
        while [ ! -f .git/anchor-release ] && [ "$remaining" -gt 0 ]; do
            sleep 0.05
            remaining=$((remaining - 1))
        done
        test -f .git/anchor-release
        """.write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        Defaults[.gitDailyCommitEnabled] = false
        manager.start()
        defer { manager.stop() }
        Defaults[.gitDailyCommitRepos] = [temporaryRepo.path, other.path]
        Defaults[.gitDailyCommitLastRun] = nil
        Defaults[.gitDailyCommitDoneToday] = 0
        Defaults[.gitDailyCommitEnabled] = true
        let automatic = Task { await manager.performRun(trigger: "disablement-test") }
        for _ in 0..<160 {
            if FileManager.default.fileExists(atPath: entered.path) { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        check(FileManager.default.fileExists(atPath: entered.path), "the first repository reached the transaction hook")
        if case .ready(let releaseTermination) = GitCommitManager.reserveTermination() {
            releaseTermination()
            check(false, "an accepted Git transaction refuses termination")
        }
        Defaults[.gitDailyCommitEnabled] = false
        Defaults[.gitDailyCommitEnabled] = true
        try Data().write(to: release)
        await automatic.value
        let acceptedCount = try git(["rev-list", "--count", "HEAD"])
        let untouchedCount = try git(["rev-list", "--count", "--all"], in: other)
        check(acceptedCount == "2", "the accepted repository finishes after disablement")
        check(untouchedCount == "0", "rapid re-enable cannot launch a second repository from the old run")
        check(Defaults[.gitDailyCommitDoneToday] == 1, "the accepted run retains its quota bookkeeping")
        let checkpointTree = try git(["rev-parse", "HEAD^{tree}"])
        let pendingTree = try git(["write-tree"])
        check(checkpointTree == initialTree && pendingTree == stagedTree, "an empty checkpoint preserves the staged index")

        if case .ready(let releaseTermination) = GitCommitManager.reserveTermination() {
            await manager.performRun(trigger: "reserved-exit", force: true)
            let reservedCount = try git(["rev-list", "--count", "HEAD"])
            check(reservedCount == acceptedCount, "an approved exit blocks a new manual run")
            releaseTermination()
        } else {
            check(false, "an idle app can reserve termination after the Git transaction")
        }

        Defaults[.gitDailyCommitEnabled] = false
        Defaults[.gitDailyCommitRepos] = [temporaryRepo.path]
        Defaults[.gitDailyCommitStageChanges] = true
        try FileManager.default.removeItem(at: other)
        await manager.performRun(trigger: "explicit-staging", force: true)
        let included = try git(["show", "HEAD:staged.txt"])
        check(included == "existing staged work", "the explicit staging option can commit user files")
        print("Daily Commit scheduling: \(failures == 0 ? "passed" : "failed")")
        if failures != 0 { exit(1) }
    }
}
