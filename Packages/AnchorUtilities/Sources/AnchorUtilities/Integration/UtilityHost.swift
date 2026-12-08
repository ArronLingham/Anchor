import AppKit
import Combine
import SwiftUI
import UserNotifications

/// Adapts upstream's presentation requests to Anchor. It is deliberately not
/// NSApplication's delegate: Anchor owns its one menu and application lifecycle.
final class AppDelegate: NSObject, NSWindowDelegate, UNUserNotificationCenterDelegate {
    private var panelWindow: UtilityPanelWindow?
    private var updatingPanelLayout = false
    private var retainedWindows = Set<ObjectIdentifier>()
    private var statusController: StatusItemController?
    private var micSubscription: AnyCancellable?
    private var statusAnchor: (screen: NSScreen, x: CGFloat, top: CGFloat)?

    func syncStatusItems() {
        if AppFeature.micMute.isAvailable, micSubscription == nil {
            micSubscription = MicMuteService.shared.$isMuted.dropFirst().sink { [weak self] muted in
                UtilityWorkspace.shared.onMicrophoneMuteChange?(muted)
                self?.syncStatusItems()
            }
            UtilityWorkspace.shared.onMicrophoneMuteChange?(MicMuteService.shared.isMuted)
        } else if !AppFeature.micMute.isAvailable, micSubscription != nil,
                  !MicMuteService.shared.isMuted { micSubscription = nil }
        guard statusController == nil else { return }
        let controller = StatusItemController()
        controller.onLeftClick = { [weak self] button in self?.showPanel(from: button) }
        controller.onRightClick = { [weak self] button in self?.showStatusMenu(from: button) }
        controller.onMetricClick = { [weak self] metric, button in
            self?.showPanel(metric: metric.detailKind, from: button)
        }
        controller.onClipboardPreviewClick = { ClipboardHistoryService.showIfAvailable() }
        statusController = controller
    }

