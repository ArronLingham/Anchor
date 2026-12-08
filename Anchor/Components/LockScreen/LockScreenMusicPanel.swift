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

import SwiftUI
import AnchorUtilities
import Defaults

/// Compact transport for the existing lock-screen window. Expansion mounts the
/// same full-screen player as the unlocked desktop window.
struct LockScreenMusicPanel: View {
    static let collapsedHeight: CGFloat = 144
    static let defaultCollapsedWidth: CGFloat = 420
    static var collapsedSize: CGSize {
        CGSize(width: CGFloat(Defaults[.lockScreenMusicPanelWidth]), height: collapsedHeight)
    }

    @ObservedObject private var animator: LockScreenPanelAnimator
    @ObservedObject private var music = MusicManager.shared
    @State private var showsOutput = false
    @State private var position: Double = 0
    @State private var scrubbing = false
    @State private var lastDragged = Date.distantPast
    @Default(.lockScreenGlassStyle) private var glassStyle
    @Default(.lockScreenGlassCustomizationMode) private var glassMode
    @Default(.lockScreenMusicLiquidGlassVariant) private var glassVariant
    @Default(.lockScreenPanelUsesBlur) private var usesBlur
    @Default(.lockScreenPanelShowsBorder) private var showsBorder
    @Default(.lockScreenMusicUsesEnhancedLiquidBorder) private var enhancedBorder
    @Default(.lockScreenShowAppIcon) private var showsAppIcon
    @Default(.lockScreenMusicAlbumParallaxEnabled) private var parallaxEnabled
    @Default(.showMediaOutputControl) private var showsOutputControl
    @Default(.useMusicVisualizer) private var showsVisualizer
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private let cornerRadius: CGFloat = 24
    private let outputHeight: CGFloat = 98

    init(animator: LockScreenPanelAnimator) {
        self.animator = animator
    }

