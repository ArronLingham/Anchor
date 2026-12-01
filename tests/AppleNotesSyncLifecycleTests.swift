import AppKit
import Defaults
import Foundation

struct NoteItem: Identifiable, Equatable {
    var id = UUID()
    var title: String
    var content: String
    var creationDate: Date
    var modificationDate: Date
    var colorIndex: Int
    var isPinned = false
    var appleNotesId: String?
    var pendingAppleNotesEdit = false
}

extension Defaults.Key where Value == [NoteItem] {
    static var savedNotes: Self { .init("savedNotes", default: []) }
}
extension Defaults.Key where Value == Set<String> {
    static var locallyRemovedAppleNoteIDs: Self { .init("locallyRemovedAppleNoteIDs", default: []) }
}
extension Defaults.Key where Value == Date? {
    static var appleNotesLastSyncDate: Self { .init("lastSync", default: nil) }
}

@MainActor
enum AppleScriptHelper {
    static var beforeAdmission: ((String) -> Void)?
    static var handler: ((String) async throws -> NSAppleEventDescriptor?)!
    static func execute(_ script: String, whileAllowed: @escaping @Sendable () -> Bool) async throws -> NSAppleEventDescriptor? {
        beforeAdmission?(script)
        guard whileAllowed() else { throw CancellationError() }
        return try await handler(script)
    }
}

