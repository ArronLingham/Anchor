/*
 * Anchor
 * Derived from Atoll (DynamicIsland), itself derived from boring.notch.
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * Originally from boring.notch project
 * Modified and adapted for Anchor (DynamicIsland)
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
import AnchorUtilities
import Combine
import Defaults
import SwiftUI
import Sparkle

extension NotchViews {
    var settingsTarget: (tab: SettingsTab, highlightID: String?) {
        switch self {
        case .home:
            return (.general, nil)
        case .timer:
            return (.timer, nil)
        case .notes:
            return Defaults[.enableNotes] ? (.notes, nil) : (.clipboard, nil)
        case .clipboard:
            return (.clipboard, nil)
        case .terminal:
            return (.terminal, nil)
        case .lyrics:
            return (.media, SettingsTab.media.highlightID(for: "Enable lyrics"))
        case .shelf:
            return (.general, SettingsTab.general.highlightID(for: "File shelf"))
        case .stats:
            return (.general, SettingsTab.general.highlightID(for: "System stats"))
        case .notifications:
            return (.liveActivities, nil)
        case .todo:
            return (.todo, nil)
        case .cameraMirror:
            return (.media, SettingsTab.media.highlightID(for: "Camera mirror"))
        case .gemini:
            return (.gemini, nil)
        }
    }
}

class SettingsWindowController: NSWindowController {
    static let shared = SettingsWindowController()
    private let router = SettingsRouter.shared
    private var navigationObservation: AnyCancellable?
    private var minimalisticObservation: AnyCancellable?
    private static let lastPaneKey = "settings.lastPane"
    private static let frameName = "AnchorUtilitiesSettings"
    private var presentationGeneration = UUID()
    
    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 980, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        
        super.init(window: window)
        
        setupWindow()
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    func configure(updaterController: SPUStandardUpdaterController) {
        router.registerHostPanes(AnchorSettingsPane.registrations(updaterController: updaterController))
    }

    func connectNavigation() {
        UtilityWorkspace.shared.onOpenSettings = { [weak self] in self?.presentWindow() }
        minimalisticObservation = Defaults.publisher(.enableMinimalisticUI, options: []).sink { [weak self] _ in
            self?.router.refreshHostPanes()
        }
        if let tab = UserDefaults.standard.string(forKey: Self.lastPaneKey).flatMap(SettingsTab.init(rawValue:)),
           tab.isVisible {
            router.request(FeatureSettingsDestination(tab.page), replacingVisit: true)
        }
        navigationObservation = router.$destination.dropFirst()
            .map(\.page).removeDuplicates()
            .sink { page in
                guard UISnapshotHarness.requestedDirectory == nil,
                      let tab = SettingsTab.allCases.first(where: { $0.page == page }) else { return }
                UserDefaults.standard.set(tab.rawValue, forKey: Self.lastPaneKey)
            }
    }

    func makeSettingsView() -> AnchorUtilities.SettingsView {
        AnchorUtilities.SettingsView(
            openDashboard: { DashboardWindowController.shared.show() },
            updateTitle: { [weak self] title in self?.window?.title = "\(title) — Anchor Settings" })
    }

    private func setupWindow() {
        guard let window = window else { return }
        
        window.title = "Anchor Settings"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = NSAppearance(named: .darkAqua)
        window.minSize = NSSize(width: 900, height: 640)
        window.backgroundColor = NSColor(red: 0.065, green: 0.067, blue: 0.072, alpha: 1)
        window.toolbarStyle = .unified
        window.isMovableByWindowBackground = true
        window.level = .normal
        
        // Make it behave like a regular app window with proper Spaces support
        window.collectionBehavior = [.managed, .participatesInCycle]
        
        // Ensure proper window behavior
        window.hidesOnDeactivate = false
        window.isExcludedFromWindowsMenu = false
        
        // Configure window to be a standard document-style window
        window.isRestorable = true
        window.identifier = NSUserInterfaceItemIdentifier("AnchorSettingsWindow")
        if !window.setFrameUsingName(Self.frameName) { window.center() }
        window.setFrameAutosaveName(Self.frameName)
        
        // Handle window closing
        window.delegate = self

        ScreenCaptureVisibilityManager.shared.register(window, scope: .panelsOnly)
    }

    private func installContent() {
        guard let window else { return }
        let host = NSHostingController(rootView: makeSettingsView())
        host.sizingOptions = []
        window.contentViewController = host
    }

    func showWindow(tab: SettingsTab, highlightID: String? = nil) {
        UtilityWorkspace.shared.showSettings(at: FeatureSettingsDestination(tab.page, highlightID: highlightID))
    }

    func showWindow(for notchView: NotchViews) {
        let target = notchView.settingsTarget
        showWindow(tab: target.tab, highlightID: target.highlightID)
    }

    func showWindow() {
        let notchView = AnchorViewCoordinator.shared.currentView
        if notchView == .home {
            UtilityWorkspace.shared.showSettings()
        } else {
            showWindow(for: notchView)
        }
    }

    private func presentWindow() {
        presentationGeneration = UUID()
        let generation = presentationGeneration
        UtilityWorkspace.shared.setSettingsWindowVisible(true)
        // Ensure window exists
        _ = window
        if let window {
            if window.contentViewController == nil { installContent() }
            AnchorApplicationPresentation.shared.register(window)
            if window.isMiniaturized { window.deminiaturize(nil) }
        }

        // Reassert regular window semantics in case any prior state mutated this window.
        window?.level = .normal
        window?.collectionBehavior = [.managed, .participatesInCycle]
        
        // If window is already visible, bring it to front properly
        if window?.isVisible == true {
            NSApp.activate(ignoringOtherApps: true)
            window?.orderFrontRegardless()
            window?.makeKeyAndOrderFront(nil)
            return
        }
        
        // Show the window with proper ordering
        window?.orderFrontRegardless()
        window?.makeKeyAndOrderFront(nil)
        if window?.isVisible != true { window?.center() }
        
        // Activate the app and ensure window gets focus
        NSApp.activate(ignoringOtherApps: true)
        
        // Force window to front after activation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.presentationGeneration == generation,
                  self.window?.isVisible == true else { return }
            self.window?.makeKeyAndOrderFront(nil)
        }
    }
    
    override func close() {
        super.close()
        relinquishFocus()
    }
    
    private func relinquishFocus() {
        presentationGeneration = UUID()
        let generation = presentationGeneration
        UtilityWorkspace.shared.setSettingsWindowVisible(false)
        window?.orderOut(nil)
        
        if let window { AnchorApplicationPresentation.shared.unregister(window) }
        // AppKit is still unwinding the close event. Release the hosting tree
        // on the next turn, unless Settings was reopened in the meantime.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.presentationGeneration == generation,
                  let window = self.window, !window.isVisible else { return }
            window.contentViewController = nil
        }
    }
    
    deinit {
        if let window = window {
            ScreenCaptureVisibilityManager.shared.unregister(window)
        }
    }
}

extension SettingsWindowController: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        relinquishFocus()
    }
    
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        return true
    }
    
    func windowDidMiniaturize(_ notification: Notification) {
        UtilityWorkspace.shared.setSettingsWindowVisible(false)
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        UtilityWorkspace.shared.setSettingsWindowVisible(true)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        // Ensure app is in regular mode when window becomes key
        if let window { AnchorApplicationPresentation.shared.register(window) }
    }
    
}
