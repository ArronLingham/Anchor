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
import Combine
import Defaults
import SwiftUI

/// Owns the single desktop player window, including its immersive presentation.
@MainActor
final class PlayerWindowManager: NSObject, ObservableObject, NSWindowDelegate {
    static let shared = PlayerWindowManager()
    private static let frameName = "AnchorUnifiedMusicPlayer"

    @Published private(set) var isImmersive = false
    @Published private(set) var isSuspended = false
    private var window: KeyableWindow?
    private var windowedFrame: NSRect?
    private var screenObserver: NSObjectProtocol?
    private var preferredDisplay: String?
    private var currentDisplay: String?
    private var cancellables = Set<AnyCancellable>()

    private override init() {}

    func start() {
        guard cancellables.isEmpty else { return }
        DesktopPlayerMigration.importIfNeeded()
        Defaults.publisher(.enablePlayerWidget, options: [])
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.sync() }
            .store(in: &cancellables)
        Defaults.publisher(.playerWindowLevel, options: [])
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.applyWindowPolicy() }
            .store(in: &cancellables)
        Defaults.publisher(.playerFollowsSpaces, options: [])
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.applyWindowPolicy() }
            .store(in: &cancellables)
        SystemActivityGate.shared.$shouldSuspendBackgroundWork
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.sync() }
            .store(in: &cancellables)
        sync()
    }

    func sync() {
        guard Defaults[.enablePlayerWidget] else { close(); return }
        let suspended = SystemActivityGate.shared.shouldSuspendBackgroundWork
        if isSuspended != suspended { isSuspended = suspended }
        if suspended {
            window?.orderOut(nil)
            return
        }
        if window == nil { build() }
        if let window, !window.isVisible, !window.isMiniaturized { window.orderFront(nil) }
    }

    func open(fullScreen: Bool = false) {
        Defaults[.enablePlayerWidget] = true
        sync()
        guard let window, !SystemActivityGate.shared.shouldSuspendBackgroundWork else { return }
        if fullScreen { select(.fullScreen) }
        if window.isMiniaturized { window.deminiaturize(nil) }
        restoreForegroundLevel()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func build() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let transport = FullScreenTransport()
        let host = NSHostingView(rootView: DesktopMusicPlayerView(manager: self, transport: transport))
        host.sizingOptions = []
        let created = KeyableWindow(contentRect: NSRect(origin: screen.visibleFrame.origin,
                                                        size: DesktopPlayerPreset.defaultWindowSize),
                                    styleMask: windowedStyle, backing: .buffered, defer: false)
        created.contentView = host
        created.delegate = self
        created.minSize = DesktopPlayerPreset.minimumSize
        created.title = String(localized: "Anchor Music Player")
        created.isReleasedWhenClosed = false
        created.acceptsMouseMovedEvents = true
        created.onMouseMove = { [weak self] event in
            if self?.isImmersive == true { transport.move(event) }
        }
        created.onClose = { [weak self] in self?.hide() }
        created.onEscape = { [weak self] in
            guard let self, self.isImmersive else { return false }
            self.restoreWindowed()
            return true
        }
        created.onFullScreen = { [weak self] in self?.toggleFullScreen() }
        created.onContextMenu = { [weak self] event in self?.showMenu(for: event) }
        window = created
        configureWindow()
        if !created.setFrameUsingName(Self.frameName) {
            created.center()
            if UserDefaults.standard.object(forKey: "anchorCadencePlayerWidth") != nil {
                let width = Defaults[.playerWidth]
                let height = Defaults[.playerHeightBudget]
                let seed = DesktopPlayerPreset.defaultWindowSize
                let frame = NSRect(origin: created.frame.origin,
                                   size: CGSize(width: width, height: height > 0 ? height : seed.height))
                created.setFrame(DesktopPlayerPreset.fit(frame, inside: screen.visibleFrame), display: false)
            }
        }
        if let display = Display(created.screen ?? screen) {
            move(to: display, centerWindow: false)
        }
        AnchorApplicationPresentation.shared.register(created)
        NSApp.addWindowsItem(created, title: created.title, filename: false)
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.resizeForDisplayChanges() }
        }
    }

    func hide() {
        Defaults[.enablePlayerWidget] = false
        close()
    }

    func persistFrame() {
        if let window, !isImmersive { window.saveFrame(usingName: Self.frameName) }
    }

    private func close() {
        guard let window else { return }
        persistFrame()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        NSApp.removeWindowsItem(window)
        window.orderOut(nil)
        AnchorApplicationPresentation.shared.unregister(window)
        self.window = nil
        windowedFrame = nil
        currentDisplay = nil
        isImmersive = false
    }

    private let windowedStyle: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]

    private func configureWindow() {
        guard let window else { return }
        window.styleMask = isImmersive ? [.borderless, .fullSizeContentView] : windowedStyle
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = !isImmersive
        window.isMovableByWindowBackground = false
        applyWindowPolicy()
    }

    private func applyWindowPolicy() {
        window?.level = isImmersive ? .normal : Defaults[.playerWindowLevel].windowLevel
        window?.collectionBehavior = !isImmersive && Defaults[.playerFollowsSpaces] ? [.canJoinAllSpaces] : []
    }

    func toggleFullScreen() {
        isImmersive ? restoreWindowed() : select(.fullScreen)
    }

    private func restoreWindowed() {
        guard let window, let screen = window.screen ?? NSScreen.main else { return }
        let frame = windowedFrame ?? NSRect(origin: window.frame.origin, size: DesktopPlayerPreset.defaultWindowSize)
        isImmersive = false
        configureWindow()
        if window.isKeyWindow { restoreForegroundLevel() }
        let destination = NSScreen.screens.first { $0.visibleFrame.intersects(frame) } ?? screen
        window.setFrame(DesktopPlayerPreset.fit(frame, inside: destination.visibleFrame), display: true)
        persistFrame()
    }

    private func select(_ preset: DesktopPlayerPreset) {
        guard let window, let screen = window.screen ?? NSScreen.main else { return }
        if let size = preset.windowSize {
            if isImmersive { restoreWindowed() }
            let currentScreen = window.screen ?? screen
            let origin = CGPoint(x: window.frame.midX - size.width / 2, y: window.frame.maxY - size.height)
            window.setFrame(DesktopPlayerPreset.fit(NSRect(origin: origin, size: size), inside: currentScreen.visibleFrame),
                            display: true, animate: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            persistFrame()
        } else if !isImmersive {
            persistFrame()
            windowedFrame = window.frame
            isImmersive = true
            configureWindow()
            currentDisplay = Display(screen)?.id
            preferredDisplay = currentDisplay
            window.setFrame(screen.frame, display: true)
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        restoreForegroundLevel()
    }

    private func restoreForegroundLevel() {
        window?.level = !isImmersive && Defaults[.playerWindowLevel] == .floating ? .floating : .normal
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        hide()
        return false
    }

    func sendBehind() {
        guard let window else { return }
        window.level = !isImmersive && Defaults[.playerWindowLevel] == .desktop
            ? PlayerWindowLevel.desktop.windowLevel : .normal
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
        let destination = isImmersive
            ? displays.first(where: { $0.id == preferredDisplay }) ?? displays.first(where: { $0.id == currentDisplay })
            : window?.screen.flatMap(Display.init)
        guard let display = destination ?? displays.first(where: \.builtIn) ?? displays.first else { return }
        move(to: display, centerWindow: false)
    }

    private func move(to display: Display, centerWindow: Bool = true) {
        guard let window else { return }
        currentDisplay = display.id
        let bounds = isImmersive ? display.screen.frame : display.screen.visibleFrame
        var target = isImmersive ? bounds : window.frame
        if !isImmersive {
            if centerWindow {
                target.origin = CGPoint(x: bounds.midX - target.width / 2, y: bounds.midY - target.height / 2)
            }
            target = DesktopPlayerPreset.fit(target, inside: bounds)
        }
        if window.frame != target { window.setFrame(target, display: true) }
        persistFrame()
    }

    private func showMenu(for event: NSEvent) {
        guard let window, let content = window.contentView else { return }
        let menu = NSMenu()
        let sizeItem = NSMenuItem(title: String(localized: "Player Size"), action: nil, keyEquivalent: "")
        let sizes = NSMenu()
        for preset in DesktopPlayerPreset.allCases {
            let item = NSMenuItem(title: preset.label, action: #selector(selectSize(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = preset.rawValue
            item.state = (isImmersive ? preset == .fullScreen : preset.matches(window.frame.size)) ? .on : .off
            sizes.addItem(item)
        }
        sizeItem.submenu = sizes
        menu.addItem(sizeItem)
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
        if !isImmersive {
            menu.addItem(.separator())
            let position = NSMenuItem(title: String(localized: "Desktop position"), action: nil, keyEquivalent: "")
            let levels = NSMenu()
            for level in PlayerWindowLevel.allCases {
                let item = NSMenuItem(title: level.label, action: #selector(selectWindowLevel(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = level.rawValue
                item.state = Defaults[.playerWindowLevel] == level ? .on : .off
                levels.addItem(item)
            }
            position.submenu = levels
            menu.addItem(position)
            addToggle(String(localized: "Tint with the album colour"), checked: Defaults[.playerTintsWithAlbum],
                      action: #selector(toggleTint), to: menu)
            addToggle(String(localized: "Customize player layouts…"), checked: false,
                      action: #selector(customizeLayouts), to: menu)
        }
        NSMenu.popUpContextMenu(menu, with: event, for: content)
    }

    private func addToggle(_ title: String, checked: Bool, action: Selector, to menu: NSMenu) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.state = checked ? .on : .off
        menu.addItem(item)
    }

    @objc private func selectSize(_ item: NSMenuItem) {
        guard let rawValue = item.representedObject as? String,
              let preset = DesktopPlayerPreset(rawValue: rawValue) else { return }
        select(preset)
    }

    @objc private func selectDisplay(_ item: NSMenuItem) {
        guard let id = item.representedObject as? String,
              let display = availableDisplays().first(where: { $0.id == id }) else { return }
        preferredDisplay = id
        move(to: display)
    }

    @objc private func selectWindowLevel(_ item: NSMenuItem) {
        guard let rawValue = item.representedObject as? String,
              let level = PlayerWindowLevel(rawValue: rawValue) else { return }
        Defaults[.playerWindowLevel] = level
        if level == .desktop { sendBehind() }
    }

    @objc private func toggleTint() { Defaults[.playerTintsWithAlbum].toggle() }

    @objc private func customizeLayouts() {
        SettingsWindowController.shared.showWindow(
            tab: .launcher,
            highlightID: SettingsTab.launcher.highlightID(for: "Customize all player layouts"))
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
    var onEscape: () -> Bool = { false }
    var onFullScreen: () -> Void = {}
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
        if event.type == .keyDown, event.keyCode == 53, onEscape() { return }
        super.sendEvent(event)
    }

    override func performClose(_ sender: Any?) { onClose() }
    override func toggleFullScreen(_ sender: Any?) { onFullScreen() }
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

private struct DesktopMusicPlayerView: View {
    @ObservedObject var manager: PlayerWindowManager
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
    @Default(.playerTintsWithAlbum) private var tinted
    @Default(.playerUsesGlass) private var usesGlass
    @Default(.playerBackgroundOpacity) private var backgroundOpacity
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if manager.isSuspended {
                Color.clear
            } else if manager.isImmersive {
                immersiveContent.onDisappear { transport.reset() }
            } else {
                windowedContent
            }
        }
        .anchorTheme()
    }

    private var windowedContent: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let tier = DesktopPlayerPreset.responsiveSize(for: size)
            let data = PlayerSnapshot.live(music)
            let hasLyrics = tier == .large && enableLyrics && (showLyrics ?? music.showLyrics) && data.hasSyncedLyrics
            let showsClock = tier != .small && size.height >= 180 && (showTime || showDate)
            let artworkHeight = size.height - (showsClock ? 64 : 38)
            let artworkSize = hasLyrics
                ? min(size.width * 0.36, 160, size.height * 0.3)
                : min(size.width * (tier == .large && size.width >= 450 ? 0.45 : 0.36), max(42, artworkHeight))
            var actions = PlayerActions.live(music)
            let _ = actions.expand = { manager.toggleFullScreen() }
            var style = SurfaceStyle.forSurface(
                .desktop, albumColor: music.avgColor, tinted: tinted,
                scale: min(1.45, max(0.86, size.width / 420)),
                sliderColor: sliderColour, accentColor: accentColour)
            let _ = style.metadataAlignment = .leading
            let _ = style.emphasizesPlayButton = false
            VStack(spacing: 12) {
                HStack(spacing: 14) {
                    playerArtwork(style: style, data: data, actions: actions)
                        .frame(width: artworkSize, height: artworkSize)
                    VStack(alignment: .leading, spacing: 4) {
                        element(.title, style: style, data: data, actions: actions)
                        if size.height >= 125 {
                            element(.artist, style: style, data: data, actions: actions)
                        }
                        if tier != .small {
                            HStack(spacing: 5) {
                                ForEach([PlayerElement.previous, .playPause, .next], id: \.self) { control in
                                    element(control, style: style, data: data, actions: actions)
                                        .frame(width: 27, height: 30)
                                }
                                if tier == .large {
                                    element(.shuffle, style: style, data: data, actions: actions)
                                        .frame(width: 27, height: 30)
                                }
                            }
                            element(.progressBar, style: style, data: data, actions: actions)
                                .frame(height: 16)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if hasLyrics {
                    PlayerElementView(placement: ElementPlacement(element: .lyrics, col: 0, row: 0, colSpan: 2),
                                      style: style, data: data, actions: actions, allowsLyricBrowsing: true)
                        .frame(maxHeight: .infinity)
                }
                if showsClock {
                    TimelineView(.everyMinute) { context in
                        HStack(spacing: 8) {
                            if showTime { Text(context.date, format: .dateTime.hour().minute()) }
                            if showDate { Text(context.date, format: .dateTime.month().day()) }
                        }
                        .font(.caption2)
                        .foregroundStyle(AnchorDesign.muted)
                        .lineLimit(1)
                    }
                    .frame(alignment: .trailing)
                    .allowsHitTesting(false)
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
            .padding(.top, 22)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background {
            AnchorSurface(depth: usesGlass ? .glass : .raised, radius: 12)
                .overlay {
                    if tinted && music.hasActiveSession {
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color(nsColor: SurfaceStyle.muted(music.avgColor)).opacity(0.16))
                    }
                }
                .opacity(backgroundOpacity)
        }
        .background {
            Color.clear.contentShape(Rectangle())
                .onTapGesture(count: 2) { manager.sendBehind() }
        }
        .ignoresSafeArea()
    }

    private func playerArtwork(style: SurfaceStyle, data: PlayerSnapshot, actions: PlayerActions) -> some View {
        let cover = ArtworkStyle(kind: .cover, showsStylus: false, showsProgressRing: false)
        let artwork = layouts.desktop.placements.first { $0.element == .artwork }?.artworkStyle
        let savedStyle = layouts.desktop == .defaultDesktop ? nil : artwork
        return PlayerElementView(
            placement: ElementPlacement(element: .artwork, col: 0, row: 0, artworkStyle: savedStyle ?? cover),
            style: style, data: data, actions: actions
        )
    }

    @ViewBuilder private var immersiveContent: some View {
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
                        .onTapGesture(count: 2) { manager.sendBehind() }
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