@main
struct AppleNotesSyncLifecycleTests {
    @MainActor static func main() async {
        var failures = 0
        func check(_ value: @autoclosure () -> Bool, _ label: String) {
            if !value() { failures += 1; print("FAIL: \(label)") }
        }
        Defaults[.enableNotes] = true
        Defaults[.enableAppleNotesSync] = true
        let note = NoteItem(title: "Fixture", content: "local", creationDate: Date(), modificationDate: Date(), colorIndex: 0)
        Defaults[.savedNotes] = [note]
        var scripts: [String] = []
        let queuedSession = AppleNotesSyncManager.shared.captureSession()!
        Defaults[.enableNotes] = false
        Defaults[.enableNotes] = true
        AppleScriptHelper.handler = { script in
            scripts.append(script)
            return NSAppleEventDescriptor(string: "")
        }
        let queuedSync = await AppleNotesSyncManager.shared.sync(localNotes: [note], session: queuedSession)
        let queuedPush = await AppleNotesSyncManager.shared.pushNote(note, session: queuedSession)
        await AppleNotesSyncManager.shared.deleteRemoteNote(appleNotesId: "fixture", session: queuedSession)
        check(queuedSync == nil && queuedPush == nil, "queued work from a prior session is rejected")
        check(scripts.isEmpty, "queued sync, push and delete start no scripts after off and on")

        AppleScriptHelper.handler = { script in
            scripts.append(script)
            Defaults[.enableNotes] = false
            return NSAppleEventDescriptor(string: "")
        }
        let stoppedAfterFetch = await AppleNotesSyncManager.shared.sync(localNotes: [note])
        check(stoppedAfterFetch == nil, "off during fetch returns no snapshot")
        check(scripts.count == 1, "off during fetch starts no later remote operation")
        check(Defaults[.savedNotes] == [note], "off during fetch preserves local data")

        Defaults[.enableNotes] = true
        scripts = []
        AppleScriptHelper.handler = { script in
            scripts.append(script)
            Defaults[.enableNotes] = false
            Defaults[.enableNotes] = true
            return NSAppleEventDescriptor(string: "")
        }
        let staleSession = await AppleNotesSyncManager.shared.sync(localNotes: [note])
        check(staleSession == nil, "off and on during fetch invalidates the earlier session")
        check(scripts.count == 1, "old session starts no write after re-enable")

        Defaults[.enableNotes] = true
        scripts = []
        AppleScriptHelper.handler = { script in
            scripts.append(script)
            var edited = note
            edited.content = "new local edit"
            Defaults[.savedNotes] = [edited]
            return NSAppleEventDescriptor(string: "")
        }
        _ = await AppleNotesSyncManager.shared.sync(localNotes: [note])
        check(!scripts.contains(where: { $0.contains("make new note at folder") }), "a stale local snapshot is not pushed")
        check(Defaults[.savedNotes].first?.content == "new local edit", "a local edit during fetch survives")

        Defaults[.savedNotes] = [note]
        Defaults[.enableNotes] = true
        scripts = []
        AppleScriptHelper.handler = { script in
            scripts.append(script)
            if script.contains("set _folder to folder") { Defaults[.enableNotes] = false }
            return NSAppleEventDescriptor(string: "")
        }
        let stoppedAfterFolder = await AppleNotesSyncManager.shared.sync(localNotes: [note])
        check(stoppedAfterFolder == nil, "off during folder setup returns no snapshot")
        check(!scripts.contains(where: { $0.contains("make new note at folder") }), "off during folder setup starts no note creation")

        Defaults[.enableNotes] = true
        scripts = []
        var second = note
        second.id = UUID()
        second.content = "second local"
        Defaults[.savedNotes] = [note, second]
        AppleScriptHelper.handler = { script in
            scripts.append(script)
            if script.contains("make new note at folder") {
                Defaults[.enableNotes] = false
                return NSAppleEventDescriptor(string: "remote-fixture-id")
            }
            return NSAppleEventDescriptor(string: "")
        }
        let stoppedAfterCreate = await AppleNotesSyncManager.shared.sync(localNotes: [note, second])
        check(stoppedAfterCreate == nil, "off after creation returns no stale snapshot")
        check(Defaults[.savedNotes].first?.appleNotesId == "remote-fixture-id", "completed creation retains its remote ID")
        check(Defaults[.savedNotes].first?.content == "local", "acknowledging creation preserves local content")
        check(scripts.filter { $0.contains("make new note at folder") }.count == 1, "off after first creation prevents a second creation")
        check(Defaults[.savedNotes].last?.appleNotesId == nil, "unstarted creation leaves the second note unlinked")
        Defaults[.enableNotes] = true
        var linked = note
        linked.appleNotesId = "rich-note-id"
        Defaults[.savedNotes] = [linked]
        scripts = []
        AppleScriptHelper.handler = { script in
            scripts.append(script)
            return NSAppleEventDescriptor(string: "")
        }
        let protectedPush = await AppleNotesSyncManager.shared.pushNote(linked)
        check(protectedPush == nil, "linked remote note is not overwritten by a plain-text edit")
        check(scripts.isEmpty, "protecting linked content sends no update script")
        check(Defaults[.savedNotes] == [linked], "blocked remote update preserves local note")
        check(AppleNotesSyncManager.shared.lastError != nil, "blocked remote update reports its limitation")
        scripts = []
        AppleScriptHelper.handler = { script in
            scripts.append(script)
            let remote = ["rich-note-id", "Remote", "1", "2", "Remote text", ""].joined(separator: "\u{241F}")
            return NSAppleEventDescriptor(string: remote)
        }
        let protectedSync = await AppleNotesSyncManager.shared.sync(localNotes: [linked])
        check(protectedSync == nil, "sync does not overwrite a linked remote body")
        check(scripts.count == 1 && scripts[0].contains("plaintext of n"), "sync only reads the remote note")
        check(Defaults[.savedNotes] == [linked], "blocked sync preserves the local edit and link")
        check(AppleNotesSyncManager.shared.lastError != nil, "blocked sync reports its limitation")

        linked.pendingAppleNotesEdit = true
        linked.content = "unsent local edit"
        Defaults[.savedNotes] = [linked]
        scripts = []
        AppleScriptHelper.handler = { script in
            scripts.append(script)
            let remote = ["rich-note-id", "Remote", "1", "9999999999", "New remote text", ""].joined(separator: "\u{241F}")
            return NSAppleEventDescriptor(string: remote)
        }
        let conflictingSync = await AppleNotesSyncManager.shared.sync(localNotes: [linked])
        check(conflictingSync == nil, "newer remote data cannot replace a pending local edit")
        check(Defaults[.savedNotes] == [linked], "pending local edit and link remain intact")
        check(AppleNotesSyncManager.shared.lastError != nil, "pending local edit reports its protection")

        // Save local-only removals before dropping the corresponding records.
        let manager = AppleNotesSyncManager.shared
        Defaults[.enableAppleNotesSync] = false
        var removed = note
        removed.appleNotesId = "removed-while-off"
        var secondRemoved = removed
        secondRemoved.id = UUID()
        secondRemoved.appleNotesId = "also-removed-while-off"
        Defaults[.savedNotes] = [removed, secondRemoved, note]
        scripts = []
        manager.handleLocalRemoval(of: [removed, secondRemoved, note])
        Defaults[.savedNotes] = []
        await Task.yield()
        check(scripts.isEmpty, "local removal with sync off runs no Apple Notes script")
        check(Defaults[.locallyRemovedAppleNoteIDs] == ["removed-while-off", "also-removed-while-off"],
              "local-only deletion records only linked remote IDs")

        let records = ["removed-while-off", "also-removed-while-off", "still-synced"].map {
            [$0, "Remote", "1", "2", "Remote text", ""].joined(separator: "\u{241F}")
        }
        Defaults[.enableAppleNotesSync] = true
        AppleScriptHelper.handler = { script in
            scripts.append(script)
            return NSAppleEventDescriptor(string: records.joined(separator: "\u{241E}"))
        }
        for _ in 0..<2 {
            let result = await manager.sync(localNotes: [])
            check(result?.notes.compactMap(\.appleNotesId) == ["still-synced"],
                  "repeated imports skip locally removed IDs and import unrelated remote notes")
        }
        check(scripts.count == 2 && scripts.allSatisfy { $0.contains("plaintext of n") },
              "reenabling performs reads without deleting suppressed remote records")

        scripts = []
        var enabledRemoval = note
        enabledRemoval.appleNotesId = "delete-while-on"
        AppleScriptHelper.handler = { script in
            scripts.append(script)
            return NSAppleEventDescriptor(string: "")
        }
        manager.handleLocalRemoval(of: [enabledRemoval])
        for _ in 0..<100 where scripts.isEmpty {
            try? await Task.sleep(for: .milliseconds(5))
        }
        check(scripts.count == 1 && scripts[0].contains("delete item 1 of matches"),
              "deletion while enabled continues to delete remotely")
        check(!Defaults[.locallyRemovedAppleNoteIDs].contains("delete-while-on"),
              "deletion while enabled creates no local-only suppression marker")

        var creating = note
        creating.id = UUID()
        Defaults[.savedNotes] = [creating]
        AppleScriptHelper.handler = { script in
            if script.contains("make new note at folder") {
                var edited = creating
                edited.content = "edited during creation"
                Defaults[.savedNotes] = [edited]
                return NSAppleEventDescriptor(string: "created-note-id")
            }
            return NSAppleEventDescriptor(string: "")
        }
        _ = await AppleNotesSyncManager.shared.pushNote(creating)
        check(Defaults[.savedNotes].first?.appleNotesId == "created-note-id", "creation remembers the acknowledged remote ID")
        check(Defaults[.savedNotes].first?.pendingAppleNotesEdit == true, "edit during creation stays marked as unsent")
        check(Defaults[.savedNotes].first?.content == "edited during creation", "edit during creation survives")

        Defaults[.savedNotes] = [note]
        scripts = []
        AppleScriptHelper.handler = { script in
            scripts.append(script)
            return NSAppleEventDescriptor(string: "")
        }
        AppleScriptHelper.beforeAdmission = { _ in
            Defaults[.enableAppleNotesSync] = false
            Defaults[.enableAppleNotesSync] = true
        }
        _ = await manager.pushNote(note)
        await manager.deleteRemoteNote(appleNotesId: "queued-delete")
        _ = await manager.sync(localNotes: [note])
        AppleScriptHelper.beforeAdmission = nil
        check(scripts.isEmpty, "disable and re-enable between dispatch and admission rejects folder, delete and fetch scripts")
        check(manager.lastError == nil, "retiring a sync is not a script error")
        check(Defaults[.savedNotes] == [note], "retired scripts leave the note unchanged")

        scripts = []
        var pendingQuit: UUID?
        AppleScriptHelper.beforeAdmission = { script in
            if script.contains("delete item 1 of matches") {
                pendingQuit = AppleNotesSyncManager.reserveTermination()
            }
        }
        await manager.deleteRemoteNote(appleNotesId: "closing-delete")
        AppleScriptHelper.beforeAdmission = nil
        check(pendingQuit != nil && scripts.isEmpty, "a quit reservation blocks a previously queued delete at script admission")
        if let pendingQuit { AppleNotesSyncManager.cancelTermination(pendingQuit) }

        var rejectedQuit = false
        var readAllowedQuit = false
        AppleScriptHelper.handler = { script in
            if script.contains("plaintext of n"), let reservation = AppleNotesSyncManager.reserveTermination() {
                readAllowedQuit = true
                AppleNotesSyncManager.cancelTermination(reservation)
            }
            if script.contains("make new note at folder") {
                if let reservation = AppleNotesSyncManager.reserveTermination() {
                    AppleNotesSyncManager.cancelTermination(reservation)
                } else {
                    rejectedQuit = true
                }
                Defaults[.enableNotes] = false
                return NSAppleEventDescriptor(string: "admitted-note")
            }
            return NSAppleEventDescriptor(string: "")
        }
        _ = await manager.sync(localNotes: [note])
        check(readAllowedQuit, "a read-only Notes fetch does not block quit")
        check(rejectedQuit, "an admitted Notes write blocks quit")
        check(Defaults[.savedNotes].first?.appleNotesId == "admitted-note", "an admitted write records its remote link before releasing quit")
        if let reservation = AppleNotesSyncManager.reserveTermination() {
            AppleNotesSyncManager.cancelTermination(reservation)
        } else {
            check(false, "a completed Notes write releases quit")
        }

        Defaults[.enableNotes] = true
        Defaults[.savedNotes] = []
        AppleScriptHelper.handler = { _ in NSAppleEventDescriptor(string: "") }
        let completed = await AppleNotesSyncManager.shared.sync(localNotes: [])
        check(completed != nil, "enabled empty sync completes")
        if let completed {
            check(AppleNotesSyncManager.shared.acceptsSession(completed.session), "completed session initially accepted")
            Defaults[.enableAppleNotesSync] = false
            Defaults[.enableAppleNotesSync] = true
            check(!AppleNotesSyncManager.shared.acceptsSession(completed.session), "old result rejected after sync off and on")
        }
        print("Apple Notes lifecycle: \(failures == 0 ? "passed" : "failed")")
        if failures != 0 { exit(1) }
    }
}
