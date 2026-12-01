/*
 * Anchor
 * Derived from Atoll (DynamicIsland), itself derived from boring.notch.
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program. If not, see <https://www.gnu.org/licenses/>.
 */

import Foundation
import Defaults

#if canImport(AppKit)
import AppKit
#endif

enum AppleNotesSyncError: LocalizedError {
    case automationDenied
    case remoteContentRequiresProtection
    case scriptFailed(String)

    var errorDescription: String? {
        switch self {
        case .automationDenied:
            return String(localized: "Allow Anchor to control Notes in System Settings → Privacy & Security → Automation.")
        case .remoteContentRequiresProtection:
            return String(localized: "Changes to linked notes are saved in Anchor but cannot yet be sent to Apple Notes without risking formatting or attachments.")
        case .scriptFailed(let message):
            return message
        }
    }
}

struct RemoteAppleNote: Sendable {
    let id: String
    let title: String
    let content: String
    let creationDate: Date
    let modificationDate: Date
    let atollId: UUID?
}

struct AppleNotesSyncResult {
    let notes: [NoteItem]
    let session: UUID
}

@MainActor
final class AppleNotesSyncManager: ObservableObject {
    static let shared = AppleNotesSyncManager()

    @Published private(set) var isSyncing = false
    @Published private(set) var lastError: String?

    /// The folder these notes live in inside Notes.app.
    ///
    /// Deliberately still "Atoll" after the rename: it names a real folder in
    /// the user's Apple Notes, and changing it would create a second folder and
    /// orphan everything already synced. `atollTagPattern` below is the same —
    /// that marker is embedded in the body of the user's actual notes and is
    /// how a note is matched back to its record.
    static let syncFolderName = "Atoll"
    private static let fieldSeparator = "\u{241F}"
    private static let recordSeparator = "\u{241E}"
    private static let atollTagPattern = #"<!--atoll:id=([0-9A-Fa-f-]{36})-->"#

    private var syncTask: Task<Void, Never>?
    nonisolated private static let gate = AppleNotesSyncGate()
    private var notesObserver: (any Defaults.Observation)?
    private var syncObserver: (any Defaults.Observation)?

    private init() {
        let gate = Self.gate
        notesObserver = Defaults.observe(.enableNotes, options: []) { _ in gate.invalidate() }
        syncObserver = Defaults.observe(.enableAppleNotesSync, options: []) { _ in gate.invalidate() }
    }

    nonisolated static var permitsNewWork: Bool {
        AppleNotesSyncPolicy.permitsNewWork(notesEnabled: Defaults[.enableNotes],
                                            syncEnabled: Defaults[.enableAppleNotesSync])
    }

    nonisolated static func reserveTermination() -> UUID? { gate.reserveTermination() }

    nonisolated static func cancelTermination(_ reservation: UUID) { gate.cancelTermination(reservation) }

    func captureSession() -> UUID? {
        guard Self.permitsNewWork else { return nil }
        let ticket = Self.gate.capture()
        return acceptsSession(ticket) ? ticket : nil
    }

    func acceptsSession(_ ticket: UUID) -> Bool {
        Self.permitsNewWork && Self.gate.accepts(ticket)
    }

    private func checkSyncAllowed(_ ticket: UUID) throws {
        try Task.checkCancellation()
        guard acceptsSession(ticket) else { throw CancellationError() }
    }

    /// A successful remote creation must remain linked even if disablement or
    /// a later failure stops the rest of this sync.
    private func rememberRemoteID(_ id: String, for original: NoteItem) {
        var notes = Defaults[.savedNotes]
        guard let index = notes.firstIndex(where: { $0.id == original.id }),
              notes[index].appleNotesId == nil else { return }
        notes[index].appleNotesId = id
        if notes[index].title != original.title || notes[index].content != original.content {
            notes[index].pendingAppleNotesEdit = true
        }
        Defaults[.savedNotes] = notes
    }

    private func isCurrentLocalNote(_ note: NoteItem) -> Bool {
        Defaults[.savedNotes].first(where: { $0.id == note.id }) == note
    }

    func requestSync(localNotes: [NoteItem]) {
        guard let ticket = captureSession() else { return }
        syncTask?.cancel()
        syncTask = Task { [weak self] in
            guard let self else { return }
            _ = await self.sync(localNotes: localNotes, session: ticket)
        }
    }

