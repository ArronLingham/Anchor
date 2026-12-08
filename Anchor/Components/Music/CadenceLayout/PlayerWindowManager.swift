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
import Combine
import CoreGraphics
import Defaults
import SwiftUI

/// The unlocked player is a normal-level window fitted to one display.
@MainActor
final class PlayerWindowManager: NSObject {
    static let shared = PlayerWindowManager()
    private var window: DesktopPlayerWindow?
    private var transport: FullScreenTransport?
    private var screenObserver: NSObjectProtocol?
    private var preferredDisplay: String?
    private var currentDisplay: String?
    private var suspension: AnyCancellable?

    private override init() {}

    func open() {
        let activity = SystemActivityGate.shared
        guard !activity.isDisplayAsleep, !activity.isScreenLocked else { return }
        if window == nil {
            let displays = availableDisplays()
            guard let display = displays.first(where: { $0.id == preferredDisplay })
                ?? NSScreen.main.flatMap(Display.init) ?? displays.first else { return }
            build(on: display)
        }
        setSuspended(false)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func build(on display: Display) {
        let transport = FullScreenTransport()
        let created = DesktopPlayerWindow(contentRect: display.screen.frame,
                                          styleMask: .borderless, backing: .buffered, defer: false)
        created.title = String(localized: "Anchor Music Player")
        created.isReleasedWhenClosed = false
        created.acceptsMouseMovedEvents = true
        created.backgroundColor = .black
        created.onMove = { [weak transport] event in transport?.move(event) }
        created.onClose = { [weak self] in self?.close() }
        created.onContextMenu = { [weak self] event in self?.showMenu(for: event) }
        window = created
        self.transport = transport
        mountPlayer(in: created, transport: transport)
        move(to: display)
        AnchorApplicationPresentation.shared.register(created)
        NSApp.addWindowsItem(created, title: created.title, filename: false)
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.resizeForDisplayChanges() }
        }
        let activity = SystemActivityGate.shared
        suspension = activity.$isDisplayAsleep.combineLatest(activity.$isScreenLocked)
            .map { asleep, locked in asleep || locked }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] suspended in self?.setSuspended(suspended) }
    }

    private func mountPlayer(in window: DesktopPlayerWindow, transport: FullScreenTransport) {
        let host = NSHostingView(rootView: FullScreenMusicPlayer(transport: transport,
            onBackgroundDoubleClick: { [weak self] in self?.sendBehind() }))
        host.sizingOptions = []
        window.contentView = host
    }

    private func setSuspended(_ suspended: Bool) {
        guard let window, let transport else { return }
        if suspended {
            window.orderOut(nil)
            window.contentView = nil
            transport.reset()
        } else if window.contentView == nil {
            mountPlayer(in: window, transport: transport)
            resizeForDisplayChanges()
            window.orderBack(nil)
        }
    }

    private func close() {
        guard let window else { return }
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        suspension = nil
        transport?.reset()
        transport = nil
        NSApp.removeWindowsItem(window)
        window.contentView = nil
        window.close()
        AnchorApplicationPresentation.shared.unregister(window)
        self.window = nil
        currentDisplay = nil
    }

    private func sendBehind() {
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

    private func availableDisplays() -> [Display] { NSScreen.screens.compactMap(Display.init) }

    private func resizeForDisplayChanges() {
        let displays = availableDisplays()
        let destination = displays.first(where: { $0.id == preferredDisplay })
            ?? displays.first(where: { $0.id == currentDisplay })
            ?? displays.first(where: \.builtIn) ?? displays.first
        if let destination { move(to: destination) }
    }

    private func move(to display: Display) {
        guard let window else { return }
        currentDisplay = display.id
        let target = display.screen.frame
        if window.frame != target { window.setFrame(target, display: true) }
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
        addToggle(String(localized: "Show Lyrics"), checked: FullScreenPlayerAppearance.lyricsEnabled,
                  action: #selector(toggleLyrics), to: menu)
        addToggle(String(localized: "Show Time"), checked: Defaults[.desktopFullShowTime],
                  action: #selector(toggleTime), to: menu)
        addToggle(String(localized: "Show Date"), checked: Defaults[.desktopFullShowDate],
                  action: #selector(toggleDate), to: menu)
        addToggle(String(localized: "Show Album Artwork Background"), checked: Defaults[.fullScreenShowsArtworkBackground],
                  action: #selector(toggleArtworkBackground), to: menu)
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

    @objc private func toggleLyrics() { FullScreenPlayerAppearance.toggleLyrics() }

    @objc private func toggleTime() { Defaults[.desktopFullShowTime].toggle() }
    @objc private func toggleDate() { Defaults[.desktopFullShowDate].toggle() }
    @objc private func toggleArtworkBackground() { Defaults[.fullScreenShowsArtworkBackground].toggle() }
}

private final class DesktopPlayerWindow: NSWindow {
    var onMove: (NSEvent) -> Void = { _ in }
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
        if event.type == .mouseMoved { onMove(event) }
        if event.type == .keyDown, event.keyCode == 53 { onClose(); return }
        super.sendEvent(event)
    }

    override func performClose(_ sender: Any?) { onClose() }
}
