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

import AppKit
import Defaults
import SwiftUI
import Translation

/// The scrolling lyric sheet, shared by the notch tab and the lock screen's
/// immersive player.
///
/// Both need the same three behaviours — highlight the current line, fade the
/// rest by distance, keep the current line centred as playback moves — and the
/// only real difference between them is type size. Kept in one place so the
/// two cannot drift.
struct SyncedLyricsList: View {
    @ObservedObject private var musicManager = MusicManager.shared
    @ObservedObject private var translator = LyricsTranslator.shared
    @Default(.lyricsTranslationEnabled) private var translationEnabled
    @Default(.enableLyrics) private var lyricsEnabled

    /// Lines handed to the session. The Translation framework insists on being
    /// driven from SwiftUI, so the view owns the session and the manager owns
    /// the results.
    @State private var translationOwner = UUID()
    @State private var pendingTranslation: LyricsTranslationCoordinator.Request?
    @State private var translationConfiguration: TranslationSession.Configuration?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var browsing = false
    @State private var hoveredLine: LyricLine.ID?
    @State private var followTask: Task<Void, Never>?

    var currentSize: CGFloat = 15
    var otherSize: CGFloat = 13
    var lineSpacing: CGFloat = 10
    var alignment: HorizontalAlignment = .leading

    /// Fill the available height with as many lines as fit and step through them
    /// in place, instead of scrolling a longer sheet.
    ///
    /// The notch is short enough that a scroll view is mostly chrome — a scroll
    /// position to fight, momentum, and a sheet taller than anything visible.
    /// Fitted mode measures the space, shows exactly the lines that fit, and
    /// keeps the current one in the middle of them.
    var fitted: Bool = false

    /// Fixed number of lines in fitted mode. Without it the count is measured
    /// from the available height.
    var fittedCapacity: Int? = nil

    /// How many already-sung lines to keep above the current one. Defaults to
    /// half the window, i.e. centred. A smaller number weights the view toward
    /// what is coming, which is what you want to read.
    var linesBefore: Int? = nil
    var allowsBrowsing = false

    /// LRCLIB often has only a plain version of a track. Those lyrics are worth
    /// reading, but nothing about them is timed: no line is current and there is
    /// no position to seek to.
    ///
    /// Derived from the lines rather than `MusicManager.lyricsAreSynced`, which
    /// is only set on the fetch path — anything installing lyrics directly, the
    /// snapshot harness included, would otherwise render as untimed whatever its
    /// stamps say. Same rule `applyLyricsToDisplay` uses.
    private var isUnsynced: Bool {
        !musicManager.syncedLyrics.contains { $0.timestamp > 0 }
    }

    private var canSeek: Bool { !isUnsynced && !musicManager.isLiveStream }

