/*
 * Anchor
 * Derived from Atoll (DynamicIsland), itself derived from boring.notch.
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * Originally from boring.notch project
 * Modified and adapted for Atoll (DynamicIsland)
 * See NOTICE for details.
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

import AppKit
import Combine
import Defaults
import Foundation
import SwiftUI

// MARK: - Lyric Data Structures
struct LyricLine: Identifiable, Codable {
    /// `var` so it decodes — see the note on `ClipboardItem.id`. A `let` with
    /// an initial value is encoded and then thrown away on decode.
    var id = UUID()
    let timestamp: TimeInterval
    let text: String

    init(timestamp: TimeInterval, text: String) {
        self.timestamp = timestamp
        self.text = text
    }
}

private struct LyricsLookupKey: Hashable {
    let title: String
    let artist: String
    let album: String

    var isValid: Bool {
        !title.isEmpty && !artist.isEmpty
    }
}

let defaultImage: NSImage = .init(
    systemSymbolName: "music.note",
    accessibilityDescription: "No album art"
)!

private struct ITunesExplicitnessSearchResponse: Decodable {
    let results: [ITunesExplicitnessTrack]
}

private struct ITunesExplicitnessTrack: Decodable {
    let trackName: String?
    let artistName: String?
    let collectionName: String?
    let trackExplicitness: String?
}

private actor MusicExplicitnessResolver {
    struct LookupKey: Hashable, Sendable {
        let title: String
        let artist: String
        let album: String

        init(title: String, artist: String, album: String) {
            self.title = MusicExplicitnessResolver.normalize(title)
            self.artist = MusicExplicitnessResolver.normalize(artist)
            self.album = MusicExplicitnessResolver.normalize(album)
        }

        var canResolve: Bool {
            !title.isEmpty && !artist.isEmpty
        }
    }

    static let shared = MusicExplicitnessResolver()

    private let session = URLSession(configuration: .ephemeral)
    private static let cacheLimit = 300
    private var cache: [LookupKey: Bool] = [:]
    private var cacheOrder: [LookupKey] = []
    private var inFlightTasks: [LookupKey: Task<Bool, Never>] = [:]

    private func store(_ value: Bool, for key: LookupKey) {
        if cache[key] == nil {
            cacheOrder.append(key)
            while cacheOrder.count > Self.cacheLimit {
                let evicted = cacheOrder.removeFirst()
                cache.removeValue(forKey: evicted)
            }
        }
        cache[key] = value
    }

    func resolve(title: String, artist: String, album: String) async -> Bool {
        let key = LookupKey(title: title, artist: artist, album: album)
        guard key.canResolve else { return false }

        if let cached = cache[key] {
            return cached
        }

        if let inFlightTask = inFlightTasks[key] {
            return await inFlightTask.value
        }

        let task = Task<Bool, Never> { [session] in
            await Self.fetchExplicitness(for: key, using: session)
        }

        inFlightTasks[key] = task
        let result = await task.value
        store(result, for: key)
        inFlightTasks[key] = nil
        return result
    }

    private static func fetchExplicitness(for key: LookupKey, using session: URLSession) async -> Bool {
        let query = "\(key.title) \(key.artist)"
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(
                string: "https://itunes.apple.com/search?term=\(encoded)&media=music&entity=song&limit=15")
        else {
            return false
        }

        do {
            let (data, _) = try await session.data(from: url)
            let response = try JSONDecoder().decode(ITunesExplicitnessSearchResponse.self, from: data)

            let bestMatch = response.results
                .map { track in (track, matchScore(for: track, key: key)) }
                .max { lhs, rhs in lhs.1 < rhs.1 }

            guard let bestMatch,
                  bestMatch.1 >= 8
            else {
                return false
            }

            return bestMatch.0.trackExplicitness?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                == "explicit"
        } catch {
            return false
        }
    }

    private static func matchScore(for track: ITunesExplicitnessTrack, key: LookupKey) -> Int {
        let trackTitle = canonicalTitle(track.trackName ?? "")
        guard !trackTitle.isEmpty else { return Int.min }

        let keyTitle = canonicalTitle(key.title)
        let trackArtist = normalize(track.artistName ?? "")
        let trackAlbum = normalize(track.collectionName ?? "")

        var score = 0

        if trackTitle == keyTitle {
            score += 6
        } else if trackTitle.contains(keyTitle) || keyTitle.contains(trackTitle) {
            score += 4
        } else {
            return Int.min
        }

        if !key.artist.isEmpty {
            if trackArtist == key.artist {
                score += 4
            } else if trackArtist.contains(key.artist) || key.artist.contains(trackArtist) {
                score += 2
            }
        }

        if !key.album.isEmpty {
            if trackAlbum == key.album {
                score += 2
            } else if !trackAlbum.isEmpty && (trackAlbum.contains(key.album) || key.album.contains(trackAlbum)) {
                score += 1
            }
        }

        return score
    }

    private static func canonicalTitle(_ value: String) -> String {
        var title = value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        title = title.replacingOccurrences(
            of: #"\([^)]*\)|\[[^\]]*\]"#,
            with: " ",
            options: .regularExpression
        )
        title = title.replacingOccurrences(
            of: #"\s-\s(?:\d{4}\s)?(?:remaster(?:ed)?|live|edit|mix|version|mono|stereo).*$"#,
            with: " ",
            options: .regularExpression
        )
        return normalize(title)
    }

    private static func normalize(_ value: String) -> String {
        let folded = value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        let stripped = folded.replacingOccurrences(
            of: #"[^a-z0-9]+"#,
            with: " ",
            options: .regularExpression
        )
        return stripped
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private actor SpotifyExplicitnessResolver {
    struct LookupKey: Hashable, Sendable {
        let trackID: String

        init?(contentIdentifier: String?, contentURL: String?) {
            guard let trackID = SpotifyExplicitnessResolver.extractTrackID(from: contentIdentifier)
                ?? SpotifyExplicitnessResolver.extractTrackID(from: contentURL)
            else {
                return nil
            }

            self.trackID = trackID
        }
    }

    static let shared = SpotifyExplicitnessResolver()

    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0",
            "Accept-Language": "en-US,en;q=0.9"
        ]
        return URLSession(configuration: configuration)
    }()

    private static let cacheLimit = 300
    private var cache: [LookupKey: Bool] = [:]
    private var cacheOrder: [LookupKey] = []
    private var inFlightTasks: [LookupKey: Task<Bool?, Never>] = [:]

    private func store(_ value: Bool, for key: LookupKey) {
        if cache[key] == nil {
            cacheOrder.append(key)
            while cacheOrder.count > Self.cacheLimit {
                let evicted = cacheOrder.removeFirst()
                cache.removeValue(forKey: evicted)
            }
        }
        cache[key] = value
    }

    func resolve(key: LookupKey) async -> Bool? {
        if let cached = cache[key] {
            return cached
        }

        if let inFlightTask = inFlightTasks[key] {
            return await inFlightTask.value
        }

        let task = Task<Bool?, Never> { [session] in
            await Self.fetchExplicitness(for: key, using: session)
        }

        inFlightTasks[key] = task
        let result = await task.value
        if let result {
            store(result, for: key)
        }
        inFlightTasks[key] = nil
        return result
    }

    private static func fetchExplicitness(for key: LookupKey, using session: URLSession) async -> Bool? {
        guard let url = URL(string: "https://open.spotify.com/embed/track/\(key.trackID)") else {
            return nil
        }

        do {
            let (data, response) = try await session.data(from: url)
            guard let httpResponse = response as? HTTPURLResponse,
                  (200...299).contains(httpResponse.statusCode),
                  let html = String(data: data, encoding: .utf8)
            else {
                return nil
            }

            if let isExplicit = parseIsExplicitDirectly(from: html) {
                return isExplicit
            }

            if let nextDataJSON = extractNextDataJSON(from: html),
               let isExplicit = parseIsExplicit(from: nextDataJSON) {
                return isExplicit
            }

            return nil
        } catch {
            return nil
        }
    }

    private static func extractNextDataJSON(from html: String) -> String? {
        let pattern = #"<script[^>]*id="__NEXT_DATA__"[^>]*>(.*?)</script>"#
        guard let regex = try? NSRegularExpression(
            pattern: pattern,
            options: [.dotMatchesLineSeparators, .caseInsensitive]
        ) else {
            return nil
        }

        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        guard let match = regex.firstMatch(in: html, options: [], range: range),
              match.numberOfRanges > 1,
              let jsonRange = Range(match.range(at: 1), in: html)
        else {
            return nil
        }

        return String(html[jsonRange])
    }

    private static func parseIsExplicitDirectly(from html: String) -> Bool? {
        if let value = captureFirstMatch(
            in: html,
            pattern: #""isExplicit"\s*:\s*(true|false)"#
        ) {
            return value == "true"
        }

        if let label = captureFirstMatch(
            in: html,
            pattern: #""label"\s*:\s*"([A-Z_]+)""#
        ) {
            switch label {
            case "EXPLICIT":
                return true
            case "NON_EXPLICIT":
                return false
            default:
                break
            }
        }

        return nil
    }

    private static func captureFirstMatch(in source: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }

        let range = NSRange(source.startIndex..<source.endIndex, in: source)
        guard let match = regex.firstMatch(in: source, options: [], range: range),
              match.numberOfRanges > 1,
              let valueRange = Range(match.range(at: 1), in: source)
        else {
            return nil
        }

        return String(source[valueRange]).lowercased()
    }

    private static func parseIsExplicit(from nextDataJSON: String) -> Bool? {
        guard let data = nextDataJSON.data(using: .utf8),
              let rootObject = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let props = rootObject["props"] as? [String: Any],
              let pageProps = props["pageProps"] as? [String: Any],
              let state = pageProps["state"] as? [String: Any],
              let dataObject = state["data"] as? [String: Any],
              let entity = dataObject["entity"] as? [String: Any]
        else {
            return nil
        }

        if let isExplicit = entity["isExplicit"] as? Bool {
            return isExplicit
        }

        if let contentRating = entity["contentRating"] as? [String: Any],
           let label = contentRating["label"] as? String {
            return label.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == "EXPLICIT"
        }

        return nil
    }

    private static func extractTrackID(from rawValue: String?) -> String? {
        guard let rawValue else { return nil }

        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.hasPrefix("spotify:track:") {
            return validatedTrackID(String(trimmed.split(separator: ":").last ?? ""))
        }

        if let url = URL(string: trimmed) {
            let pathComponents = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
            if let trackIndex = pathComponents.firstIndex(of: "track"),
               trackIndex + 1 < pathComponents.count {
                return validatedTrackID(pathComponents[trackIndex + 1])
            }
        }

        return validatedTrackID(trimmed)
    }

    private static func validatedTrackID<S: StringProtocol>(_ candidate: S) -> String? {
        let value = String(candidate).trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.range(of: #"^[A-Za-z0-9]{22}$"#, options: .regularExpression) != nil else {
            return nil
        }

        return value
    }
}

class MusicManager: ObservableObject {
    enum ArtworkConsumer { case island, lockScreen }
    private enum ArtworkRequest: Equatable {
        case apple(title: String, artist: String, contentID: String?)
        case spotify(trackURI: String)
    }

    enum SkipDirection: Equatable {
        case backward
        case forward
    }

    struct SkipGesturePulse: Equatable {
        let token: Int
        let direction: SkipDirection
        let behavior: MusicSkipBehavior
    }

    static let skipGestureSeekInterval: TimeInterval = 10

    // MARK: - Properties
    static let shared = MusicManager()
    private var cancellables = Set<AnyCancellable>()
    private var controllerCancellables = Set<AnyCancellable>()
    private var artworkConsumers: [UUID: ArtworkConsumer] = [:]
    private var currentArtworkRequest: ArtworkRequest?
    private var requestedArtwork: ArtworkRequest?
    private var suppliedArtworkURL: URL?
    private var liveArtworkTask: Task<Void, Never>?
    private var liveArtworkGeneration = UUID()
    private var spotifyCanvasResolver = SpotifyCanvasResolver()
    private var debounceIdleTask: Task<Void, Never>?
    @MainActor private var pendingOptimisticPlayState: Bool?

    // Helper to check if macOS has removed support for NowPlayingController
    public private(set) var isNowPlayingDeprecated: Bool = false
    @MainActor private lazy var mediaChecker = MediaChecker()

    // Active controller
    private var activeController: (any MediaControllerProtocol)?
    private var playbackObservers = Set<AnyCancellable>()
    private var playbackStartup: Task<Void, Never>?
    private var playbackSession: UUID?

    // Pear Desktop auto-detection
    private static let pearDesktopBundleID = YouTubeMusicConfiguration.default.bundleIdentifier
    private var isPearDesktopAutoSwitched: Bool = false

    // Published properties for UI
    @Published var songTitle: String = ""
    @Published var artistName: String = ""
    @Published var albumArt: NSImage = defaultImage
    @Published var isPlaying = false
    @Published private(set) var showsPhysicalTrackNotice = false
    private var trackNotice = NotchTrackNotice()
    private var trackNoticeDismissal: Task<Void, Never>?
    @Published var album: String = ""
    @Published var isPlayerIdle: Bool = true
    @Published var isCurrentTrackExplicit: Bool = false

    /// Whether there is an active music session with real metadata.
    /// Returns `false` only when the metadata is still placeholder/fallback defaults
    /// (i.e. nothing has been played since app launch, or the controller returned
    /// unknown/not-playing placeholders). Paused music with real metadata is still
    /// considered an active session.
    private static let placeholderTitles: Set<String> = [
        "i'm handsome", "unknown", "not playing"
    ]
    private static let placeholderArtists: Set<String> = [
        "me", "unknown"
    ]

    var hasActiveSession: Bool {
        guard Defaults[.enablePlaybackMonitoring] else { return false }
        if isPlaying { return true }
        let trimmedTitle = songTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let trimmedArtist = artistName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hasRealTitle = !trimmedTitle.isEmpty && !Self.placeholderTitles.contains(trimmedTitle)
        let hasRealArtist = !trimmedArtist.isEmpty && !Self.placeholderArtists.contains(trimmedArtist)
        return hasRealTitle || hasRealArtist
    }

    @Published var animations: AnchorAnimations = .init()
    @Published var avgColor: NSColor = .white
    @Published var secondaryColor: NSColor = .gray
    @Published var bundleIdentifier: String? = nil
    @Published var songDuration: TimeInterval = 0
    @Published var elapsedTime: TimeInterval = 0
    @Published var timestampDate: Date = .init()
    @Published var playbackRate: Double = 1
    @Published var isShuffled: Bool = false
    @Published var repeatMode: RepeatMode = .off
    @Published var isLiveStream: Bool = false
    @ObservedObject var coordinator = AnchorViewCoordinator.shared
    @Published var usingAppIconForArtwork: Bool = false
    @Published private(set) var skipGesturePulse: SkipGesturePulse?

    // MARK: - Lyrics Properties
    @Published var currentLyrics: String = ""
    @Published var syncedLyrics: [LyricLine] = []
    @Published var showLyrics: Bool = false
    @Published var currentLyricIndex: Int = -1
    /// False when the loaded lyrics carry no timing — LRCLIB had only a plain
    /// version. Nothing can be "current" in that case, so the index stays at -1,
    /// the one-line surfaces show nothing rather than the whole song, and the
    /// lyrics tab presents a static sheet.
    @Published private(set) var lyricsAreSynced: Bool = false

    // Task used to periodically sync displayed lyric with playback position
    private var lyricSyncTask: Task<Void, Never>?
    private var lyricsFetchTask: Task<Void, Never>?
    private let lyricsLookupGate = LyricsLookupGate(enabled: Defaults[.enableLyrics])
    private var lyricsFetchKey: LyricsLookupKey?
    private var lyricsFetchTicket: LyricsLookupGate.Ticket?
    private var activeLyricsKey: LyricsLookupKey?
    private var lyricsCache: [LyricsLookupKey: [LyricLine]] = [:]
    // Bounded, insertion-order eviction so the cache cannot grow unboundedly.
    private static let lyricsCacheLimit = 80
    private var lyricsCacheOrder: [LyricsLookupKey] = []
    private var explicitLookupTask: Task<Void, Never>?
    private var explicitLookupKey: String?

    /// Inserts lyrics with insertion-order eviction to keep the cache bounded.
    private func storeLyricsInCache(_ lyrics: [LyricLine], for key: LyricsLookupKey) {
        if lyricsCache[key] == nil {
            lyricsCacheOrder.append(key)
            while lyricsCacheOrder.count > Self.lyricsCacheLimit {
                let evicted = lyricsCacheOrder.removeFirst()
                lyricsCache.removeValue(forKey: evicted)
            }
        }
        lyricsCache[key] = lyrics
    }

    private(set) var artworkData: Data? = nil

    @Published var videoArtworkURL: URL? = nil

    private var liveStreamUnknownDurationCount: Int = 0
    private var liveStreamEdgeObservationCount: Int = 0
    private var liveStreamCompletionObservationCount: Int = 0
    private var liveStreamCompletionReleaseCount: Int = 0

    // Store last values at the time artwork was changed
    private var lastArtworkTitle: String = ""
    private var lastArtworkArtist: String = ""
    private var lastArtworkAlbum: String = ""
    private var lastArtworkBundleIdentifier: String? = nil
    private var lastArtworkContentIdentifier: String? = nil
    private var lastArtworkContentURL: String? = nil

    @Published var flipAngle: Double = 0
    @Published var lastFlipDirection: SkipDirection = .forward
    private let flipAnimationDuration: TimeInterval = 0.45
    private var flipCooldownActive: Bool = false

    @Published var isTransitioning: Bool = false
    private var transitionWorkItem: DispatchWorkItem?
    private var skipGestureToken: Int = 0

    // MARK: - Initialization
    init() {
        // Listen for changes to the default controller preference
        NotificationCenter.default.publisher(for: Notification.Name.mediaControllerChanged)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.isPearDesktopAutoSwitched = false
                self?.setActiveControllerBasedOnPreference()
            }
            .store(in: &cancellables)

        let lyricsGate = lyricsLookupGate
        Defaults.publisher(.enableLyrics)
            .map { change in (enabled: change.newValue, epoch: lyricsGate.update(enabled: change.newValue)) }
            .receive(on: RunLoop.main)
            .sink { [weak self] change in
                self?.cancelInvalidLyricsLookup()
                guard lyricsGate.acceptsEpoch(change.epoch, currentlyEnabled: Defaults[.enableLyrics]) else { return }
                self?.handleLyricsPreferenceChange(isEnabled: change.enabled)
            }
            .store(in: &cancellables)

        Defaults.publisher(.colorExtractionMode)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.calculateAverageColor() }
            .store(in: &cancellables)

        for key in [Defaults.Key<Bool>.showLiveCanvasInDynamicIsland, .enableLockScreenMediaWidget,
                    .lockScreenMusicFullscreenArtworkEnabled, .lockScreenMusicFullscreenVideoArtwork] {
            Defaults.publisher(key, options: [])
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.refreshLiveArtwork() }
                .store(in: &cancellables)
        }
        NotificationCenter.default.publisher(for: .spotifyCanvasSessionDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.spotifyCanvasResolver = SpotifyCanvasResolver()
                if case .spotify = self.currentArtworkRequest {
                    self.cancelArtworkRequest()
                    self.refreshLiveArtwork()
                }
            }
            .store(in: &cancellables)

        Defaults.publisher(.enablePlaybackMonitoring, options: [])
            .receive(on: DispatchQueue.main)
            .sink { [weak self] change in
                guard let self else { return }
                if !change.newValue { self.stopPlaybackMonitoring() }
                self.startPlaybackMonitoringIfNeeded()
            }
            .store(in: &cancellables)

        Task { @MainActor [weak self] in self?.startPlaybackMonitoringIfNeeded() }
    }

    @MainActor
    private func startPlaybackMonitoringIfNeeded() {
        guard Defaults[.enablePlaybackMonitoring], playbackSession == nil else { return }
        let session = UUID()
        playbackSession = session
        setupPearDesktopAutoDetection(session: session)
        playbackStartup = Task { @MainActor [weak self] in
            guard let self else { return }
            let deprecated = (try? await self.mediaChecker.checkDeprecationStatus()) ?? false
            guard !Task.isCancelled, self.playbackSession == session,
                  Defaults[.enablePlaybackMonitoring] else { return }
            self.isNowPlayingDeprecated = deprecated
            self.playbackStartup = nil
            let pearDesktopRunning = NSWorkspace.shared.runningApplications.contains {
                $0.bundleIdentifier == Self.pearDesktopBundleID
            }
            if pearDesktopRunning, let controller = self.createController(for: .youtubeMusic) {
                self.isPearDesktopAutoSwitched = true
                self.setActiveController(controller)
            } else {
                self.setActiveControllerBasedOnPreference()
            }
        }
    }

    @MainActor
    private func stopPlaybackMonitoring() {
        trackNotice = NotchTrackNotice()
        dismissPhysicalTrackNotice()
        playbackSession = nil
        playbackStartup?.cancel()
        playbackStartup = nil
        playbackObservers.removeAll()
        controllerCancellables.removeAll()
        releaseActiveController()
        isPearDesktopAutoSwitched = false
        cancelArtworkRequest()
        currentArtworkRequest = nil
        suppliedArtworkURL = nil
        videoArtworkURL = nil
        clearActiveLyrics()
        debounceIdleTask?.cancel()
        debounceIdleTask = nil
        explicitLookupTask?.cancel()
        explicitLookupTask = nil
        transitionWorkItem?.cancel()
        transitionWorkItem = nil
        pendingOptimisticPlayState = nil

        isPlaying = false
        isPlayerIdle = true
        bundleIdentifier = nil
        songTitle = ""
        artistName = ""
        album = ""
        albumArt = defaultImage
        avgColor = .white
        secondaryColor = .gray
        usingAppIconForArtwork = false
        isCurrentTrackExplicit = false
        isShuffled = false
        repeatMode = .off
        isLiveStream = false
        songDuration = 0
        elapsedTime = 0
        playbackRate = 1
        lastArtworkTitle = ""
        lastArtworkArtist = ""
        lastArtworkAlbum = ""
        lastArtworkBundleIdentifier = nil
        lastArtworkContentIdentifier = nil
        lastArtworkContentURL = nil
        liveStreamUnknownDurationCount = 0
        liveStreamEdgeObservationCount = 0
        liveStreamCompletionObservationCount = 0
        liveStreamCompletionReleaseCount = 0
        isTransitioning = false
        flipAngle = 0
        skipGesturePulse = nil
    }

    // MARK: - Pear Desktop Auto-Detection
    private func setupPearDesktopAutoDetection(session: UUID) {
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in
                guard let self, self.playbackSession == session, Defaults[.enablePlaybackMonitoring],
                      let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      app.bundleIdentifier == Self.pearDesktopBundleID else { return }

                print("[MusicManager] Pear Desktop launched, auto-switching to YouTubeMusicController")
                self.isPearDesktopAutoSwitched = true
                if let controller = self.createController(for: .youtubeMusic) {
                    self.setActiveController(controller)
                }
            }
            .store(in: &playbackObservers)

        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in
                guard let self, self.playbackSession == session, Defaults[.enablePlaybackMonitoring],
                      let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      app.bundleIdentifier == Self.pearDesktopBundleID else { return }

                print("[MusicManager] Pear Desktop terminated, reverting to preferred controller")
                if self.isPearDesktopAutoSwitched {
                    self.isPearDesktopAutoSwitched = false
                    self.setActiveControllerBasedOnPreference()
                }
            }
            .store(in: &playbackObservers)
    }

    deinit {
        destroy()
    }
    
    public func destroy() {
        playbackStartup?.cancel()
        playbackObservers.removeAll()
        cancelArtworkRequest()
        debounceIdleTask?.cancel()
        lyricsFetchTask?.cancel()
        lyricSyncTask?.cancel()
        explicitLookupTask?.cancel()
        cancellables.removeAll()
        controllerCancellables.removeAll()
        transitionWorkItem?.cancel()

        // Release active controller
        releaseActiveController()
    }

    private func releaseActiveController() {
        activeController?.stopMonitoring()
        activeController = nil
    }

    // MARK: - Setup Methods
    private func createController(for type: MediaControllerType) -> (any MediaControllerProtocol)? {
        guard Defaults[.enablePlaybackMonitoring], playbackSession != nil else { return nil }
        // Cleanup previous controller
        if activeController != nil {
            cancelArtworkRequest()
            currentArtworkRequest = nil
            suppliedArtworkURL = nil
            if videoArtworkURL != nil { videoArtworkURL = nil }
            controllerCancellables.removeAll()
            releaseActiveController()
        }

        let newController: (any MediaControllerProtocol)?

        switch type {
        case .nowPlaying:
            // Only create NowPlayingController if not deprecated on this macOS version
            if !self.isNowPlayingDeprecated {
                newController = NowPlayingController()
            } else {
                return nil
            }
        case .appleMusic:
            newController = AppleMusicController()
        case .spotify:
            newController = SpotifyController()
        case .youtubeMusic:
            newController = YouTubeMusicController()
        case .amazonMusic:
            newController = AmazonMusicController()
        case .cider:
            newController = CiderController()
        }

        // Set up state observation for the new controller
        if let controller = newController {
            controller.playbackStatePublisher
                .receive(on: DispatchQueue.main)
                .sink { [weak self] state in
                    MainActor.assumeIsolated {
                        guard let self = self, Defaults[.enablePlaybackMonitoring],
                              self.activeController === controller else { return }
                        self.updateFromPlaybackState(state)
                    }
                }
                .store(in: &controllerCancellables)
        }

        return newController
    }

    private func setActiveControllerBasedOnPreference() {
        let preferredType = Defaults[.mediaController]
        print("Preferred Media Controller: \(preferredType)")

        // If NowPlaying is deprecated but that's the preference, use Apple Music instead
        let controllerType = (self.isNowPlayingDeprecated && preferredType == .nowPlaying)
            ? .appleMusic
            : preferredType

        if let controller = createController(for: controllerType) {
            setActiveController(controller)
        } else if controllerType != .appleMusic, let fallbackController = createController(for: .appleMusic) {
            // Fallback to Apple Music if preferred controller couldn't be created
            setActiveController(fallbackController)
        }
    }

    private func setActiveController(_ controller: any MediaControllerProtocol) {
        // Set new active controller
        activeController = controller

        // Get current state from active controller
        forceUpdate()
    }

    @MainActor
    private func applyPlayState(_ state: Bool, animation: Animation?) {
        if let animation {
            var transaction = Transaction()
            transaction.animation = animation
            withTransaction(transaction) {
                self.isPlaying = state
            }
        } else {
            self.isPlaying = state
        }

        self.updateIdleState(state: state)
    }

    // MARK: - Update Methods
    @MainActor
    private func updateFromPlaybackState(_ state: PlaybackState) {
        // Check for playback state changes (playing/paused)
        let eventIsPlaying = state.isPlaying
        let expectedState = pendingOptimisticPlayState
        pendingOptimisticPlayState = nil

        if eventIsPlaying != self.isPlaying {
            let animation: Animation? = (expectedState == eventIsPlaying) ? .smooth(duration: 0.18) : .smooth
            applyPlayState(eventIsPlaying, animation: animation)

            if eventIsPlaying && !state.title.isEmpty && !state.artist.isEmpty {
                self.updateSneakPeek()
            }
        } else {
            self.updateIdleState(state: eventIsPlaying)
        }

        // Check for changes in track metadata using last artwork change values
        let titleChanged = state.title != self.lastArtworkTitle
        let artistChanged = state.artist != self.lastArtworkArtist
        let albumChanged = state.album != self.lastArtworkAlbum
        let bundleChanged = state.bundleIdentifier != self.lastArtworkBundleIdentifier
        let contentIdentifierChanged = state.contentIdentifier != self.lastArtworkContentIdentifier
        let contentURLChanged = state.contentURL != self.lastArtworkContentURL

        // Check for artwork changes
        let artworkChanged = state.artwork != nil && state.artwork != self.artworkData

        let hasContentChange =
            titleChanged
            || artistChanged
            || albumChanged
            || artworkChanged
            || bundleChanged
            || contentIdentifierChanged
            || contentURLChanged
        updateArtworkRequest(for: state)

        if state.title != self.songTitle {
            self.songTitle = state.title
        }

        if state.artist != self.artistName {
            self.artistName = state.artist
        }

        if state.album != self.album {
            self.album = state.album
        }

        switch trackNotice.update(state) {
        case .show:
            trackNoticeDismissal?.cancel()
            if !showsPhysicalTrackNotice { showsPhysicalTrackNotice = true }
            trackNoticeDismissal = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(NotchTrackNotice.duration)) }
                catch { return }
                guard !Task.isCancelled else { return }
                self?.dismissPhysicalTrackNotice()
            }
        case .hide: dismissPhysicalTrackNotice()
        case .unchanged: break
        }

        // Handle artwork and visual transitions for changed content
        let shouldAutoPeekOnTrackChange = Defaults[.showSneakPeekOnTrackChange]

        if hasContentChange {
            self.triggerFlipAnimation()

            if artworkChanged, let artwork = state.artwork {
                self.updateArtwork(artwork)
            } else if state.artwork == nil {
                // Try to use app icon if no artwork but track changed
                if let appIconImage = AppIconAsNSImage(for: state.bundleIdentifier) {
                    self.usingAppIconForArtwork = true
                    self.updateAlbumArt(newAlbumArt: appIconImage)
                }
            }
            self.artworkData = state.artwork

            // Update last artwork change values
            self.lastArtworkTitle = state.title
            self.lastArtworkArtist = state.artist
            self.lastArtworkAlbum = state.album
            self.lastArtworkBundleIdentifier = state.bundleIdentifier
            self.lastArtworkContentIdentifier = state.contentIdentifier
            self.lastArtworkContentURL = state.contentURL

            self.prepareLyricsForCurrentTrack()
            self.refreshExplicitFlag(for: state)


            // Only update sneak peek if there's actual content and something changed
            if shouldAutoPeekOnTrackChange && !state.title.isEmpty && !state.artist.isEmpty && state.isPlaying {
                self.updateSneakPeek()
            }
        } else if state.isExplicit != nil {
            self.refreshExplicitFlag(for: state)
        }

        let timeChanged = state.currentTime != self.elapsedTime
        let durationChanged = state.duration != self.songDuration
        let playbackRateChanged = state.playbackRate != self.playbackRate
        let shuffleChanged = state.isShuffled != self.isShuffled
        let repeatModeChanged = state.repeatMode != self.repeatMode

        if timeChanged {
            self.elapsedTime = state.currentTime
            // The lyric is updated further down, once timestampDate has been
            // set. Doing it here with state.currentTime used the raw reported
            // position, which is already stale by however long ago the player
            // reported it — see the note at the update site.
        }

        if durationChanged {
            self.songDuration = state.duration
        }

        if playbackRateChanged {
            self.playbackRate = state.playbackRate
        }
        
        if shuffleChanged {
            self.isShuffled = state.isShuffled
        }

        if state.bundleIdentifier != self.bundleIdentifier {
            self.bundleIdentifier = state.bundleIdentifier
        }

        if repeatModeChanged {
            self.repeatMode = state.repeatMode
        }
        
        updateLiveStreamState(with: state)
        self.timestampDate = state.lastUpdated

        // Deliberately here, and deliberately extrapolated.
        //
        // Two paths move the lyric index: this one, and the sync task. The task
        // uses estimatedPlaybackPosition(), which carries the reported position
        // forward by the time elapsed since the player reported it. This path
        // used `state.currentTime` raw, so every playback update dragged the
        // index back to wherever playback was when the report was generated, and
        // the lyric ran late by that reporting delay. The task would inch it
        // forward again until the next update pulled it back.
        //
        // It has to run after timestampDate is assigned: the estimate is
        // elapsedTime plus the time since that stamp, so calling it earlier
        // would pair the new elapsedTime with the previous stamp and overshoot
        // by the gap between reports.
        if timeChanged {
            self.updateCurrentLyric(for: self.lyricPosition())
        }

        // Only run the sync task when it can actually change something.
        //
        // Two cases where it cannot, and both were costing a wakeup a second for
        // nothing. Untimed lyrics have no line to advance to — updateCurrentLyric
        // returns immediately for them — and paused playback freezes the position
        // the line is derived from. Measured at 0.24% of a core with the loop
        // running against untimed lyrics on a paused track, which is all of what
        // enabling lyrics cost at idle.
        //
        // Seeking while paused still moves the line: that arrives through this
        // same method, which updates it directly below. Resuming restarts the
        // task, because playback state changes land here too.
        if Defaults[.enableLyrics] && lyricsAreSynced && self.isPlaying {
            startLyricSync()
        } else {
            stopLyricSync()
        }
    }

    @MainActor
    private func refreshExplicitFlag(for state: PlaybackState) {
        if let explicitValue = state.isExplicit {
            explicitLookupTask?.cancel()
            explicitLookupTask = nil
            explicitLookupKey = nil

            if isCurrentTrackExplicit != explicitValue {
                isCurrentTrackExplicit = explicitValue
            }
            return
        }

        if state.bundleIdentifier == SpotifyController.bundleIdentifier,
           let spotifyLookupKey = SpotifyExplicitnessResolver.LookupKey(
               contentIdentifier: state.contentIdentifier,
               contentURL: state.contentURL
           ) {
            let lookupIdentifier = "spotify|\(spotifyLookupKey.trackID)"
            let fallbackTitle = state.title
            let fallbackArtist = state.artist
            let fallbackAlbum = state.album
            guard explicitLookupKey != lookupIdentifier else { return }

            explicitLookupTask?.cancel()
            explicitLookupKey = lookupIdentifier

            if isCurrentTrackExplicit {
                isCurrentTrackExplicit = false
            }

            explicitLookupTask = Task { [weak self] in
                let isExplicit = await SpotifyExplicitnessResolver.shared.resolve(key: spotifyLookupKey)

                guard !Task.isCancelled else { return }

                await MainActor.run {
                    guard let self,
                          self.explicitLookupKey == lookupIdentifier
                    else {
                        return
                    }

                    self.explicitLookupTask = nil

                    if let isExplicit {
                        self.isCurrentTrackExplicit = isExplicit
                    } else {
                        self.explicitLookupKey = nil
                        self.refreshGenericExplicitFlag(
                            title: fallbackTitle,
                            artist: fallbackArtist,
                            album: fallbackAlbum
                        )
                    }
                }
            }
            return
        }

        refreshGenericExplicitFlag(title: state.title, artist: state.artist, album: state.album)
    }

    @MainActor
    private func refreshGenericExplicitFlag(title: String, artist: String, album: String) {
        let lookupKey = MusicExplicitnessResolver.LookupKey(
            title: title,
            artist: artist,
            album: album
        )
        let lookupIdentifier = "generic|\(lookupKey.title)|\(lookupKey.artist)|\(lookupKey.album)"

        guard lookupKey.canResolve,
              !Self.placeholderTitles.contains(lookupKey.title),
              !Self.placeholderArtists.contains(lookupKey.artist)
        else {
            explicitLookupTask?.cancel()
            explicitLookupTask = nil
            explicitLookupKey = nil
            if isCurrentTrackExplicit {
                isCurrentTrackExplicit = false
            }
            return
        }

        guard explicitLookupKey != lookupIdentifier else { return }

        explicitLookupTask?.cancel()
        explicitLookupKey = lookupIdentifier

        if isCurrentTrackExplicit {
            isCurrentTrackExplicit = false
        }

        explicitLookupTask = Task { [weak self] in
            let isExplicit = await MusicExplicitnessResolver.shared.resolve(
                title: title,
                artist: artist,
                album: album
            )

            guard !Task.isCancelled else { return }

            await MainActor.run {
                guard let self,
                      self.explicitLookupKey == lookupIdentifier
                else {
                    return
                }

                self.isCurrentTrackExplicit = isExplicit
                self.explicitLookupTask = nil
            }
        }
    }

    private func triggerFlipAnimation() {
        // Debounce: rapid metadata updates (title, artwork, bundle arriving
        // separately for one track change) should only produce a single flip.
        guard !flipCooldownActive else { return }
        flipCooldownActive = true

        // Direction: positive rotation = next (page turn forward),
        //            negative rotation = previous (page turn backward).
        let delta: Double = lastFlipDirection == .forward ? 180 : -180
        withAnimation(.easeInOut(duration: flipAnimationDuration)) {
            flipAngle += delta
        }

        // Reset cooldown after the animation completes so the next
        // genuine track change can flip again.
        DispatchQueue.main.asyncAfter(deadline: .now() + flipAnimationDuration + 0.15) { [weak self] in
            self?.flipCooldownActive = false
        }
    }

    private func updateLiveStreamState(with state: PlaybackState) {
        let duration = state.duration
        let current = max(state.currentTime, elapsedTime)
        let hasKnownDuration = duration.isFinite && duration > 0
        let isPlaying = state.isPlaying

        if hasKnownDuration {
            liveStreamUnknownDurationCount = 0

            let remaining = duration - current
            let clampedDuration = max(duration, 0)
            let clampedCurrent = clampedDuration > 0
                ? max(0, min(current, clampedDuration))
                : max(0, current)
            let progress = clampedDuration > 0 ? clampedCurrent / clampedDuration : 0
            let sliderAppearsComplete = isPlaying && clampedDuration > 0 && progress >= 0.999
            let nearDurationEdge = isPlaying && remaining.isFinite && remaining <= 1.0 && clampedCurrent >= 10

            if sliderAppearsComplete {
                liveStreamCompletionObservationCount = min(liveStreamCompletionObservationCount + 1, 8)
                liveStreamCompletionReleaseCount = 0
            } else {
                liveStreamCompletionReleaseCount = min(liveStreamCompletionReleaseCount + 1, 8)
                if liveStreamCompletionObservationCount > 0 {
                    liveStreamCompletionObservationCount = max(liveStreamCompletionObservationCount - 1, 0)
                }
            }

            if nearDurationEdge || sliderAppearsComplete {
                liveStreamEdgeObservationCount = min(liveStreamEdgeObservationCount + 1, 12)
            } else if liveStreamEdgeObservationCount > 0 {
                liveStreamEdgeObservationCount = max(liveStreamEdgeObservationCount - 1, 0)
            }

            if !isLiveStream {
                if liveStreamCompletionObservationCount >= 3 || liveStreamEdgeObservationCount >= 5 {
                    isLiveStream = true
                }
            } else {
                let shouldClearForKnownDuration =
                    (duration > 10 && remaining > 5)
                    || (liveStreamCompletionObservationCount == 0
                        && liveStreamEdgeObservationCount == 0
                        && liveStreamCompletionReleaseCount >= 4)

                if shouldClearForKnownDuration {
                    isLiveStream = false
                }
            }
        } else if isPlaying {
            liveStreamEdgeObservationCount = max(liveStreamEdgeObservationCount - 1, 0)
            liveStreamCompletionObservationCount = max(liveStreamCompletionObservationCount - 1, 0)
            liveStreamCompletionReleaseCount = 0

            liveStreamUnknownDurationCount = min(liveStreamUnknownDurationCount + 1, 8)
            if liveStreamUnknownDurationCount >= 3 && !isLiveStream {
                isLiveStream = true
            }
        } else {
            liveStreamUnknownDurationCount = 0
            liveStreamEdgeObservationCount = 0
            liveStreamCompletionObservationCount = 0
            liveStreamCompletionReleaseCount = 0
        }
    }

    private func updateArtwork(_ artworkData: Data) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }

            if let artworkImage = NSImage(data: artworkData) {
                DispatchQueue.main.async { [weak self] in
                    self?.usingAppIconForArtwork = false
                    self?.updateAlbumArt(newAlbumArt: artworkImage)
                }
            }
        }
    }

    private func updateIdleState(state: Bool) {
        if state {
            isPlayerIdle = false
            debounceIdleTask?.cancel()
        } else {
            debounceIdleTask?.cancel()
            debounceIdleTask = Task { @MainActor [weak self] in
                guard let self = self else { return }
                try? await Task.sleep(for: .seconds(Defaults[.waitInterval]))
                withAnimation {
                    self.isPlayerIdle = !self.isPlaying
                }
            }
        }
    }

    private var workItem: DispatchWorkItem?

    func updateAlbumArt(newAlbumArt: NSImage) {
        workItem?.cancel()
        workItem = DispatchWorkItem { [weak self] in
            withAnimation(.smooth) {
                self?.albumArt = newAlbumArt
                self?.calculateAverageColor()
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: workItem!)
    }

    // MARK: - Playback Position Estimation
    public func estimatedPlaybackPosition(at date: Date = Date()) -> TimeInterval {
        guard isPlaying else { return min(elapsedTime, songDuration) }

        let timeDifference = date.timeIntervalSince(timestampDate)
        let estimated = elapsedTime + (timeDifference * playbackRate)
        return min(max(0, estimated), songDuration)
    }

    func calculateAverageColor() {
        albumArt.prominentOpposingColors { [weak self] primary, secondary in
            DispatchQueue.main.async {
                withAnimation(.smooth) {
                    self?.avgColor = primary
                    self?.secondaryColor = secondary
                }
            }
        }
    }

    @MainActor
    private func dismissPhysicalTrackNotice() {
        trackNoticeDismissal?.cancel()
        trackNoticeDismissal = nil
        if showsPhysicalTrackNotice { showsPhysicalTrackNotice = false }
    }

    private func updateSneakPeek() {
        let standardControlsEnabled = Defaults[.showStandardMediaControls]
        let minimalisticEnabled = Defaults[.enableMinimalisticUI]

        guard standardControlsEnabled || minimalisticEnabled else { return }

        if isPlaying && Defaults[.enableSneakPeek] {
            if Defaults[.sneakPeekStyles] == .standard {
                coordinator.toggleSneakPeek(status: true, type: .music)
            } else {
                coordinator.toggleExpandingView(status: true, type: .music)
            }
        }
    }

    // MARK: - Public Methods for controlling playback
    private func withPlaybackController(_ command: @escaping @MainActor (any MediaControllerProtocol) async -> Void) {
        guard Defaults[.enablePlaybackMonitoring], let controller = activeController else { return }
        Task { @MainActor [weak self, weak controller] in
            guard let controller, self?.activeController === controller,
                  Defaults[.enablePlaybackMonitoring] else { return }
            await command(controller)
        }
    }

    func playPause() { withPlaybackController { await $0.togglePlay() } }
    func play() { withPlaybackController { await $0.play() } }
    func pause() { withPlaybackController { await $0.pause() } }
    func toggleShuffle() { withPlaybackController { await $0.toggleShuffle() } }
    func toggleRepeat() { withPlaybackController { await $0.toggleRepeat() } }

    func togglePlay() {
        let targetState = !isPlaying
        withPlaybackController { [weak self] controller in
            self?.pendingOptimisticPlayState = targetState
            if let self, self.isPlaying != targetState {
                let now = Date()
                self.elapsedTime = self.estimatedPlaybackPosition(at: now)
                self.timestampDate = now
                self.applyPlayState(targetState, animation: .smooth(duration: 0.18))
            }
            if targetState {
                await controller.play()
            } else {
                await controller.pause()
            }
        }
    }

    func nextTrack() { withPlaybackController { await $0.nextTrack() } }
    func previousTrack() { withPlaybackController { await $0.previousTrack() } }
    func seek(to position: TimeInterval) { withPlaybackController { await $0.seek(to: position) } }

    func seek(by offset: TimeInterval) {
        guard !isLiveStream else { return }
        let duration = songDuration
        guard duration > 0 else { return }

        let current = estimatedPlaybackPosition()
        let magnitude = abs(offset)

        if offset < 0, current <= magnitude {
            previousTrack()
            return
        }

        if offset > 0, (duration - current) <= magnitude {
            nextTrack()
            return
        }

        let target = min(max(0, current + offset), duration)
        seek(to: target)
    }

    @MainActor
    func handleSkipGesture(direction: SkipDirection) {
        guard Defaults[.enableHorizontalMusicGestures] else { return }
        guard !isPlayerIdle || bundleIdentifier != nil else { return }

        let behavior = Defaults[.musicGestureBehavior]

        switch behavior {
        case .track:
            if direction == .forward {
                lastFlipDirection = .forward
                nextTrack()
            } else {
                lastFlipDirection = .backward
                previousTrack()
            }
        case .tenSecond:
            let interval = Self.skipGestureSeekInterval
            let offset = direction == .forward ? interval : -interval
            seek(by: offset)
        }

        skipGestureToken = skipGestureToken &+ 1
        skipGesturePulse = SkipGesturePulse(
            token: skipGestureToken,
            direction: direction,
            behavior: behavior
        )
    }

    func openMusicApp() {
        guard Defaults[.enablePlaybackMonitoring] else { return }
        guard let bundleID = bundleIdentifier else {
            print("Error: appBundleIdentifier is nil")
            return
        }

        let workspace = NSWorkspace.shared
        if let appURL = workspace.urlForApplication(withBundleIdentifier: bundleID) {
            let configuration = NSWorkspace.OpenConfiguration()
            workspace.openApplication(at: appURL, configuration: configuration) { (app, error) in
                if let error = error {
                    print("Failed to launch app with bundle ID: \(bundleID), error: \(error)")
                } else {
                    print("Launched app with bundle ID: \(bundleID)")
                }
            }
        } else {
            print("Failed to find app with bundle ID: \(bundleID)")
        }
    }

    func forceUpdate() {
        withPlaybackController { controller in
            guard controller.isActive() else { return }
            if let youtubeController = controller as? YouTubeMusicController {
                await youtubeController.pollPlaybackState()
            } else {
                await controller.updatePlaybackInfo()
            }
        }
    }

    // MARK: - Lyrics Methods
    func fetchLyrics() {
        prepareLyricsForCurrentTrack(forceFetch: true, prioritizeVisibleResult: Defaults[.enableLyrics])
    }

    private func handleLyricsPreferenceChange(isEnabled: Bool) {
        showLyrics = isEnabled

        if isEnabled {
            prepareLyricsForCurrentTrack(prioritizeVisibleResult: true)
        } else {
            clearActiveLyrics()
        }
    }

    private func clearActiveLyrics() {
        lyricsLookupGate.cancel()
        lyricsFetchTask?.cancel()
        lyricsFetchTask = nil
        lyricsFetchKey = nil
        lyricsFetchTicket = nil
        activeLyricsKey = nil
        syncedLyrics = []
        currentLyrics = ""
        currentLyricIndex = -1
        lyricsAreSynced = false
        stopLyricSync()
    }

    private func cancelInvalidLyricsLookup() {
        guard let ticket = lyricsFetchTicket,
              !lyricsLookupGate.accepts(ticket, currentlyEnabled: Defaults[.enableLyrics]) else { return }
        lyricsFetchTask?.cancel()
        lyricsFetchTask = nil
        lyricsFetchKey = nil
        lyricsFetchTicket = nil
    }

    private func prepareLyricsForCurrentTrack(forceFetch: Bool = false, prioritizeVisibleResult: Bool = false) {
        guard Defaults[.enableLyrics] else { clearActiveLyrics(); return }
        guard lyricsLookupGate.permitsLookup(currentlyEnabled: Defaults[.enableLyrics]) else { return }
        guard let lookup = currentLyricsLookupContext() else {
            clearActiveLyrics()
            return
        }

        let key = lookup.key
        let lyricsEnabled = Defaults[.enableLyrics]
        let shouldShowLoading = lyricsEnabled && prioritizeVisibleResult
        let trackChanged = activeLyricsKey != key
        activeLyricsKey = key

        if trackChanged {
            lyricsLookupGate.cancel()
            lyricsFetchTask?.cancel()
            lyricsFetchTask = nil
            lyricsFetchKey = nil
            lyricsFetchTicket = nil
            syncedLyrics = []
            currentLyricIndex = -1
            currentLyrics = shouldShowLoading ? "Loading lyrics..." : ""
            stopLyricSync()
        }

        if !forceFetch, let cachedLyrics = lyricsCache[key] {
            applyLyricsToDisplay(cachedLyrics)
            return
        }

        if lyricsFetchKey == key, let ticket = lyricsFetchTicket,
           lyricsLookupGate.accepts(ticket, currentlyEnabled: Defaults[.enableLyrics]) {
            if shouldShowLoading && syncedLyrics.isEmpty {
                currentLyrics = "Loading lyrics..."
            }
            return
        }

        lyricsFetchTask?.cancel()
        guard let ticket = lyricsLookupGate.begin(currentlyEnabled: Defaults[.enableLyrics]) else {
            clearActiveLyrics()
            return
        }
        lyricsFetchKey = key
        lyricsFetchTicket = ticket

        if shouldShowLoading || (lyricsEnabled && syncedLyrics.isEmpty) {
            currentLyrics = "Loading lyrics..."
        }

        let requestArtist = lookup.requestArtist
        let requestTitle = lookup.requestTitle
        let requestAlbum = lookup.requestAlbum

        lyricsFetchTask = Task { [weak self] in
            guard let self, !Task.isCancelled,
                  self.lyricsLookupGate.accepts(ticket, currentlyEnabled: Defaults[.enableLyrics]) else { return }

            do {
                let lyrics = try await self.fetchLyricsFromAPI(
                    artist: requestArtist,
                    title: requestTitle,
                    album: requestAlbum,
                    ticket: ticket
                )
                guard !Task.isCancelled else { return }

                await MainActor.run {
                    guard self.activeLyricsKey == key,
                          self.lyricsLookupGate.finish(ticket, currentlyEnabled: Defaults[.enableLyrics]) else { return }
                    self.storeLyricsInCache(lyrics, for: key)
                    self.lyricsFetchKey = nil
                    self.lyricsFetchTicket = nil
                    self.lyricsFetchTask = nil
                    self.applyLyricsToDisplay(lyrics)
                }
            } catch {
                guard !Task.isCancelled else { return }
                print("Failed to fetch lyrics: \(error)")
                await MainActor.run {
                    guard self.activeLyricsKey == key,
                          self.lyricsLookupGate.finish(ticket, currentlyEnabled: Defaults[.enableLyrics]) else { return }
                    self.lyricsFetchKey = nil
                    self.lyricsFetchTicket = nil
                    self.lyricsFetchTask = nil
                    self.syncedLyrics = []
                    self.currentLyricIndex = -1
                    self.currentLyrics = lyricsEnabled ? "No lyrics found" : ""
                    self.stopLyricSync()
                }
            }
        }
    }

    private func fetchLyricsFromAPI(artist: String, title: String, album: String,
                                    ticket: LyricsLookupGate.Ticket) async throws -> [LyricLine] {
        guard !artist.isEmpty, !title.isEmpty else { return [] }

        // Normalize input and percent-encode
        let cleanArtist = artist.folding(options: .diacriticInsensitive, locale: .current)
        let cleanTitle = title.folding(options: .diacriticInsensitive, locale: .current)
        let cleanAlbum = album.folding(options: .diacriticInsensitive, locale: .current)
        guard let encodedArtist = cleanArtist.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let encodedTitle = cleanTitle.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
            return []
        }

        // Use LRCLIB search endpoint which returns an array JSON with `plainLyrics` and/or `syncedLyrics`.
        let urlString = "https://lrclib.net/api/search?track_name=\(encodedTitle)&artist_name=\(encodedArtist)"
        guard let url = URL(string: urlString) else { return [] }

        guard !Task.isCancelled,
              lyricsLookupGate.accepts(ticket, currentlyEnabled: Defaults[.enableLyrics]) else {
            throw CancellationError()
        }
        let (data, response) = try await URLSession.shared.data(from: url)
        try Task.checkCancellation()
        guard lyricsLookupGate.accepts(ticket, currentlyEnabled: Defaults[.enableLyrics]) else {
            throw CancellationError()
        }
        if let http = response as? HTTPURLResponse, http.statusCode == 200 {
            // Try parse as array JSON (preferred)
            if let jsonArray = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
               let bestMatch = bestLyricsMatch(in: jsonArray, artist: cleanArtist, title: cleanTitle, album: cleanAlbum) {
                let first = bestMatch
                let plain = (first["plainLyrics"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let synced = (first["syncedLyrics"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

                if !synced.isEmpty {
                    return parseLRC(synced)
                } else if !plain.isEmpty {
                    return Self.untimedLines(from: plain)
                } else {
                    return []
                }
            } else {
                // Fallback: try to decode as UTF8 and handle as LRC or plain text
                if let lrcString = String(data: data, encoding: .utf8) {
                    let trimmed = lrcString.trimmingCharacters(in: .whitespacesAndNewlines)

                    if trimmed.isEmpty  {
                        return []
                    }

                    // If it contains a syncedLyrics key in an object, try that
                    if let json = try? JSONSerialization.jsonObject(with: data, options: []) {
                        if let dict = json as? [String: Any],
                            let synced = dict["syncedLyrics"] as? String
                        {
                            return parseLRC(synced)
                        }
                        if let array = json as? [Any], array.isEmpty {
                            return []
                        }
                    }

                    // Otherwise treat as plain lyrics blob
                    return Self.untimedLines(from: trimmed)
                }
                return []
            }
        } else {
            return []
        }
    }

    private func currentLyricsLookupContext() -> (key: LyricsLookupKey, requestArtist: String, requestTitle: String, requestAlbum: String)? {
        let requestArtist = normalizedLyricsRequestComponent(artistName)
        let requestTitle = normalizedLyricsTitle(songTitle)
        let requestAlbum = normalizedLyricsRequestComponent(album)

        let key = LyricsLookupKey(
            title: requestTitle.lowercased(),
            artist: requestArtist.lowercased(),
            album: requestAlbum.lowercased()
        )

        return key.isValid ? (key, requestArtist, requestTitle, requestAlbum) : nil
    }

    private func normalizedLyricsRequestComponent(_ value: String) -> String {
        value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
    }

    private func normalizedLyricsTitle(_ value: String) -> String {
        var normalized = normalizedLyricsRequestComponent(value)
        let cleanupPatterns = [
            "\\s*\\((feat\\.?|ft\\.?|featuring)[^\\)]*\\)",
            "\\s*\\[(feat\\.?|ft\\.?|featuring)[^\\]]*\\]",
            "\\s*-\\s*(feat\\.?|ft\\.?|featuring)\\s+.*$",
            "\\s*\\((remaster(ed)?|live|mono|stereo)[^\\)]*\\)$",
            "\\s*\\[(remaster(ed)?|live|mono|stereo)[^\\]]*\\]$"
        ]

        for pattern in cleanupPatterns {
            normalized = normalized.replacingOccurrences(
                of: pattern,
                with: "",
                options: [.regularExpression, .caseInsensitive]
            )
        }

        return normalizedLyricsRequestComponent(normalized)
    }

    private func bestLyricsMatch(in results: [[String: Any]], artist: String, title: String, album: String) -> [String: Any]? {
        let normalizedArtist = artist.lowercased()
        let normalizedTitle = title.lowercased()
        let normalizedAlbum = album.lowercased()

        return results.max { lhs, rhs in
            lyricsMatchScore(for: lhs, artist: normalizedArtist, title: normalizedTitle, album: normalizedAlbum)
                < lyricsMatchScore(for: rhs, artist: normalizedArtist, title: normalizedTitle, album: normalizedAlbum)
        }
    }

    private func lyricsMatchScore(for result: [String: Any], artist: String, title: String, album: String) -> Int {
        let resultArtist = ((result["artistName"] as? String) ?? "").lowercased()
        let resultTitle = ((result["trackName"] as? String) ?? "").lowercased()
        let resultAlbum = ((result["albumName"] as? String) ?? "").lowercased()

        var score = 0

        if resultTitle == title { score += 8 }
        else if resultTitle.contains(title) || title.contains(resultTitle) { score += 4 }

        if resultArtist == artist { score += 8 }
        else if resultArtist.contains(artist) || artist.contains(resultArtist) { score += 4 }

        if !album.isEmpty {
            if resultAlbum == album { score += 4 }
            else if resultAlbum.contains(album) || album.contains(resultAlbum) { score += 2 }
        }

        // Deliberately larger than every text-match bonus combined. A result
        // with timing is the whole point of the feature, and a +3 bonus let a
        // plain-only result win on a closer album name — which is how a track
        // with synced lyrics available still ended up unsynced.
        if !(result["syncedLyrics"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            score += 100
        }

        return score
    }

    private func applyLyricsToDisplay(_ lyrics: [LyricLine]) {
        syncedLyrics = lyrics
        currentLyricIndex = -1
        lyricsAreSynced = lyrics.contains { $0.timestamp > 0 }

        guard !lyrics.isEmpty else {
            currentLyrics = Defaults[.enableLyrics] ? "No lyrics found" : ""
            stopLyricSync()
            return
        }

        // Untimed lyrics have no current line. Showing the first one would sit
        // there unchanging for the whole track, which reads as broken sync.
        guard lyricsAreSynced else {
            currentLyrics = ""
            stopLyricSync()
            return
        }

        let playbackPosition = max(lyricPosition(), elapsedTime)
        updateCurrentLyric(for: playbackPosition)

        if currentLyricIndex == -1, let firstLine = lyrics.first?.text {
            currentLyrics = firstLine
        }

        if Defaults[.enableLyrics] && lyricsAreSynced && isPlaying {
            startLyricSync()
        } else {
            stopLyricSync()
        }
    }

    /// Splits an untimed lyrics blob into one entry per line, all stamped 0.
    ///
    /// LRCLIB returns plain lyrics as a single string. Handing that back as one
    /// `LyricLine` meant the entire song became a single "current lyric", so the
    /// one-line surfaces marqueed the whole thing and the lyrics tab rendered one
    /// enormous paragraph — which reads exactly like lyrics stuck at the start of
    /// the song, because that is where the blob begins.
    static func untimedLines(from text: String) -> [LyricLine] {
        text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { LyricLine(timestamp: 0, text: $0) }
    }

    private func parseLRC(_ lrc: String) -> [LyricLine] {
        let lines = lrc.components(separatedBy: .newlines)
        var lyrics: [LyricLine] = []

        // Accept patterns like [m:ss], [mm:ss], [mm:ss.xx] where centiseconds are optional
        let pattern = "\\[(\\d{1,2}):(\\d{2})(?:\\.(\\d{1,2}))?\\]"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return [] }

        for line in lines {
            let nsLine = line as NSString
            let fullRange = NSRange(location: 0, length: nsLine.length)
            if let match = regex.firstMatch(in: line, options: [], range: fullRange) {
                let minRange = match.range(at: 1)
                let secRange = match.range(at: 2)
                let centiRange = match.range(at: 3)

                let minStr = minRange.location != NSNotFound ? nsLine.substring(with: minRange) : "0"
                let secStr = secRange.location != NSNotFound ? nsLine.substring(with: secRange) : "0"
                let centiStr = (centiRange.location != NSNotFound) ? nsLine.substring(with: centiRange) : "0"

                let minutes = Double(minStr) ?? 0
                let seconds = Double(secStr) ?? 0
                let centis = Double(centiStr) ?? 0
                let timestamp = minutes * 60 + seconds + centis / 100.0

                let textStart = match.range.location + match.range.length
                if textStart <= nsLine.length {
                    let text = nsLine.substring(from: textStart).trimmingCharacters(in: .whitespaces)
                    if !text.isEmpty {
                        lyrics.append(LyricLine(timestamp: timestamp, text: text))
                    }
                }
            }
        }

        return lyrics.sorted(by: { $0.timestamp < $1.timestamp })
    }

    func updateCurrentLyric(for elapsedTime: TimeInterval) {
        guard !syncedLyrics.isEmpty, lyricsAreSynced else { return }

        // Find the current lyric based on elapsed time
        var newIndex = -1
        for (index, lyric) in syncedLyrics.enumerated() {
            if elapsedTime >= lyric.timestamp {
                newIndex = index
            } else {
                break
            }
        }

        if newIndex != currentLyricIndex {
            currentLyricIndex = newIndex
            if newIndex >= 0 && newIndex < syncedLyrics.count {
                currentLyrics = syncedLyrics[newIndex].text
            }
        }
    }

    // Start a background task that periodically updates the displayed lyric
    /// Playback position as the lyrics should read it.
    ///
    /// `lyricsOffsetSeconds` leads or trails the estimate. A player reports the
    /// position its decoder is at, which runs ahead of what has actually reached
    /// the speakers, and the reported value itself arrives with some lag; the
    /// residual differs per app and per output path, so it is a setting rather
    /// than a constant. Positive values pull the lyrics earlier.
    private func lyricPosition() -> TimeInterval {
        estimatedPlaybackPosition() + Defaults[.lyricsOffsetSeconds]
    }

    /// How long until the first line after `position` is due, or nil at the end.
    private func timeUntilNextLyric(after position: TimeInterval) -> TimeInterval? {
        guard let next = syncedLyrics.first(where: { $0.timestamp > position }) else { return nil }
        return next.timestamp - position
    }

    private func startLyricSync() {
        // If already running, keep it
        if lyricSyncTask != nil { return }

        lyricSyncTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }

                let wait = await MainActor.run { () -> TimeInterval in
                    let position = self.lyricPosition()
                    self.updateCurrentLyric(for: position)
                    return self.timeUntilNextLyric(after: position) ?? Self.lyricSyncMaximumWait
                }

                // Wake when the next line is actually due rather than on a fixed
                // tick. A 300 ms poll could only ever change the line at a tick
                // boundary, so every line landed up to 300 ms late; sleeping to
                // the boundary lands on it. It is also fewer wakeups — one per
                // line instead of three a second — which matters more here than
                // the accuracy, since this task runs for as long as music does.
                //
                // Capped so a seek or a rate change, which invalidate the wait
                // that was computed before them, self-correct within a second
                // instead of stalling until the next line. Floored so a line at
                // or before the current position cannot spin the loop.
                let sleepFor = min(max(wait, Self.lyricSyncMinimumWait), Self.lyricSyncMaximumWait)
                try? await Task.sleep(nanoseconds: UInt64(sleepFor * 1_000_000_000))
            }
        }
    }

    private static let lyricSyncMinimumWait: TimeInterval = 0.02
    private static let lyricSyncMaximumWait: TimeInterval = 1.0

    private func stopLyricSync() {
        lyricSyncTask?.cancel()
        lyricSyncTask = nil
    }

    // MARK: - Video Artwork

    static var lockScreenArtworkEnabled: Bool {
        Defaults[.enablePlaybackMonitoring] && Defaults[.enableLockScreenMediaWidget]
            && Defaults[.lockScreenMusicFullscreenArtworkEnabled]
            && Defaults[.lockScreenMusicFullscreenVideoArtwork]
    }

    func setArtworkConsumer(_ id: UUID, kind: ArtworkConsumer, mounted: Bool) {
        if mounted { artworkConsumers[id] = kind } else { artworkConsumers.removeValue(forKey: id) }
        refreshLiveArtwork()
    }

    private var hasArtworkDemand: Bool {
        guard Defaults[.enablePlaybackMonitoring] else { return false }
        return artworkConsumers.values.contains {
            switch $0 {
            case .island: return Defaults[.showLiveCanvasInDynamicIsland]
            case .lockScreen: return Self.lockScreenArtworkEnabled
            }
        }
    }

    private func updateArtworkRequest(for state: PlaybackState) {
        var request: ArtworkRequest?
        if !state.title.isEmpty, state.bundleIdentifier == "com.apple.Music" {
            request = .apple(title: state.title, artist: state.artist, contentID: state.contentIdentifier)
        } else if state.bundleIdentifier == SpotifyController.bundleIdentifier {
            let uri = SpotifyController.canonicalTrackURI(from: state.contentIdentifier ?? "",
                                                          spotifyURLString: state.contentURL ?? "")
            if !uri.isEmpty { request = .spotify(trackURI: uri) }
        }
        guard currentArtworkRequest != request || suppliedArtworkURL != state.liveArtworkURL else { return }
        currentArtworkRequest = request
        suppliedArtworkURL = state.liveArtworkURL
        refreshLiveArtwork()
    }

    private func cancelArtworkRequest() {
        liveArtworkTask?.cancel()
        liveArtworkTask = nil
        requestedArtwork = nil
        liveArtworkGeneration = UUID()
    }

    private func refreshLiveArtwork() {
        guard hasArtworkDemand, suppliedArtworkURL == nil, let request = currentArtworkRequest else {
            if requestedArtwork != nil { cancelArtworkRequest() }
            let url = hasArtworkDemand ? suppliedArtworkURL : nil
            if videoArtworkURL != url { videoArtworkURL = url }
            return
        }
        guard requestedArtwork != request else { return }
        cancelArtworkRequest()
        requestedArtwork = request
        if videoArtworkURL != nil { videoArtworkURL = nil }
        let generation = liveArtworkGeneration
        let spotify = spotifyCanvasResolver
        liveArtworkTask = Task { @MainActor [weak self] in
            guard let self, self.acceptsArtworkResult(generation) else { return }
            let url: URL?
            switch request {
            case let .apple(title, artist, contentID):
                url = await AnimatedArtworkManager.shared.fetchAnimatedArtworkURL(title: title, artist: artist, contentID: contentID)
            case let .spotify(trackURI):
                url = await spotify.canvasURL(for: trackURI)
            }
            guard self.acceptsArtworkResult(generation) else { return }
            self.liveArtworkTask = nil
            if self.videoArtworkURL != url { self.videoArtworkURL = url }
        }
    }

    private func acceptsArtworkResult(_ generation: UUID) -> Bool {
        !Task.isCancelled && liveArtworkGeneration == generation && hasArtworkDemand
    }

    func toggleLyrics() {
        if !Defaults[.enableLyrics] {
            // This button is an explicit request to show lyrics, so enable the
            // same master control used by the other player surfaces.
            Defaults[.enableLyrics] = true
            showLyrics = true
            return
        }
        // Toggle the UI state first so the views can react immediately.
        showLyrics.toggle()

        if showLyrics && syncedLyrics.isEmpty {
            prepareLyricsForCurrentTrack(forceFetch: true, prioritizeVisibleResult: true)
        }
    }
}

// MARK: - Media Branding

extension MusicManager {
    var brandAccentColor: Color {
        Self.brandAccentColor(for: Defaults[.mediaController], bundleIdentifier: bundleIdentifier)
    }

    private static func brandAccentColor(for controller: MediaControllerType, bundleIdentifier: String?) -> Color {
        switch controller {
        case .appleMusic:
            return appleMusicPink
        case .spotify:
            return spotifyGreen
        case .amazonMusic:
            return amazonOrange
        case .cider:
            return .accentColor
        case .nowPlaying:
            if let bundleIdentifier,
               let bundleColor = brandAccentColor(forBundleIdentifier: bundleIdentifier) {
                return bundleColor
            }
            fallthrough
        case .youtubeMusic:
            return .accentColor
        }
    }

    private static func brandAccentColor(forBundleIdentifier bundleIdentifier: String) -> Color? {
        switch bundleIdentifier {
        case "com.apple.Music":
            return appleMusicPink
        case "com.spotify.client":
            return spotifyGreen
        case AmazonMusicController.bundleIdentifier:
            return amazonOrange
        case CiderController.bundleIdentifier:
            return .accentColor
        default:
            return nil
        }
    }

    private static let appleMusicPink = Color(red: 0.999, green: 0.171, blue: 0.331)
    private static let spotifyGreen = Color(red: 0.0, green: 0.857, blue: 0.302)
    private static let amazonOrange = Color(red: 1.0, green: 0.6, blue: 0.0)
}

// MARK: - Album Art Flip Helper

private struct AlbumArtFlipModifier: ViewModifier {
    let angle: Double

    func body(content: Content) -> some View {
        content
            .rotation3DEffect(
                .degrees(angle),
                axis: (x: 0, y: 1, z: 0),
                anchor: .center,
                anchorZ: 0,
                perspective: 0.5
            )
            // Counter-rotate the content so the image never appears mirrored.
            // At odd multiples of 180° the 3D rotation mirrors along X;
            // applying an opposite scaleEffect cancels that out.
            .scaleEffect(x: cosineSign(for: angle), y: 1)
    }

    /// Returns +1 when the front face is showing, −1 when the back face is showing.
    private func cosineSign(for degrees: Double) -> CGFloat {
        let cos = Darwin.cos(degrees * .pi / 180)
        // Use a small tolerance to avoid flickering exactly at 90°/270°.
        if cos > 0.001 { return 1 }
        if cos < -0.001 { return -1 }
        return degrees.truncatingRemainder(dividingBy: 360) >= 0 ? -1 : 1
    }
}

extension View {
    func albumArtFlip(angle: Double) -> some View {
        modifier(AlbumArtFlipModifier(angle: angle))
    }
}
