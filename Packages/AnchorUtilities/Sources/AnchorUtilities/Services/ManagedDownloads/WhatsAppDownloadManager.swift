// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Foundation

/// A scan checks this between filesystem operations; cancelling never touches files.
final class WhatsAppScanCancellation {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock(); defer { lock.unlock() }
        cancelled = true
    }

    func compactMap<Input, Output>(_ items: [Input], transform: (Input) -> Output?) -> [Output]? {
        var result: [Output] = []
        for item in items {
            guard !isCancelled else { return nil }
            if let value = transform(item) { result.append(value) }
        }
        return isCancelled ? nil : result
    }
}

/// Scans only the top level of Downloads, surfaces files that macOS itself
/// attributes to WhatsApp, and moves reviewed/eligible items to the Trash.
/// It never reads file contents or reaches into WhatsApp's container.
final class WhatsAppDownloadManager: ObservableObject {
    private(set) static weak var existing: WhatsAppDownloadManager?
    static let shared: WhatsAppDownloadManager = {
        let manager = WhatsAppDownloadManager()
        existing = manager
        return manager
    }()

    enum Phase: Equatable {
        case idle, scanning, results, cleaning
        case done(moved: Int, bytes: Int64, failed: Int)
        case failed
    }

    enum AccessStatus: Equatable {
        case unknown, available, denied
    }

    struct Candidate: Identifiable, Equatable {
        let id: String
        let url: URL
        let size: Int64
        let downloadedAt: Date
        let modifiedAt: Date
        let category: WhatsAppDownloadCategory
        let managedRoot: URL
        let allowsDescendants: Bool
        /// Filed away by the organizer: manual review still lists it, the
        /// automation never touches it.
        let organized: Bool
        let eligibleForRules: Bool
        let eligibleForAutomaticCleanup: Bool
        var excluded: Bool
        var include: Bool

        var name: String { url.lastPathComponent }
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var accessStatus: AccessStatus = .unknown
    @Published var candidates: [Candidate] = []
    private(set) var reviewVisible = false

    private let queue = DispatchQueue(label: "com.vorssaint.whatsapp-downloads",
                                      qos: .userInitiated)
    private let preferences: UserDefaults
    private var operationToken = UUID()
    private var scanCancellation: WhatsAppScanCancellation?

    init(preferences: UserDefaults = UtilityPreferences.standard) {
        self.preferences = preferences
    }

    var selectedCount: Int { candidates.filter(\.include).count }
    var selectedBytes: Int64 { candidates.filter(\.include).reduce(0) { $0 + $1.size } }
    var eligibleCount: Int { candidates.filter { $0.eligibleForRules && !$0.excluded }.count }
    var automaticEligibleCount: Int {
        candidates.filter { $0.eligibleForAutomaticCleanup && !$0.excluded }.count
    }
    var totalBytes: Int64 { candidates.reduce(0) { $0 + $1.size } }

    var downloadsURL: URL? {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
    }

    func reset() {
        // A cleanup may already be moving files. Keep its token and state
        // until the result is recorded rather than losing the completion.
        guard phase != .cleaning else { return }
        scanCancellation?.cancel()
        scanCancellation = nil
        operationToken = UUID()
        candidates = []
        phase = .idle
    }

    func setReviewVisible(_ visible: Bool) {
        reviewVisible = visible
    }

    /// Cancelling a scan invalidates its result and stops classification at
    /// the next filesystem boundary; it does not interrupt a syscall in flight.
    @discardableResult
    func performScan<Result>(work: @escaping (WhatsAppScanCancellation) -> Result?,
                             finish: @escaping (Result) -> Void) -> Bool {
        guard phase != .scanning, phase != .cleaning else { return false }
        let token = UUID()
        let cancellation = WhatsAppScanCancellation()
        operationToken = token
        scanCancellation = cancellation
        phase = .scanning
        queue.async { [weak self] in
            guard !cancellation.isCancelled, let result = work(cancellation),
                  !cancellation.isCancelled else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.operationToken == token, !cancellation.isCancelled else { return }
                self.scanCancellation = nil
                finish(result)
                if self.operationToken == token, self.phase == .scanning { self.phase = .idle }
            }
        }
        return true
    }

