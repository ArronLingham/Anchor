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
import CoreGraphics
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
final class DesktopFullScreenController: NSObject {
    static let shared = DesktopFullScreenController()

    private var window: NSWindow?
    private var screenObserver: NSObjectProtocol?
    private var preferredDisplay: String?
    private var currentDisplay: String?

    private override init() {}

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
        let displays = availableDisplays()
        guard let screen = displays.first(where: { $0.id == preferredDisplay })?.screen
            ?? PlayerWindowManager.shared.currentScreen ?? NSScreen.main ?? NSScreen.screens.first else { return }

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
        created.onContextMenu = { [weak self] event in self?.showMenu(for: event) }
        created.isReleasedWhenClosed = false
        created.setFrame(screen.frame, display: true)
        AnchorApplicationPresentation.shared.register(created)
        NSApp.addWindowsItem(created, title: created.title, filename: false)
        NSApp.activate(ignoringOtherApps: true)
        created.makeKeyAndOrderFront(nil)
        window = created
        currentDisplay = Display(screen)?.id
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.resizeForDisplayChanges() }
        }
    }

    func close() {
        guard let window else { return }
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        NSApp.removeWindowsItem(window)
        window.orderOut(nil)
        AnchorApplicationPresentation.shared.unregister(window)
        self.window = nil
        currentDisplay = nil
    }

    func sendBehind() {
        guard let window else { return }
        window.orderBack(nil)
        if window.isKeyWindow { NSApp.deactivate() }
    }

    private struct Display {
        let id: String
        let screen: NSScreen
        let builtIn: Bool

        init?(_ screen: NSScreen) {
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return nil
            }
            let displayID = number.uint32Value
            let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue()
            id = uuid.map { CFUUIDCreateString(nil, $0) as String } ?? String(displayID)
            self.screen = screen
            builtIn = CGDisplayIsBuiltin(displayID) != 0
        }
    }

    private func availableDisplays() -> [Display] {
        NSScreen.screens.compactMap(Display.init)
    }

    private func resizeForDisplayChanges() {
        let displays = availableDisplays()
        guard let destination = displays.first(where: { $0.id == preferredDisplay })
            ?? displays.first(where: { $0.id == currentDisplay })
            ?? displays.first(where: \.builtIn) ?? displays.first else { return }
        move(to: destination)
    }

    private func move(to display: Display) {
        guard let window else { return }
        currentDisplay = display.id
        if window.frame != display.screen.frame {
            window.setFrame(display.screen.frame, display: true)
        }
    }

    private func showMenu(for event: NSEvent) {
        guard let window, let content = window.contentView else { return }
        let menu = NSMenu()
        let moveItem = NSMenuItem(title: String(localized: "Move to Display"), action: nil, keyEquivalent: "")
        let displaysMenu = NSMenu()
        let displays = availableDisplays()
        let selected = window.screen.flatMap(Display.init)?.id ?? currentDisplay
        let repeatedNames = Dictionary(grouping: displays.filter { !$0.builtIn }, by: { $0.screen.localizedName })
        for display in displays.filter(\.builtIn) + displays.filter({ !$0.builtIn }) {
            let name = display.screen.localizedName
            let title: String
            if display.builtIn {
                title = String(localized: "Built-in Display")
            } else if let matching = repeatedNames[name], matching.count > 1,
                      let position = matching.firstIndex(where: { $0.id == display.id }) {
                title = String(localized: "\(name) (\(position + 1))")
            } else {
                title = name
            }
            let item = NSMenuItem(title: title, action: #selector(selectDisplay(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = display.id
            item.state = selected == display.id ? .on : .off
            displaysMenu.addItem(item)
        }
        moveItem.submenu = displaysMenu
        menu.addItem(moveItem)
        menu.addItem(.separator())
        addToggle(String(localized: "Show Lyrics"), checked: DesktopFullScreenAppearance.lyricsEnabled,
                  action: #selector(toggleLyrics), to: menu)
        addToggle(String(localized: "Show Time"), checked: Defaults[.desktopFullShowTime],
                  action: #selector(toggleTime), to: menu)
        addToggle(String(localized: "Show Date"), checked: Defaults[.desktopFullShowDate],
                  action: #selector(toggleDate), to: menu)
        NSMenu.popUpContextMenu(menu, with: event, for: content)
    }

    private func addToggle(_ title: String, checked: Bool, action: Selector, to menu: NSMenu) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.state = checked ? .on : .off
        menu.addItem(item)
    }

    @objc private func selectDisplay(_ item: NSMenuItem) {
        guard let id = item.representedObject as? String,
              let display = availableDisplays().first(where: { $0.id == id }) else { return }
        preferredDisplay = id
        move(to: display)
    }

    @objc private func toggleLyrics() {
        let enabled = !DesktopFullScreenAppearance.lyricsEnabled
        Defaults[.desktopFullShowLyrics] = enabled
        guard enabled else { return }
        if !Defaults[.enableLyrics] {
            // An explicit show request opts in to the shared lookup, as the other player controls do.
            Defaults[.enableLyrics] = true
        } else if MusicManager.shared.syncedLyrics.isEmpty {
            MusicManager.shared.fetchLyrics()
        }
    }

    @objc private func toggleTime() { Defaults[.desktopFullShowTime].toggle() }
    @objc private func toggleDate() { Defaults[.desktopFullShowDate].toggle() }
}

private final class KeyableWindow: NSWindow {
    var onMouseMove: (NSEvent) -> Void = { _ in }
    var onClose: () -> Void = {}
    var onContextMenu: (NSEvent) -> Void = { _ in }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .rightMouseDown ||
            (event.type == .leftMouseDown && event.modifierFlags.contains(.control)) {
            onContextMenu(event)
            return
        }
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

private extension Defaults.Keys {
    static let desktopFullShowLyrics = Key<Bool?>("anchorDesktopFullShowLyrics", default: nil)
    static let desktopFullShowTime = Key<Bool>("anchorDesktopFullShowTime", default: false)
    static let desktopFullShowDate = Key<Bool>("anchorDesktopFullShowDate", default: false)
}

@MainActor
private enum DesktopFullScreenAppearance {
    static var lyricsEnabled: Bool {
        Defaults[.enableLyrics] && (Defaults[.desktopFullShowLyrics] ?? MusicManager.shared.showLyrics)
    }
}

private struct DesktopFullScreenView: View {
    @ObservedObject var transport: FullScreenTransport
    @ObservedObject private var music = MusicManager.shared
    @Default(.playerLayouts) private var layouts
    @Default(.enableLyrics) private var enableLyrics
    @Default(.desktopFullShowLyrics) private var showLyrics
    @Default(.desktopFullShowTime) private var showTime
    @Default(.desktopFullShowDate) private var showDate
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
        let lyricsVisible = enableLyrics && (showLyrics ?? music.showLyrics) && !music.syncedLyrics.isEmpty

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
                    lyricsVisible: lyricsVisible)
                let solved = GridSolver.solveFullscreen(layout: layout, available: geo.size, hovering: false)
                let lyrics = solved.elements.first {
                    $0.placement.element == .lyrics && $0.placement.colSpan >= 2
                }
                ZStack(alignment: .topLeading) {
                    ForEach(solved.elements.filter {
                        $0.placement.element == .artwork ||
                            ($0.placement.element == .lyrics && $0.placement.colSpan >= 2)
                    }, id: \.placement.id) { item in
                        PlayerElementView(placement: item.placement, style: style,
                                          data: data, actions: actions, allowsLyricBrowsing: true)
                            .padding(.top, item.placement.id == lyrics?.placement.id ? clockInset : 0)
                            .frame(width: item.frame.width, height: item.frame.height)
                            .offset(x: item.frame.minX, y: item.frame.minY)
                            .allowsHitTesting(item.placement.element == .lyrics)
                    }
                    if showTime || showDate {
                        if let lyrics {
                            clock(alignment: .center)
                                .frame(width: lyrics.frame.width)
                                .offset(x: lyrics.frame.minX, y: lyrics.frame.minY + 8)
                        } else {
                            clock(alignment: .trailing)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                                .padding(.top, 12)
                        }
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: lyricsVisible)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: showTime)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: showDate)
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
