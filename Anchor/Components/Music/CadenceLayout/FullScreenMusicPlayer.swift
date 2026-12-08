/*
 * Cadence
 * Copyright (C) 2026 Cadence Contributors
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
import AnchorUtilities
import Defaults
import SwiftUI

@MainActor
final class FullScreenTransport: ObservableObject {
    @Published private(set) var visible = false
    private var shake = FullScreenMouseShake()
    private var hovering = false
    private var dismissal: Task<Void, Never>?

    func move(_ event: NSEvent) {
        if shake.update(x: event.deltaX, y: event.deltaY, at: event.timestamp) {
            visible = true
            dismissal?.cancel()
            dismissal = nil
            scheduleDismissal()
        }
    }

    func reset() {
        dismissal?.cancel()
        dismissal = nil
        visible = false
        hovering = false
        shake = FullScreenMouseShake()
    }

    func hover(_ inside: Bool) {
        hovering = inside
        dismissal?.cancel()
        dismissal = nil
        if !inside && visible { scheduleDismissal() }
    }

    private func scheduleDismissal() {
        guard !hovering else { return }
        dismissal = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.visible = false
            self?.dismissal = nil
        }
    }
}

extension Defaults.Keys {
    static let desktopFullShowLyrics = Key<Bool?>("anchorDesktopFullShowLyrics", default: nil)
    static let desktopFullShowTime = Key<Bool>("anchorDesktopFullShowTime", default: false)
    static let desktopFullShowDate = Key<Bool>("anchorDesktopFullShowDate", default: false)
    static let fullScreenShowsArtworkBackground = Key<Bool>("anchorFullScreenShowsArtworkBackground", default: true)
}

@MainActor
enum FullScreenPlayerAppearance {
    static var lyricsEnabled: Bool {
        Defaults[.enableLyrics] && (Defaults[.desktopFullShowLyrics] ?? MusicManager.shared.showLyrics)
    }

    static func toggleLyrics() { setLyrics(!lyricsEnabled) }

    static func setLyrics(_ enabled: Bool) {
        Defaults[.desktopFullShowLyrics] = enabled
        guard enabled else { return }
        if !Defaults[.enableLyrics] {
            Defaults[.enableLyrics] = true
        } else if MusicManager.shared.syncedLyrics.isEmpty {
            MusicManager.shared.fetchLyrics()
        }
    }

}

/// Shared by the desktop window and the existing lock-screen host.
struct FullScreenMusicPlayer: View {
    @ObservedObject var transport: FullScreenTransport
    var onBackgroundDoubleClick: () -> Void
    var onReturnToCompact: (() -> Void)? = nil
    @ObservedObject private var music = MusicManager.shared
    @Default(.enableLyrics) private var enableLyrics
    @Default(.desktopFullShowLyrics) private var showLyrics
    @Default(.desktopFullShowTime) private var showTime
    @Default(.desktopFullShowDate) private var showDate
    @Default(.fullScreenShowsArtworkBackground) private var showsArtworkBackground
    @Default(.sliderColor) private var sliderColour
    @Default(.accentColor) private var accentColour
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var progressColor: Color {
        switch sliderColour {
        case .white: return .white
        case .albumArt: return Color(nsColor: MusicArtworkColor.vivid(music.avgColor))
        case .accent: return accentColour
        }
    }

    var body: some View {
        let lyricsVisible = enableLyrics && (showLyrics ?? music.showLyrics) && !music.syncedLyrics.isEmpty
        let artwork = music.albumArt
        let hasCover = music.hasActiveSession && artwork !== defaultImage && !music.usingAppIconForArtwork

        ZStack(alignment: .bottom) {
            PlayerFullscreenBackdrop(artwork: showsArtworkBackground && hasCover ? artwork : nil)
                .overlay {
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture(count: 2, perform: onBackgroundDoubleClick)
                }

            GeometryReader { geometry in
                let frames = FullScreenPlayerLayout.frames(in: geometry.size, lyricsVisible: lyricsVisible)
                cover(artwork, side: frames.artwork.width)
                    .position(x: frames.artwork.midX, y: frames.artwork.midY)
                    .allowsHitTesting(false)
                if let lyrics = frames.lyrics {
                    SyncedLyricsList(currentSize: 24, otherSize: 19.2, lineSpacing: 16,
                                     fitted: true, fittedCapacity: 5, linesBefore: 1, allowsBrowsing: true)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.top, clockInset)
                        .frame(width: lyrics.width, height: lyrics.height)
                        .position(x: lyrics.midX, y: lyrics.midY)
                    if showTime || showDate {
                        clock(alignment: .center)
                            .frame(width: lyrics.width)
                            .offset(x: lyrics.minX, y: lyrics.minY + 8)
                    }
                } else if showTime || showDate {
                    clock(alignment: .trailing)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(.top, 12)
                }
            }
            .padding(40)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: lyricsVisible)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: showTime)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: showDate)

            VStack(spacing: 4) {
                Text(music.hasActiveSession ? music.songTitle : String(localized: "Nothing playing"))
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(music.hasActiveSession ? AnchorDesign.text : AnchorDesign.muted)
                    .allowsHitTesting(false)
                Text(music.hasActiveSession ? music.artistName : "")
                    .font(.system(size: 19.2))
                    .foregroundStyle(AnchorDesign.muted)
                    .allowsHitTesting(false)
                HStack(spacing: 20) {
                    control("backward.end.fill", label: "Previous track", action: music.previousTrack)
                    control(music.isPlaying ? "pause.fill" : "play.fill",
                            label: music.isPlaying ? "Pause" : "Play", action: music.playPause)
                    control("forward.end.fill", label: "Next track", action: music.nextTrack)
                }
                .onHover(perform: transport.hover)
                .opacity(transport.visible ? 1 : 0)
                .allowsHitTesting(transport.visible)
                .accessibilityHidden(!transport.visible)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: transport.visible)

                FullScreenProgressBar(music: music, progressColor: progressColor)
                    .frame(height: 24)
            }
            .lineLimit(1)
            .padding(.horizontal, 40)
            .padding(.bottom, 8)
        }
        .overlay(alignment: .topLeading) {
            if let onReturnToCompact {
                Button(action: onReturnToCompact) {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .font(.system(size: 14, weight: .medium))
                        .frame(width: 36, height: 36)
                        .background(.black.opacity(0.42), in: Circle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white)
                .accessibilityLabel("Return to compact player")
                .help("Return to compact player")
                .padding(14)
            }
        }
        .ignoresSafeArea()
        .anchorTheme()
        .onDisappear { transport.reset() }
    }

    private func cover(_ artwork: NSImage, side: CGFloat) -> some View {
        let shape = AnchorCorners.rectangle(cornerRadius: min(24, side * 0.12))
        return Group {
            if music.hasActiveSession && artwork !== defaultImage {
                Image(nsImage: artwork).resizable().scaledToFill()
            } else {
                shape.fill(.white.opacity(0.08))
                    .overlay {
                        Image(systemName: "music.note")
                            .font(.system(size: max(1, side * 0.24), weight: .light))
                            .foregroundStyle(.white.opacity(0.25))
                    }
            }
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        .overlay { shape.anchorStrokeBorder(AnchorDesign.edge, lineWidth: 1) }
        .accessibilityLabel("Album artwork")
    }

    private func control(_ symbol: String, label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 20.8, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
    }

    private var clockInset: CGFloat {
        switch (showTime, showDate) {
        case (true, true): 96
        case (true, false): 72
        case (false, true): 40
        case (false, false): 0
        }
    }

    private func clock(alignment: HorizontalAlignment) -> some View {
        TimelineView(.everyMinute) { context in
            VStack(alignment: alignment, spacing: 4) {
                if showTime {
                    Text(context.date, format: .dateTime.hour().minute())
                        .font(.system(size: 44, weight: .light))
                        .foregroundStyle(AnchorDesign.text)
                }
                if showDate {
                    Text(context.date, format: .dateTime.weekday(.wide).month(.wide).day())
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(AnchorDesign.muted)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .shadow(color: .black.opacity(0.55), radius: 4, y: 1)
        }
        .allowsHitTesting(false)
    }

}

private struct FullScreenProgressBar: View {
    let music: MusicManager
    let progressColor: Color
    @State private var scrubFraction: CGFloat?

    private var canSeek: Bool { music.hasActiveSession && !music.isLiveStream && music.songDuration.isFinite && music.songDuration > 0 }

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.25, paused: !music.isPlaying || !canSeek)) { context in
            GeometryReader { geometry in
                let elapsed = canSeek ? music.estimatedPlaybackPosition(at: context.date) : 0
                let fraction = canSeek && elapsed.isFinite ? min(max(elapsed / music.songDuration, 0), 1) : 0
                let playedWidth = geometry.size.width * (scrubFraction ?? fraction)
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.25))
                    Capsule().fill(progressColor).frame(width: playedWidth)
                    if scrubFraction != nil {
                        Circle().fill(progressColor)
                            .frame(width: 9, height: 9)
                            .offset(x: max(0, min(playedWidth - 4.5, geometry.size.width - 9)))
                    }
                }
                .frame(height: 4)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard canSeek else { return }
                        scrubFraction = min(max(value.location.x / max(1, geometry.size.width), 0), 1)
                    }
                    .onEnded { value in
                        guard canSeek, scrubFraction != nil else { return }
                        scrubFraction = nil
                        let fraction = min(max(value.location.x / max(1, geometry.size.width), 0), 1)
                        music.seek(to: music.songDuration * fraction)
                    })
                .accessibilityElement()
                .accessibilityLabel("Playback progress")
                .accessibilityValue(Text(fraction.formatted(.percent.precision(.fractionLength(0)))))
                .accessibilityAdjustableAction { direction in
                    guard canSeek else { return }
                    switch direction {
                    case .increment: music.seek(by: 5)
                    case .decrement: music.seek(by: -5)
                    @unknown default: break
                    }
                }
            }
        }
        .onChange(of: music.songTitle) { _, _ in scrubFraction = nil }
        .onChange(of: canSeek) { _, _ in scrubFraction = nil }
    }
}