    var body: some View {
        Group {
            if !music.hasActiveSession {
                Color.clear
            } else if animator.isImmersive {
                FullScreenMusicPlayer(transport: animator.transport,
                    onBackgroundDoubleClick: { setFullScreen(false) },
                    onReturnToCompact: { setFullScreen(false) })
                    .onExitCommand { setFullScreen(false) }
            } else {
                compact
            }
        }
        .frame(width: animator.contentSize.width, height: animator.contentSize.height)
        .opacity(animator.isPresented ? 1 : 0)
        .environment(\.airPlayContainingPresentation, animator.airPlayScope)
        .anchorTheme()
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.20), value: animator.isPresented)
    }

    private var compact: some View {
        VStack(spacing: 7) {
            HStack(spacing: 10) {
                artwork
                VStack(alignment: .leading, spacing: 2) {
                    Text(music.songTitle).font(.system(size: 13, weight: .semibold))
                    Text(music.artistName).font(.system(size: 11)).foregroundStyle(.white.opacity(0.74))
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                if showsVisualizer && animator.isPresented {
                    AudioVisualizerView(isPlaying: .constant(music.isPlaying))
                        .frame(width: 24, height: 13)
                        .foregroundStyle(.white.opacity(0.70))
                        .accessibilityHidden(true)
                }
                control("arrow.up.left.and.arrow.down.right", label: "Open full-screen player", size: 12) {
                    setFullScreen(true)
                }
            }
            progress
            ZStack(alignment: .trailing) {
                HStack(spacing: 16) {
                    control("backward.fill", label: "Previous song", action: music.previousTrack)
                    control(music.isPlaying ? "pause.fill" : "play.fill",
                            label: music.isPlaying ? "Pause" : "Play", size: 19, action: music.playPause)
                    control("forward.fill", label: "Next song", action: music.nextTrack)
                }
                .frame(maxWidth: .infinity)
                if showsOutputControl {
                    control("airplayaudio", label: "Audio output") { setOutputVisible(!showsOutput) }
                        .opacity(showsOutput ? 1 : 0.75)
                }
            }
            if showsOutput && animator.isPresented {
                LockScreenAudioOutput()
                    .frame(height: outputHeight - 7)
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .foregroundStyle(.white)
        .background { glass }
        .clipShape(AnchorCorners.rectangle(cornerRadius: cornerRadius))
        .overlay {
            if showsBorder {
                AnchorCorners.rectangle(cornerRadius: cornerRadius)
                    .anchorStrokeBorder(.white.opacity(enhancedBorder && glassMode == .customLiquid ? 0.40 : 0.20), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .environment(\.colorScheme, .dark)
        .onAppear { position = music.estimatedPlaybackPosition() }
        .onChange(of: music.songTitle) { _, _ in
            scrubbing = false
            lastDragged = .distantPast
            position = music.estimatedPlaybackPosition()
        }
        .onChange(of: showsOutputControl) { _, enabled in
            if !enabled { setOutputVisible(false) }
        }
        .onChange(of: animator.isPresented) { _, presented in
            if !presented { showsOutput = false }
        }
    }

    private var artwork: some View {
        Button { setFullScreen(true) } label: {
            Image(nsImage: music.albumArt)
                .resizable()
                .scaledToFill()
                .frame(width: 47, height: 47)
                .clipShape(AnchorCorners.rectangle(cornerRadius: 9))
                .parallax3D(enableOverride: parallaxEnabled && !reduceMotion, suspended: !animator.isPresented)
                .overlay(alignment: .bottomTrailing) {
                    if showsAppIcon, let identifier = music.bundleIdentifier,
                       let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                            .resizable().frame(width: 15, height: 15)
                            .accessibilityHidden(true)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open full-screen player from album art")
    }

    private var progress: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 15.0,
                                 paused: !animator.isPresented || !music.isPlaying || music.isLiveStream || music.playbackRate <= 0)) { context in
            MusicSliderView(sliderValue: $position, duration: .constant(music.songDuration),
                lastDragged: $lastDragged, color: music.avgColor, dragging: $scrubbing,
                currentDate: context.date, timestampDate: music.timestampDate, elapsedTime: music.elapsedTime,
                playbackRate: music.playbackRate, isPlaying: music.isPlaying, isLiveStream: music.isLiveStream,
                onValueChange: { music.seek(to: $0) }, labelLayout: .inline, trailingLabel: .remaining,
                restingTrackHeight: 4, draggingTrackHeight: 7)
        }
    }

    @ViewBuilder private var glass: some View {
        let shape = AnchorCorners.rectangle(cornerRadius: cornerRadius)
        if reduceTransparency {
            shape.fill(AnchorPalette.charcoal)
        } else if glassMode == .customLiquid {
            LiquidGlassBackground(variant: glassVariant, cornerRadius: cornerRadius) {
                Color.black.opacity(0.18)
            }
        } else if #available(macOS 26.0, *), glassStyle == .liquid {
            Color.clear.glassEffect(.regular.tint(.black.opacity(0.22)), in: shape)
        } else if usesBlur {
            shape.fill(.ultraThinMaterial)
                .overlay { shape.fill(.black.opacity(0.24)) }
        } else {
            shape.fill(.black.opacity(0.70))
        }
    }

    private func control(_ symbol: String, label: LocalizedStringKey, size: CGFloat = 15,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .frame(width: 30, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
    }

    private func setOutputVisible(_ visible: Bool) {
        showsOutput = visible
        LockScreenPanelManager.shared.updatePanelSize(additionalHeight: visible ? outputHeight : 0)
    }

    private func setFullScreen(_ fullScreen: Bool) {
        showsOutput = false
        LockScreenPanelManager.shared.updatePanelSize(immersive: fullScreen)
    }
}

/// Keep device controls within the existing lock-screen window so a route
/// picker doesn't rely on making an auxiliary window key over authentication.
private struct LockScreenAudioOutput: View {
    @ObservedObject private var routes = AudioRouteManager.shared
    @ObservedObject private var airPlay = AppleMusicAirPlayManager.shared
    @ObservedObject private var music = MusicManager.shared
    @StateObject private var volume = MediaOutputVolumeViewModel()
    @State private var airPlayOwner: AirPlayPresentation?
    @State private var outputPage = OutputPage.thisMac
    @Default(.lockScreenMusicMergedAirPlayOutput) private var mergesOutputs

    private enum OutputPage: Hashable { case thisMac, airPlay }
    private var isAppleMusic: Bool { music.bundleIdentifier == "com.apple.Music" }
    private var showsAirPlay: Bool { isAppleMusic && (mergesOutputs || outputPage == .airPlay) }
    private var showsSystemRoutes: Bool { !isAppleMusic || mergesOutputs || outputPage == .thisMac }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Slider(value: Binding(get: { volume.level }, set: { volume.setVolume($0) }), in: 0...1) {
                Label("Output volume", systemImage: "speaker.wave.2")
            }
            .controlSize(.small)
            .tint(.white)
            if isAppleMusic && !mergesOutputs {
                Picker("Audio output source", selection: $outputPage) {
                    Text("This Mac").tag(OutputPage.thisMac)
                    Text("AirPlay").tag(OutputPage.airPlay)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 7) {
                    if showsAirPlay {
                        ForEach(airPlay.devices) { device in
                            Button {
                                guard let airPlayOwner else { return }
                                Task { await airPlay.toggleDevice(device, for: airPlayOwner) }
                            } label: {
                                Label(device.name, systemImage: device.isSelected ? "checkmark" : device.iconName)
                            }
                        }
                    }
                    if showsSystemRoutes {
                        ForEach(routes.devices) { device in
                            Button { routes.select(device: device) } label: {
                                Label(device.name, systemImage: routes.activeDevice?.id == device.id ? "checkmark" : device.iconName)
                            }
                        }
                    }
                }
                .font(.caption)
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(8)
        .background(.black.opacity(0.30), in: AnchorCorners.rectangle(cornerRadius: 10))
        .airPlayPresentation($airPlayOwner, enabled: showsAirPlay)
        .onAppear { routes.refreshDevices() }
    }
}