    func scan() {
        guard phase != .scanning, phase != .cleaning else { return }
        guard let root = downloadsURL else {
            accessStatus = .denied
            phase = .failed
            return
        }
        candidates = []
        let settings = Self.settingsSnapshot()
        let excluded = Set(UtilityPreferences.standard.stringArray(
            forKey: DefaultsKey.whatsAppDownloadsExclusions) ?? [])

        performScan(work: { cancellation -> Result<[Candidate], Error>? in
            do {
                guard !cancellation.isCancelled else { return nil }
                let sourceURLs = try FileManager.default.contentsOfDirectory(
                    at: root,
                    includingPropertiesForKeys: Array(Self.resourceKeys),
                    options: [.skipsSubdirectoryDescendants, .skipsHiddenFiles])
                guard !cancellation.isCancelled else { return nil }
                var locations = sourceURLs.map { ($0, root, false, false) }
                for path in WhatsAppDownloadOrganizer.managedDestinationPaths() {
                    guard !cancellation.isCancelled else { return nil }
                    let url = URL(fileURLWithPath: path).standardizedFileURL
                    if !WhatsAppDownloadSupport.isDirectChild(url, of: root) {
                        // Organized files stay reviewable by hand but are
                        // never trashed automatically.
                        locations.append((url, url.deletingLastPathComponent(), false, true))
                    }
                }
                let now = Date()
                guard let found = cancellation.compactMap(locations, transform: { item in
                    let (url, managedRoot, recursive, organized) = item
                    return Self.candidate(at: url, root: managedRoot,
                                          allowsDescendants: recursive, organized: organized,
                                          settings: settings, excluded: excluded, now: now)
                }) else { return nil }
                guard !cancellation.isCancelled else { return nil }
                let sorted = found.sorted {
                    if $0.downloadedAt != $1.downloadedAt { return $0.downloadedAt > $1.downloadedAt }
                    return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                }
                return .success(sorted)
            } catch {
                return cancellation.isCancelled ? nil : .failure(error)
            }
        }, finish: { [weak self] result in
            guard let self else { return }
            switch result {
            case let .success(found):
                UtilityPreferences.standard.set(true,
                                          forKey: DefaultsKey.whatsAppDownloadsAccessConfirmed)
                self.accessStatus = .available
                self.candidates = found
                self.phase = .results
            case .failure:
                UtilityPreferences.standard.set(false,
                                          forKey: DefaultsKey.whatsAppDownloadsAccessConfirmed)
                self.accessStatus = .denied
                self.candidates = []
                self.phase = .failed
            }
        })
    }

    func setInclude(_ include: Bool, for id: String) {
        guard let index = candidates.firstIndex(where: { $0.id == id }),
              !candidates[index].excluded else { return }
        candidates[index].include = include
    }

    func selectRules() {
        for index in candidates.indices {
            candidates[index].include = candidates[index].eligibleForRules
                && !candidates[index].excluded
        }
    }

    func selectAutomaticRules() {
        for index in candidates.indices {
            candidates[index].include = candidates[index].eligibleForAutomaticCleanup
                && !candidates[index].excluded
        }
    }

    func exclude(_ id: String) {
        guard let index = candidates.firstIndex(where: { $0.id == id }) else { return }
        var exclusions = Set(UtilityPreferences.standard.stringArray(
            forKey: DefaultsKey.whatsAppDownloadsExclusions) ?? [])
        exclusions.insert(id)
        UtilityPreferences.standard.set(Array(exclusions).sorted(),
                                  forKey: DefaultsKey.whatsAppDownloadsExclusions)
        candidates[index].excluded = true
        candidates[index].include = false
    }

    func removeExclusion(_ id: String) {
        guard let index = candidates.firstIndex(where: { $0.id == id }) else { return }
        var exclusions = Set(UtilityPreferences.standard.stringArray(
            forKey: DefaultsKey.whatsAppDownloadsExclusions) ?? [])
        exclusions.remove(id)
        UtilityPreferences.standard.set(Array(exclusions).sorted(),
                                  forKey: DefaultsKey.whatsAppDownloadsExclusions)
        candidates[index].excluded = false
        candidates[index].include = candidates[index].eligibleForRules
    }

    func reveal(_ id: String) {
        guard let candidate = candidates.first(where: { $0.id == id }) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([candidate.url])
    }