    @discardableResult
    func sync(localNotes: [NoteItem], session: UUID? = nil) async -> AppleNotesSyncResult? {
        guard let ticket = session ?? captureSession(), acceptsSession(ticket), !isSyncing else { return nil }
        isSyncing = true
        lastError = nil
        defer { isSyncing = false }

        do {
            let remoteNotes = try await fetchRemoteNotes(ticket: ticket)
            try checkSyncAllowed(ticket)
            var merged = try await merge(localNotes: localNotes, remoteNotes: remoteNotes, ticket: ticket)
            merged = try await pushUnlinkedLocalNotes(merged, ticket: ticket)
            try checkSyncAllowed(ticket)
            Defaults[.appleNotesLastSyncDate] = Date()
            return AppleNotesSyncResult(notes: merged, session: ticket)
        } catch is CancellationError {
            return nil
        } catch {
            if acceptsSession(ticket) { lastError = error.localizedDescription }
            return nil
        }
    }

    func pushNote(_ note: NoteItem, session: UUID? = nil) async -> NoteItem? {
        guard let ticket = session ?? captureSession(), acceptsSession(ticket), isCurrentLocalNote(note) else { return nil }
        do {
            if let appleNotesId = note.appleNotesId {
                try await updateRemoteNote(id: appleNotesId, note: note)
                return note
            } else {
                let newId = try await createRemoteNote(note, ticket: ticket)
                var updated = note
                updated.appleNotesId = newId
                return updated
            }
        } catch is CancellationError {
            return nil
        } catch {
            if acceptsSession(ticket) { lastError = error.localizedDescription }
            return nil
        }
    }

    /// Record a local-only removal before the caller drops its linked record.
    func handleLocalRemoval(of notes: [NoteItem]) {
        let remoteIDs = Set(notes.compactMap(\.appleNotesId))
        guard !remoteIDs.isEmpty else { return }
        guard let session = captureSession() else {
            if !Self.permitsNewWork {
                Defaults[.locallyRemovedAppleNoteIDs].formUnion(remoteIDs)
            }
            return
        }

        for remoteID in remoteIDs {
            Task {
                await deleteRemoteNote(appleNotesId: remoteID, session: session)
            }
        }
    }

    func deleteRemoteNote(appleNotesId: String, session: UUID? = nil) async {
        guard let ticket = session ?? captureSession(), acceptsSession(ticket) else { return }

        do {
            try await deleteRemoteNote(id: appleNotesId, ticket: ticket)
        } catch is CancellationError {
            return
        } catch {
            if acceptsSession(ticket) { lastError = error.localizedDescription }
        }
    }

    // MARK: - Merge