    var body: some View {
        content
            .onAppear {
                translator.register(translationOwner) { request in
                    pendingTranslation = request
                    translationConfiguration = request == nil ? nil : TranslationSession.Configuration(
                        source: nil, target: Locale.current.language)
                }
            }
            .onDisappear {
                pendingTranslation = nil
                translationConfiguration = nil
                translator.unregister(translationOwner)
            }
            .translationTask(translationConfiguration) { session in
                guard !Task.isCancelled, let request = pendingTranslation,
                      await MainActor.run(body: { translator.accepts(request, owner: translationOwner) }) else { return }
                do {
                    let requests = request.lines.map {
                        TranslationSession.Request(sourceText: $0)
                    }
                    var pairs: [(source: String, target: String)] = []
                    for try await response in session.translate(batch: requests) {
                        try Task.checkCancellation()
                        pairs.append((response.sourceText, response.targetText))
                    }
                    guard !Task.isCancelled else { return }
                    await MainActor.run { translator.apply(pairs, request: request, owner: translationOwner) }
                } catch {
                    guard !Task.isCancelled else { return }
                    await MainActor.run { translator.failed(request, owner: translationOwner) }
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        if isUnsynced {
            untimed
        } else if allowsBrowsing {
            browsableTimed
        } else if fitted {
            fittedTimed
        } else {
            timed
        }
    }

    private var browsableTimed: some View {
        GeometryReader { geometry in
            let capacity = fittedCapacity ?? 5
            let preferred = Defaults[.lyricsVisibleLines]
            let rows = preferred > 0 ? min(preferred, capacity) : capacity
            let height = min(geometry.size.height,
                             currentSize * 1.25 + CGFloat(rows - 1) * (otherSize * 1.25 + lineSpacing))
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: alignment, spacing: lineSpacing) {
                        ForEach(Array(musicManager.syncedLyrics.enumerated()), id: \.element.id) { index, line in
                            lineView(index: index, line: line) {
                                stopBrowsing()
                                scroll(proxy, to: index, animated: !reduceMotion)
                            }
                            .id(index)
                            .onHover { inside in
                                if inside { hoveredLine = line.id }
                                else if hoveredLine == line.id { hoveredLine = nil }
                            }
                        }
                    }
                    .padding(.vertical, max(0, (height - currentSize) / 2))
                }
                .frame(height: height)
                .mask {
                    LinearGradient(stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: 0.08),
                        .init(color: .black, location: 0.92),
                        .init(color: .clear, location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                }
                .contentShape(Rectangle())
                .background {
                    LyricsScrollObserver {
                        browsing = true
                        followTask?.cancel()
                        followTask = Task { @MainActor in
                            do { try await Task.sleep(for: .seconds(3)) } catch { return }
                            guard !Task.isCancelled else { return }
                            resumeFollowing(proxy)
                        }
                    }
                }
                .onHover { inside in
                    if !inside && browsing { resumeFollowing(proxy) }
                }
                .onAppear { scroll(proxy, to: max(0, musicManager.currentLyricIndex), animated: false) }
                .onChange(of: musicManager.currentLyricIndex) { _, index in
                    guard !browsing else { return }
                    scroll(proxy, to: max(0, index), animated: !reduceMotion)
                }
                .onChange(of: musicManager.syncedLyrics.first?.id) {
                    stopBrowsing()
                    hoveredLine = nil
                    scroll(proxy, to: max(0, musicManager.currentLyricIndex), animated: false)
                }
                .onDisappear {
                    stopBrowsing()
                    hoveredLine = nil
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func stopBrowsing() {
        followTask?.cancel()
        followTask = nil
        browsing = false
    }

    private func resumeFollowing(_ proxy: ScrollViewProxy) {
        stopBrowsing()
        scroll(proxy, to: max(0, musicManager.currentLyricIndex), animated: !reduceMotion)
    }

    /// No scroll view: measure, take the lines that fit, centre the current one.
    private var fittedTimed: some View {
        GeometryReader { geo in
            let rowHeight = currentSize + lineSpacing
            // A fixed line count when the user has asked for one, clamped to
            // what actually fits — asking for ten lines in a space that holds
            // four would just crop them.
            let fits = fittedCapacity ?? max(1, Int(geo.size.height / rowHeight))
            let preferred = Defaults[.lyricsVisibleLines]
            let capacity = preferred > 0 ? min(preferred, fits) : fits
            let window = windowedLines(capacity: capacity, before: linesBefore ?? capacity / 2)

            VStack(alignment: alignment, spacing: lineSpacing) {
                ForEach(window, id: \.index) { entry in
                    lineView(index: entry.index, line: entry.line)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .animation(.easeInOut(duration: 0.3), value: musicManager.currentLyricIndex)
        }
    }

    /// The slice of lines to show, holding the current line as near the middle
    /// as it can while still filling the space at the start and end of a track.
    private func windowedLines(capacity: Int, before: Int) -> [(index: Int, line: LyricLine)] {
        let lines = musicManager.syncedLyrics
        guard !lines.isEmpty else { return [] }

        let current = max(0, musicManager.currentLyricIndex)
        // Clamped rather than offset blindly: near either end, holding the
        // current line at a fixed row would leave blank space while there are
        // still lines to show.
        let start = min(max(0, current - before), max(0, lines.count - capacity))
        let end = min(lines.count, start + capacity)
        return (start..<end).map { (index: $0, line: lines[$0]) }
    }

    private var timed: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: alignment, spacing: lineSpacing) {
                    ForEach(Array(musicManager.syncedLyrics.enumerated()), id: \.element.id) { index, line in
                        lineView(index: index, line: line).id(index)
                    }
                }
                .padding(.horizontal, 4)
                // Slack so the first and last lines can still settle centred.
                .padding(.vertical, 60)
            }
            .onAppear { scroll(proxy, to: musicManager.currentLyricIndex, animated: false) }
            .onChange(of: musicManager.currentLyricIndex) { _, index in
                scroll(proxy, to: index, animated: true)
            }
        }
    }

    /// No highlight, because nothing is current, and no tap-to-seek, because
    /// every line is stamped 0 and a tap would jump to the start of the track.
    private var untimed: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: alignment, spacing: lineSpacing * 0.8) {
                Text("Timing unavailable for this track")
                    .font(.system(size: max(10, otherSize - 3), weight: .medium))
                    .foregroundStyle(.white.opacity(0.4))
                    .padding(.bottom, 2)

                ForEach(musicManager.syncedLyrics) { line in
                    Text(line.text)
                        .font(.system(size: otherSize))
                        .foregroundStyle(.white.opacity(0.7))
                        .frame(maxWidth: .infinity, alignment: alignment == .center ? .center : .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 8)
        }
    }

    @ViewBuilder
    private func lineView(index: Int, line: LyricLine, didSeek: @escaping () -> Void = {}) -> some View {
        let isCurrent = index == musicManager.currentLyricIndex
        let distance = abs(index - musicManager.currentLyricIndex)
        let opacity = opacity(distance: distance, isCurrent: isCurrent)
        let isHovered = allowsBrowsing && canSeek && hoveredLine == line.id

        Text(line.text)
            .font(.system(size: isCurrent ? currentSize : otherSize,
                          weight: isCurrent ? .semibold : .regular))
            .foregroundStyle(.white.opacity(isHovered ? min(1, opacity + 0.18) : opacity))
            .frame(maxWidth: .infinity, alignment: alignment == .center ? .center : .leading)
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(Rectangle())
            .onTapGesture {
                guard canSeek else { return }
                musicManager.seek(to: line.timestamp)
                didSeek()
            }
            .animation(.easeInOut(duration: 0.28), value: isCurrent)
            .overlay(alignment: .bottomLeading) {
                // Only under the current line: a translation under every line
                // doubles the height of the sheet and buries the thing you are
                // actually reading.
                if isCurrent, lyricsEnabled, translationEnabled, let translated = translator.translations[line.text] {
                    Text(translated)
                        .font(.system(size: otherSize * 0.85))
                        .foregroundStyle(.white.opacity(0.55))
                        .fixedSize(horizontal: false, vertical: true)
                        .offset(y: otherSize * 1.35)
                        .transition(.opacity)
                }
            }
    }

    private func opacity(distance: Int, isCurrent: Bool) -> Double {
        if isCurrent { return 1 }
        // Before the first line is reached nothing is current, and the whole
        // sheet would otherwise render at the dimmest step.
        if musicManager.currentLyricIndex < 0 { return 0.55 }
        switch distance {
        case 1: return 0.5
        case 2: return 0.34
        default: return 0.22
        }
    }

    private func scroll(_ proxy: ScrollViewProxy, to index: Int, animated: Bool) {
        guard index >= 0, index < musicManager.syncedLyrics.count else { return }
        if animated {
            withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(index, anchor: .center) }
        } else {
            proxy.scrollTo(index, anchor: .center)
        }
    }
}

/// Observes both wheel and trackpad events before the native scroll view consumes them.
private struct LyricsScrollObserver: NSViewRepresentable {
    var onScroll: () -> Void

    func makeNSView(context: Context) -> ScrollObserverView { ScrollObserverView() }

    func updateNSView(_ view: ScrollObserverView, context: Context) {
        view.onScroll = onScroll
    }

    final class ScrollObserverView: NSView {
        var onScroll: (() -> Void)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                MainActor.assumeIsolated {
                    if let self, let window = self.window, event.window === window,
                       event.scrollingDeltaY != 0,
                       self.bounds.contains(self.convert(event.locationInWindow, from: nil)) {
                        self.onScroll?()
                    }
                }
                return event
            }
        }
    }
}