    /// Serializes one cleanup through its result-recording completion.
    @discardableResult
    func performCleanup<Result>(work: @escaping () -> Result,
                                finish: @escaping (Result) -> Void) -> Bool {
        guard phase != .cleaning, phase != .scanning,
              FeatureRuntime.shared.canStartProtectedOperation else { return false }
        let token = UUID()
        operationToken = token
        phase = .cleaning
        queue.async { [weak self] in
            let result = work()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.operationToken == token else { return }
                finish(result)
                if self.operationToken == token, self.phase == .cleaning { self.phase = .idle }
            }
        }
        return true
    }

    @discardableResult
    func cleanSelected(automatic: Bool) -> Bool {
        let defaults = UtilityPreferences.standard
        let chosen = candidates.filter(\.include)
        guard AppFeature.cleaner.isAvailable, WhatsAppDownloadSupport.isEnabled,
              defaults.bool(forKey: DefaultsKey.whatsAppDownloadsAccessConfirmed),
              !automatic || defaults.bool(forKey: DefaultsKey.whatsAppDownloadsAutomaticEnabled),
              !WhatsAppDownloadOrganizer.shared.hasPendingPartialUndo,
              !WhatsAppDownloadOrganizer.shared.isBusy,
              !chosen.isEmpty, downloadsURL != nil,
              FeatureRuntime.shared.canStartProtectedOperation else { return false }
        let settings = Self.settingsSnapshot()

        return performCleanup(work: { () -> (Set<String>, Int64, Int) in
            var movedIDs = Set<String>()
            var movedBytes: Int64 = 0
            var failed = 0
            let fm = FileManager.default

            for original in chosen {
                guard let current = Self.candidate(at: original.url, root: original.managedRoot,
                                                   allowsDescendants: original.allowsDescendants,
                                                   organized: original.organized,
                                                   settings: settings,
                                                   excluded: [], now: Date()),
                      current.id == original.id else {
                    failed += 1
                    continue
                }
                if automatic && !current.eligibleForAutomaticCleanup { continue }
                do {
                    try fm.trashItem(at: current.url, resultingItemURL: nil)
                    movedIDs.insert(current.id)
                    movedBytes += current.size
                } catch {
                    failed += 1
                }
            }
            return (movedIDs, movedBytes, failed)
        }, finish: { [weak self] result in
            guard let self else { return }
            let (movedIDs, movedBytes, failed) = result
            self.candidates.removeAll { movedIDs.contains($0.id) }
            self.recordCleanup(moved: movedIDs.count, bytes: movedBytes,
                               failed: failed, automatic: automatic)
            self.phase = .done(moved: movedIDs.count, bytes: movedBytes, failed: failed)
        })
    }

    /// Records a successful scheduled pass that had nothing eligible. This is
    /// still useful proof that the automation is alive.
    @discardableResult
    func completeAutomaticWithoutCleaning() -> Bool {
        guard FeatureRuntime.shared.canStartProtectedOperation else { return false }
        recordCleanup(moved: 0, bytes: 0, failed: 0, automatic: true)
        phase = .done(moved: 0, bytes: 0, failed: 0)
        return true
    }

    func recordCleanup(moved: Int, bytes: Int64, failed: Int, automatic: Bool) {
        let defaults = preferences
        let finishedAt = Date().timeIntervalSince1970
        defaults.set(finishedAt, forKey: DefaultsKey.whatsAppDownloadsLastCleanup)
        defaults.set(moved, forKey: DefaultsKey.whatsAppDownloadsLastCleanupCount)
        defaults.set(bytes, forKey: DefaultsKey.whatsAppDownloadsLastCleanupBytes)
        defaults.set(failed, forKey: DefaultsKey.whatsAppDownloadsLastCleanupFailed)
        defaults.set(automatic, forKey: DefaultsKey.whatsAppDownloadsLastCleanupAutomatic)
        if automatic { defaults.set(finishedAt, forKey: DefaultsKey.whatsAppDownloadsLastAutoRun) }
    }

    private struct SettingsSnapshot {
        let retentionDays: Int
        let categories: Set<WhatsAppDownloadCategory>
        let includeExisting: Bool
        let automaticStartDate: Date?
    }

    private static func settingsSnapshot() -> SettingsSnapshot {
        let defaults = UtilityPreferences.standard
        let start = defaults.double(forKey: DefaultsKey.whatsAppDownloadsAutomaticStartDate)
        return SettingsSnapshot(
            retentionDays: WhatsAppDownloadSupport.sanitizedRetentionDays(
                defaults.integer(forKey: DefaultsKey.whatsAppDownloadsRetentionDays)),
            categories: WhatsAppDownloadSupport.decodedCategories(
                defaults.string(forKey: DefaultsKey.whatsAppDownloadsCategories)),
            includeExisting: defaults.bool(forKey: DefaultsKey.whatsAppDownloadsIncludeExisting),
            automaticStartDate: start > 0 ? Date(timeIntervalSince1970: start) : nil)
    }

    private static let resourceKeys: Set<URLResourceKey> = [
        .isRegularFileKey, .isSymbolicLinkKey, .isAliasFileKey, .isDirectoryKey,
        .isPackageKey, .isHiddenKey, .fileSizeKey, .contentTypeKey,
        .quarantinePropertiesKey, .addedToDirectoryDateKey, .creationDateKey,
        .contentModificationDateKey,
    ]

    private static func candidate(at url: URL,
                                  root: URL,
                                  allowsDescendants: Bool = false,
                                  organized: Bool = false,
                                  settings: SettingsSnapshot,
                                  excluded: Set<String>,
                                  now: Date) -> Candidate? {
        let standardizedURL = url.standardizedFileURL
        let standardizedRoot = root.standardizedFileURL
        let isInManagedLocation = allowsDescendants
            ? WhatsAppDownloadSupport.isDescendant(standardizedURL, of: standardizedRoot)
            : WhatsAppDownloadSupport.isDirectChild(standardizedURL, of: standardizedRoot)
        guard isInManagedLocation,
              !WhatsAppDownloadSupport.isIncompleteFile(extension: standardizedURL.pathExtension),
              let values = try? standardizedURL.resourceValues(forKeys: resourceKeys),
              values.isRegularFile == true,
              values.isDirectory != true,
              values.isPackage != true,
              values.isSymbolicLink != true,
              values.isAliasFile != true,
              values.isHidden != true,
              let quarantine = values.quarantineProperties,
              WhatsAppDownloadSupport.isWhatsAppAgent(
                quarantine["LSQuarantineAgentName"] as? String),
              let downloadedAt = (quarantine["LSQuarantineTimeStamp"] as? Date)
                ?? values.addedToDirectoryDate ?? values.creationDate,
              let fingerprint = fingerprint(for: standardizedURL)
        else { return nil }

        let modifiedAt = values.contentModificationDate ?? downloadedAt
        let category = WhatsAppDownloadSupport.category(
            contentTypeIdentifier: values.contentType?.identifier,
            extension: standardizedURL.pathExtension)
        let rules = WhatsAppDownloadSupport.isEligibleForRules(
            category: category, downloadedAt: downloadedAt, modifiedAt: modifiedAt,
            now: now, retentionDays: settings.retentionDays,
            enabledCategories: settings.categories)
        let automatic = !organized && WhatsAppDownloadSupport.isEligibleForAutomaticCleanup(
            category: category, downloadedAt: downloadedAt, modifiedAt: modifiedAt,
            now: now, retentionDays: settings.retentionDays,
            enabledCategories: settings.categories,
            includeExisting: settings.includeExisting,
            automaticStartDate: settings.automaticStartDate)
        let isExcluded = excluded.contains(fingerprint)
        return Candidate(id: fingerprint, url: standardizedURL,
                         size: Int64(values.fileSize ?? 0),
                         downloadedAt: downloadedAt, modifiedAt: modifiedAt,
                         category: category, managedRoot: standardizedRoot,
                         allowsDescendants: allowsDescendants, organized: organized,
                         eligibleForRules: rules,
                         eligibleForAutomaticCleanup: automatic,
                         excluded: isExcluded, include: rules && !isExcluded)
    }

    private static func fingerprint(for url: URL) -> String? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let device = (attributes[.systemNumber] as? NSNumber)?.uint64Value,
              let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value else { return nil }
        return "\(device):\(inode)"
    }
}
