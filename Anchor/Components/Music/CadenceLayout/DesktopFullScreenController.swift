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
import Defaults
import SwiftUI

/// The desktop player's full-screen view, opened by clicking its artwork.
///
/// Its own surface (`.desktopFull`) with its own layout. Sharing `.lockFull`'s
/// would be the exact mistake this project's four-surfaces rule exists to
/// prevent: a change to the lock screen would silently move an element here.
///
/// Deliberately an ordinary window, not the lock screen's shielded panel. This
/// one runs while the user is logged in and must behave like an app window —
/// Escape closes it, it takes key focus, and it appears in the window list.
@MainActor
final class DesktopFullScreenController {
    static let shared = DesktopFullScreenController()

    private var window: NSWindow?

    private init() {}

    var isOpen: Bool { window != nil }

    func toggle() { window?.isKeyWindow == true ? close() : open() }

    func open() {
        if let window {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        // The screen the player is on, not `NSScreen.main` — "the screen with
        // the key window" is the wrong answer when the click came from a
        // non-activating panel that cannot become key.
        let screen =
            PlayerWindowManager.shared.currentScreen ?? NSScreen.main ?? NSScreen.screens[0]

        let transport = FullScreenTransport()
        let host = NSHostingView(rootView: DesktopFullScreenView(transport: transport))
        let created = KeyableWindow(
            contentRect: screen.frame,
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered, defer: false)
        created.contentView = host
        created.isOpaque = false
        created.backgroundColor = .clear
        created.hasShadow = false
        created.level = .normal
        created.title = "Anchor Full-Screen Player"
        created.acceptsMouseMovedEvents = true
        created.onMouseMove = { transport.move($0) }
        created.onClose = { [weak self] in self?.close() }
        created.isReleasedWhenClosed = false
        created.setFrame(screen.frame, display: true)
        AnchorApplicationPresentation.shared.register(created)
        NSApp.addWindowsItem(created, title: created.title, filename: false)
        NSApp.activate(ignoringOtherApps: true)
        created.makeKeyAndOrderFront(nil)
        window = created
    }

    func close() {
        guard let window else { return }
        NSApp.removeWindowsItem(window)
        window.orderOut(nil)
        AnchorApplicationPresentation.shared.unregister(window)
        self.window = nil
    }

    func sendBehind() {
        guard let window else { return }
        window.orderBack(nil)
        if window.isKeyWindow { NSApp.deactivate() }
    }
}

private final class KeyableWindow: NSWindow {
    var onMouseMove: (NSEvent) -> Void = { _ in }
    var onClose: () -> Void = {}
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .mouseMoved { onMouseMove(event) }
        if event.type == .keyDown, event.keyCode == 53 {
            onClose()
            return
        }
        super.sendEvent(event)
    }

    override func performClose(_ sender: Any?) { onClose() }
}

@MainActor
private final class FullScreenTransport: ObservableObject {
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

private struct DesktopFullScreenView: View {
    @ObservedObject var transport: FullScreenTransport
    @ObservedObject private var music = MusicManager.shared
    @Default(.playerLayouts) private var layouts
    @Default(.enableLyrics) private var enableLyrics
    @Default(.sliderColor) private var sliderColour
    @Default(.accentColor) private var accentColour
    @Default(.lockFullBackground) private var background
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let data = PlayerSnapshot.live(music)
        let actions = PlayerActions.live(music)
        var style = SurfaceStyle.forSurface(
            .desktopFull, albumColor: music.avgColor, tinted: false,
            scale: layouts.desktopFull.geometry.contentScale,
            sliderColor: sliderColour, accentColor: accentColour)
        let _ = style.emphasizesPlayButton = false

        ZStack(alignment: .bottom) {
            PlayerFullscreenBackdrop(
                background: background,
                artwork: music.hasActiveSession ? music.albumArt : nil,
                albumColor: music.avgColor)
                .overlay {
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture(count: 2) { DesktopFullScreenController.shared.sendBehind() }
                }

            GeometryReader { geo in
                let layout = GridSolver.fullscreenLayout(layouts.desktopFull,
                    lyricsVisible: enableLyrics && music.showLyrics && !music.syncedLyrics.isEmpty)
                let solved = GridSolver.solveFullscreen(layout: layout, available: geo.size, hovering: false)
                ZStack(alignment: .topLeading) {
                    ForEach(solved.elements.filter {
                        $0.placement.element == .artwork ||
                            ($0.placement.element == .lyrics && $0.placement.colSpan >= 2)
                    }, id: \.placement.id) { item in
                        PlayerElementView(placement: item.placement, style: style,
                                          data: data, actions: actions)
                            .frame(width: item.frame.width, height: item.frame.height)
                            .offset(x: item.frame.minX, y: item.frame.minY)
                            .allowsHitTesting(item.placement.element == .lyrics)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            }
            .padding(40)

            VStack(spacing: 4) {
                element(.title, style: style, data: data, actions: actions)
                    .allowsHitTesting(false)
                element(.artist, style: style, data: data, actions: actions)
                    .allowsHitTesting(false)
                HStack(spacing: 20) {
                    ForEach([PlayerElement.previous, .playPause, .next], id: \.self) { control in
                        element(control, style: style, data: data, actions: actions)
                            .frame(width: 44, height: 36)
                    }
                }
                .onHover(perform: transport.hover)
                .opacity(transport.visible ? 1 : 0)
                .allowsHitTesting(transport.visible)
                .accessibilityHidden(!transport.visible)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: transport.visible)

                element(.progressBar, style: style, data: data, actions: actions)
                    .frame(height: 24)
            }
            .padding(.horizontal, 40)
            .padding(.bottom, 8)
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.28), value: music.avgColor)
        .anchorTheme()
    }

    private func element(_ element: PlayerElement, style: SurfaceStyle, data: PlayerSnapshot,
                         actions: PlayerActions) -> some View {
        PlayerElementView(placement: ElementPlacement(element: element, col: 0, row: 0, colSpan: 1),
                          style: style, data: data, actions: actions)
    }
}

enum LockFullBackground: String, Codable, CaseIterable, Defaults.Serializable {
    case blurredArtwork
    case albumColour
}