    private func merge(localNotes: [NoteItem], remoteNotes: [RemoteAppleNote], ticket: UUID) async throws -> [NoteItem] {
        var notes = localNotes
        let remoteById = Dictionary(uniqueKeysWithValues: remoteNotes.map { ($0.id, $0) })
        var linkedRemoteIds = Set<String>()

        for index in notes.indices {
            try checkSyncAllowed(ticket)
            if notes[index].appleNotesId != nil, notes[index].pendingAppleNotesEdit {
                throw AppleNotesSyncError.remoteContentRequiresProtection
            }
            guard let appleNotesId = notes[index].appleNotesId,
                  let remote = remoteById[appleNotesId] else { continue }

            linkedRemoteIds.insert(appleNotesId)

            if remote.modificationDate > notes[index].modificationDate {
                applyRemote(remote, to: &notes[index])
            } else if notes[index].modificationDate > remote.modificationDate,
                      isCurrentLocalNote(notes[index]) {
                try await updateRemoteNote(id: appleNotesId, note: notes[index])
            }
        }

        let locallyRemovedIDs = Defaults[.locallyRemovedAppleNoteIDs]
        for remote in remoteNotes where !linkedRemoteIds.contains(remote.id) && !locallyRemovedIDs.contains(remote.id) {
            try checkSyncAllowed(ticket)
            if let atollId = remote.atollId,
               let index = notes.firstIndex(where: { $0.id == atollId }) {
                linkedRemoteIds.insert(remote.id)
                notes[index].appleNotesId = remote.id
                if remote.modificationDate > notes[index].modificationDate {
                    applyRemote(remote, to: &notes[index])
                }
                continue
            }

            let imported = NoteItem(
                title: sanitizedTitle(remote.title),
                content: remote.content,
                creationDate: remote.creationDate,
                modificationDate: remote.modificationDate,
                colorIndex: 0,
                appleNotesId: remote.id
            )
            notes.append(imported)
            linkedRemoteIds.insert(remote.id)
        }

        notes.removeAll { note in
            guard let appleNotesId = note.appleNotesId else { return false }
            return !linkedRemoteIds.contains(appleNotesId) && remoteById[appleNotesId] == nil
        }

        return notes.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned && !rhs.isPinned }
            return lhs.modificationDate > rhs.modificationDate
        }
    }

    private func pushUnlinkedLocalNotes(_ notes: [NoteItem], ticket: UUID) async throws -> [NoteItem] {
        var updated = notes
        for index in updated.indices where updated[index].appleNotesId == nil {
            try checkSyncAllowed(ticket)
            guard isCurrentLocalNote(updated[index]) else { continue }
            let newId = try await createRemoteNote(updated[index], ticket: ticket)
            updated[index].appleNotesId = newId
        }
        return updated
    }

    private func applyRemote(_ remote: RemoteAppleNote, to note: inout NoteItem) {
        note.title = sanitizedTitle(remote.title)
        note.content = remote.content
        note.creationDate = remote.creationDate
        note.modificationDate = remote.modificationDate
        note.appleNotesId = remote.id
    }

    private func sanitizedTitle(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? String(localized: "Untitled Note") : trimmed
    }

    // MARK: - AppleScript bridge

    private func fetchRemoteNotes(ticket: UUID) async throws -> [RemoteAppleNote] {
        let script = """
        set fieldSep to "\(Self.fieldSeparator)"
        set recordSep to "\(Self.recordSeparator)"
        tell application "Notes"
            set epoch to (current date)
            set hours of epoch to 0
            set minutes of epoch to 0
            set seconds of epoch to 0
            set year of epoch to 1970
            set month of epoch to January
            set day of epoch to 1
            set chunks to {}
            repeat with n in notes of default account
                if password protected of n is false then
                    set notePlain to plaintext of n
                    set notePlain to my sanitizeField(notePlain, fieldSep, recordSep)
                    set atollId to my extractAtollId(body of n)
                    set chunk to (id of n) & fieldSep & (name of n) & fieldSep & ((creation date of n) - epoch as string) & fieldSep & ((modification date of n) - epoch as string) & fieldSep & notePlain & fieldSep & atollId
                    set end of chunks to chunk
                end if
            end repeat
            set AppleScript's text item delimiters to recordSep
            return chunks as text
        end tell

        on sanitizeField(txt, fieldSep, recordSep)
            set AppleScript's text item delimiters to fieldSep
            set parts to text items of txt
            set AppleScript's text item delimiters to " "
            set txt to parts as text
            set AppleScript's text item delimiters to recordSep
            set parts to text items of txt
            set AppleScript's text item delimiters to " "
            return parts as text
        end sanitizeField

        on extractAtollId(noteBody)
            if noteBody does not contain "atoll:id=" then return ""
            set AppleScript's text item delimiters to "atoll:id="
            set tail to item 2 of (text items of noteBody)
            set AppleScript's text item delimiters to "-->"
            return item 1 of (text items of tail)
        end extractAtollId
        """

        return try await executeScript(script, ticket: ticket) {
            try checkSyncAllowed(ticket)
            return try parseRemoteNotes(scriptString($0))
        }
    }

    private func parseRemoteNotes(_ payload: String) -> [RemoteAppleNote] {
        guard !payload.isEmpty else { return [] }

        return payload
            .split(separator: Character(Self.recordSeparator), omittingEmptySubsequences: true)
            .compactMap { record in
                let fields = record.split(separator: Character(Self.fieldSeparator), maxSplits: 5, omittingEmptySubsequences: false)
                guard fields.count >= 5 else { return nil }

                let id = String(fields[0])
                let title = String(fields[1])
                guard let created = parseAppleScriptSeconds(String(fields[2])),
                      let modified = parseAppleScriptSeconds(String(fields[3])) else { return nil }

                let content = String(fields[4])
                let atollId = fields.count > 5
                    ? UUID(uuidString: String(fields[5]))
                    : extractAtollId(from: content)

                return RemoteAppleNote(
                    id: id,
                    title: title,
                    content: content,
                    creationDate: created,
                    modificationDate: modified,
                    atollId: atollId
                )
            }
    }

    private func parseAppleScriptSeconds(_ raw: String) -> Date? {
        let normalized = raw
            .replacingOccurrences(of: ",", with: ".")
            .replacingOccurrences(of: "E+", with: "e")
        guard let seconds = Double(normalized) else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    private func extractAtollId(from content: String) -> UUID? {
        guard let regex = try? NSRegularExpression(pattern: Self.atollTagPattern) else { return nil }
        let range = NSRange(content.startIndex..<content.endIndex, in: content)
        guard let match = regex.firstMatch(in: content, range: range),
              let idRange = Range(match.range(at: 1), in: content) else { return nil }
        return UUID(uuidString: String(content[idRange]))
    }

    private func createRemoteNote(_ note: NoteItem, ticket: UUID) async throws -> String {
        try await ensureSyncFolderExists(ticket: ticket)
        try checkSyncAllowed(ticket)
        guard isCurrentLocalNote(note) else { throw CancellationError() }

        let title = appleScriptEscape(sanitizedTitle(note.title))
        let body = appleScriptEscape(htmlBody(for: note))

        let script = """
        tell application "Notes"
            set newNote to make new note at folder "\(Self.syncFolderName)" of default account with properties {name:"\(title)", body:"\(body)"}
            return id of newNote
        end tell
        """

        return try await executeScript(script, ticket: ticket, writes: true) {
            let remoteID = try scriptString($0)
            rememberRemoteID(remoteID, for: note)
            return remoteID
        }
    }

    private func updateRemoteNote(id: String, note: NoteItem) async throws {
        // Anchor imports plaintext only. Replacing an existing Apple Notes
        // body would discard formatting, attachments, and other content that
        // is not represented in NoteItem, even for notes originally made here.
        // Keep local edits and report the limitation until a lossless bridge or
        // an explicit, per-note conversion workflow is available.
        throw AppleNotesSyncError.remoteContentRequiresProtection
    }

    private func deleteRemoteNote(id: String, ticket: UUID) async throws {
        let escapedId = appleScriptEscape(id)
        let script = """
        tell application "Notes"
            set matches to every note whose id is "\(escapedId)"
            if (count of matches) > 0 then
                delete item 1 of matches
            end if
        end tell
        """
        try await executeScript(script, ticket: ticket, writes: true) { _ in }
    }

    private func ensureSyncFolderExists(ticket: UUID) async throws {
        let script = """
        tell application "Notes"
            try
                set _folder to folder "\(Self.syncFolderName)" of default account
            on error
                make new folder at default account with properties {name:"\(Self.syncFolderName)"}
            end try
        end tell
        """
        try await executeScript(script, ticket: ticket, writes: true) { _ in }
    }

    private func htmlBody(for note: NoteItem) -> String {
        let escaped = note.content
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")

        let html = escaped
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line in
                if line.isEmpty { return "<div><br></div>" }
                return "<div>\(line)</div>"
            }
            .joined()

        return html + "<!--atoll:id=\(note.id.uuidString)-->"
    }

    private func appleScriptEscape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r\n", with: "\\n")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\n")
    }

    private func scriptString(_ descriptor: NSAppleEventDescriptor) throws -> String {
        guard let value = descriptor.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            throw AppleNotesSyncError.scriptFailed(String(localized: "Notes returned an empty response."))
        }
        return value
    }

    private func executeScript<Result>(_ script: String, ticket: UUID, writes: Bool = false,
                                      result: (NSAppleEventDescriptor) throws -> Result) async throws -> Result {
        try checkSyncAllowed(ticket)
        let write = writes ? UUID() : nil
        let gate = Self.gate
        // Keep an admitted write protected through its main-actor result,
        // including saving the remote link after a successful creation.
        defer { if let write { gate.endWrite(write) } }
        let response: NSAppleEventDescriptor?
        do {
            response = try await AppleScriptHelper.execute(script, whileAllowed: {
                guard Self.permitsNewWork else { return false }
                if let write { return gate.beginWrite(write, for: ticket) }
                return gate.accepts(ticket)
            })
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let error = error as NSError
            if error.domain == "AppleScriptError", (error.userInfo["NSAppleScriptErrorNumber"] as? Int) == -1743 {
                throw AppleNotesSyncError.automationDenied
            }
            let message = (error.userInfo["NSAppleScriptErrorMessage"] as? String) ?? error.localizedDescription
            throw AppleNotesSyncError.scriptFailed(message)
        }
        guard let response else {
            throw AppleNotesSyncError.scriptFailed(String(localized: "Notes script returned no result."))
        }
        return try result(response)
    }
}
