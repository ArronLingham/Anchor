// SPDX-License-Identifier: GPL-3.0-or-later

struct NotchTrackNotice {
    static let duration = 4
    enum Change { case show, hide, unchanged }

    private struct Track {
        let player: String
        let title: String
        let artist: String
        var identifier: String?

        func differs(from previous: Self) -> Bool {
            if player != previous.player { return true }
            if let identifier, let oldIdentifier = previous.identifier {
                return identifier != oldIdentifier
            }
            return title != previous.title
                || (!artist.isEmpty && !previous.artist.isEmpty && artist != previous.artist)
        }
    }

    private var playingTrack: Track?

    mutating func update(_ state: PlaybackState) -> Change {
        guard state.isPlaying, !state.title.isEmpty else {
            guard playingTrack != nil else { return .unchanged }
            playingTrack = nil
            return .hide
        }
        var next = Track(player: state.bundleIdentifier, title: state.title, artist: state.artist,
                         identifier: state.contentIdentifier.flatMap { $0.isEmpty ? nil : $0 })
        let changed = playingTrack.map { next.differs(from: $0) } ?? true
        if !changed, next.identifier == nil { next.identifier = playingTrack?.identifier }
        playingTrack = next
        return changed ? .show : .unchanged
    }
}