    func showPanel(metric: MetricDetailKind? = nil, from button: NSStatusBarButton? = nil) {
        if button != nil, panelWindow?.isVisible == true, PanelInteractionState.shared.preventsPopoverDismissal {
            return
        }
        let pointer = NSEvent.mouseLocation
        let pointerScreen = NSScreen.screens.first { $0.frame.contains(pointer) }
        let screen = (button == nil ? nil : pointerScreen ?? button?.window?.screen)
            ?? pointerScreen ?? NSScreen.main
        if let button, let screen {
            if panelWindow?.isVisible == true, statusAnchor?.screen == screen,
               MenuPanelFocus.shared.activeMetric == metric {
                panelWindow?.close()
                return
            }
            let frame = button.window?.frame
            let trust = frame.map { StatusItemAnchorSupport.isTrustworthyStatusFrame($0, screenFrames: [screen.frame]) } ?? false
            let clicked = screen.frame.contains(pointer) && pointer.y >= screen.frame.maxY - StatusItemAnchorSupport.menuBarBand
            let midX = trust ? frame?.midX ?? screen.frame.midX : screen.frame.midX
            let drift = StatusItemAnchorSupport.anchorDriftX(clickX: pointer.x, reportedMidX: midX,
                                                            buttonWidth: button.bounds.width)
            statusAnchor = (screen, clicked && (!trust || drift != nil) ? pointer.x : midX, screen.visibleFrame.maxY)
        } else {
            statusAnchor = nil
        }
        PanelInteractionState.shared.anchorScreen = screen
        if let metric { MenuPanelFocus.shared.focus(metric) }
        else { MenuPanelFocus.shared.showNormalPanel() }
        let window: UtilityPanelWindow
        if let existing = panelWindow { window = existing }
        else {
            let host = NSHostingController(rootView: MenuPanelView()
                .defaultAppStorage(UtilityPreferences.standard))
            host.sizingOptions = []
            window = UtilityPanelWindow(contentViewController: host)
            window.delegate = self
            panelWindow = window
            if statusAnchor == nil { constrain(window) }
        }
        window.setAnchored(statusAnchor != nil)
        updatePanelLayout()
        retain(window)
        MenuPanelFocus.shared.setPopoverVisible(true)
        NotificationCenter.default.post(name: .menuPanelWillShow, object: nil)
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func showStatusMenu(from button: NSStatusBarButton?) {
        let menu = NSHostingMenu(rootView: statusContextMenu(from: button))
        if let button, let frame = button.window?.frame,
           StatusItemAnchorSupport.isTrustworthyStatusFrame(frame),
           abs(NSEvent.mouseLocation.x - frame.midX) <= frame.width / 2 + StatusItemAnchorSupport.clickDriftSlack {
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY), in: button)
        } else {
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        }
    }

    @ViewBuilder private func statusContextMenu(from button: NSStatusBarButton?) -> some View {
        Button("Open Control Centre") { self.showPanel(from: button) }
        if let dashboard = UtilityWorkspace.shared.onOpenDashboard {
            Button("Dashboard", action: dashboard)
        }
        if AppFeature.commandBar.isAvailable {
            Button("Command Bar") { UtilityWorkspace.shared.run("commandBar") }
        }
        Button("Features & Tools") { UtilityWorkspace.shared.showLibrary() }
        UtilityWorkspace.shared.menuBarExtras?()
        Divider()
        Button("Settings…") { UtilityWorkspace.shared.showSettings() }
        Button("Restart Anchor") { UtilityWorkspace.shared.restartToReleaseMemory() }
        Button("Quit Anchor", role: .destructive) { NSApp.terminate(nil) }
    }

    func closePopover(animated: Bool = true, after delay: TimeInterval = 0,
                      preservingNotch: Bool = false,
                      completion: (() -> Void)? = nil) {
        if delay > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.closePopover(animated: animated, preservingNotch: preservingNotch,
                                   completion: completion)
            }
            return
        }
        if !preservingNotch, NotchSupport.isEnabled() { NotchService.shared.collapse() }
        panelWindow?.close()
        completion?()
    }

    func isOverStatusItem(_ point: NSPoint) -> Bool { statusController?.containsStatusItem(at: point) == true }

    func relaunchApp() { FeatureRuntime.shared.relaunchApp() }
    func reshowStatusItem() {
        UtilityWorkspace.shared.onShowAnchorMenuIcon?()
        syncStatusItems()
        statusController?.recreateStatusItem()
    }
    func showOnboarding(mode: OnboardingMode = .full) { UtilityWorkspace.shared.showLibrary() }
    func showUpdateHighlights(isReview: Bool = false) { UtilityWorkspace.shared.showLibrary() }
    func showUpdatePreview() { UtilityWorkspace.shared.showLibrary() }

    func openFeedbackWindow(kind: FeedbackKind = .bug) {
        let alert = NSAlert()
        alert.messageText = "Anchor feedback"
        alert.informativeText = "Open Anchor’s GitHub issue page to write a bug report or suggestion. Nothing is submitted automatically. Copy Diagnostics only copies a local summary of the app version, macOS version and enabled feature names."
        alert.addButton(withTitle: "Open GitHub Issues")
        alert.addButton(withTitle: "Copy Diagnostics")
        alert.addButton(withTitle: "Cancel")
        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            NSWorkspace.shared.open(URL(string: "https://github.com/ArronLingham/Anchor/issues/new")!)
        } else if response == .alertSecondButtonReturn {
            let report = "Anchor \(AppInfo.version)\n\(ProcessInfo.processInfo.operatingSystemVersionString)\nFeatures: "
                + UtilityWorkspace.shared.features.filter(\.isAvailable).map(\.id).joined(separator: ", ")
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(report, forType: .string)
        }
    }

    private func constrain(_ window: NSWindow) {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
            ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return }
        let available = screen.visibleFrame.insetBy(dx: 16, dy: 16)
        var frame = window.frame
        frame.size.width = min(frame.width, available.width)
        frame.size.height = min(frame.height, available.height)
        frame.origin = NSPoint(x: available.midX - frame.width / 2,
                               y: available.midY - frame.height / 2)
        window.setFrame(frame, display: false)
    }

    private func retain(_ window: NSWindow) {
        if retainedWindows.insert(ObjectIdentifier(window)).inserted {
            WindowActivationPolicy.retain()
        }
    }

    private func updatePanelLayout() {
        guard !updatingPanelLayout, let panel = panelWindow,
              let screen = statusAnchor?.screen ?? panel.screen ?? PanelInteractionState.shared.anchorScreen
        else { return }
        updatingPanelLayout = true
        defer { updatingPanelLayout = false }
        PanelInteractionState.shared.anchorScreen = screen
        panel.sizeToFit(on: screen)
        panel.constrainToScreen(screen)
        if let anchor = statusAnchor {
            let frame = StatusItemAnchorSupport.pinnedPanelFrame(size: panel.frame.size, anchorMidX: anchor.x,
                                                                 anchorTop: anchor.top, visibleFrame: screen.visibleFrame)
            if frame != panel.frame { panel.setFrame(frame, display: true) }
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard statusAnchor != nil, (notification.object as? NSWindow) === panelWindow else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panelWindow, self.statusAnchor != nil, !panel.isKeyWindow,
                  !PanelInteractionState.shared.preventsPopoverDismissal else { return }
            panel.close()
        }
    }

    func windowDidResize(_ notification: Notification) {
        if (notification.object as? NSWindow) === panelWindow { updatePanelLayout() }
    }

    func windowDidChangeScreen(_ notification: Notification) {
        if (notification.object as? NSWindow) === panelWindow { updatePanelLayout() }
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === panelWindow {
            statusAnchor = nil
            MenuPanelFocus.shared.setPopoverVisible(false)
            SystemMonitor.shared.setMenuPanelNeeds(.none)
        }
        if retainedWindows.remove(ObjectIdentifier(window)) != nil { WindowActivationPolicy.release() }
    }

    func releaseInactiveViews(disabling: Bool) {
        if let panel = panelWindow, disabling || (!panel.isVisible && !panel.isMiniaturized) {
            panel.close()
            panel.contentViewController = nil
            panelWindow = nil
        }
    }

    func closeWindows() {
        panelWindow?.close()
        statusController = nil
        micSubscription = nil
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        if let id = Notifier.whatsAppOrganizerTransactionID(from: response) {
            DispatchQueue.main.async { WhatsAppDownloadOrganizer.shared.undoLastRun(transactionID: id) }
        }
        completionHandler()
    }
}
