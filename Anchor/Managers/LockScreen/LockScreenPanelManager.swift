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
import AppKit
import SkyLightWindow
import Defaults
import QuartzCore
import Combine

@MainActor
final class LockScreenPanelAnimator: ObservableObject {
    private let ownsAirPlay: Bool
    private static let hiddenAirPlayScope = AirPlayPresentation(active: false)

    @Published var isPresented = false {
        didSet {
            guard oldValue != isPresented, ownsAirPlay else { return }
            airPlayScope.retire()
            airPlayScope = isPresented ? AirPlayPresentation() : Self.hiddenAirPlayScope
        }
    }
    @Published private(set) var airPlayScope = hiddenAirPlayScope
    @Published var contentSize: CGSize = .zero
    @Published var isExpanded = false
    @Published var isImmersive = false

    init(ownsAirPlay: Bool = false) {
        self.ownsAirPlay = ownsAirPlay
    }
}

@MainActor
class LockScreenPanelManager {
    static let shared = LockScreenPanelManager()

    private var panelWindow: NSWindow?
    private var hasDelegated = false
    private var collapsedFrame: NSRect?
    private var isPanelExpanded = false
    private var currentAdditionalHeight: CGFloat = 0
    private let collapsedPanelCornerRadius: CGFloat = 28
    private let expandedPanelCornerRadius: CGFloat = 52
    private(set) var latestFrame: NSRect?
    /// Whether the panel is currently presenting the full-screen player. The
    /// relayout paths below re-apply the current size, and without this they
    /// would collapse it back to a panel on the next screen or lock change.
    private(set) var isPanelImmersive = false
    private let panelAnimator = LockScreenPanelAnimator(ownsAirPlay: true)
    private var presentation = LockScreenPresentationState()
    private var hideTask: Task<Void, Never>?
    private var screenChangeObserver: NSObjectProtocol?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var cancellables = Set<AnyCancellable>()

    private init() {
        print("[\(timestamp())] LockScreenPanelManager: initialized")
        registerScreenChangeObservers()
        observeDefaultChanges()
    }

    private func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter.string(from: Date())
    }

    private func publishPanelFrame(_ frame: NSRect?) {
        latestFrame = frame

        var userInfo: [AnyHashable: Any] = [:]
        if let frame {
            userInfo["frame"] = NSValue(rect: frame)
        }

        NotificationCenter.default.post(
            name: .atollLockScreenPanelFrameDidChange,
            object: self,
            userInfo: userInfo
        )
    }

    private func registerScreenChangeObservers() {
        screenChangeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleScreenGeometryChange(reason: "screen-parameters")
            }
        }

        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let wakeObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleScreenGeometryChange(reason: "screens-did-wake")
            }
        }

        workspaceObservers = [wakeObserver]
    }

    func showPanel() {
        print("[\(timestamp())] LockScreenPanelManager: showPanel")

        guard Defaults[.enablePlaybackMonitoring], Defaults[.enableLockScreenMediaWidget],
              LockScreenManager.shared.isLocked else {
            print("[\(timestamp())] LockScreenPanelManager: widget disabled")
            hidePanel()
            return
        }

        if presentation.isRequested, panelWindow?.isVisible == true {
            applyOffsetAdjustment(animated: false)
            return
        }
        let presentationToken = presentation.present()
        hideTask?.cancel(); hideTask = nil
        isPanelImmersive = false
        panelAnimator.isExpanded = false; panelAnimator.isImmersive = false
        presentation.setMediaAvailable(MusicManager.shared.hasActiveSession)

        guard let screen = currentScreen() else {
            print("[\(timestamp())] LockScreenPanelManager: no main screen available")
            return
        }

        let screenFrame = screen.frame
        let defaultCollapsedFrame = collapsedFrame(for: screenFrame)
        let targetFrame = targetFrame(for: screenFrame, panelSize: LockScreenMusicPanel.collapsedSize)
        collapsedFrame = defaultCollapsedFrame
        isPanelExpanded = false
        currentAdditionalHeight = 0

        let window: NSWindow

        if let existingWindow = panelWindow {
            window = existingWindow
        } else {
            let newWindow = NSWindow(
                contentRect: targetFrame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )

            newWindow.isReleasedWhenClosed = false
            newWindow.isOpaque = false
            newWindow.backgroundColor = .clear
            newWindow.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
            newWindow.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
            newWindow.isMovable = false
            newWindow.hasShadow = false

            ScreenCaptureVisibilityManager.shared.register(newWindow, scope: .entireInterface)

            panelWindow = newWindow
            window = newWindow
            hasDelegated = false
        }

        window.setFrame(targetFrame, display: true)
        publishPanelFrame(targetFrame)
        hideTask?.cancel()
        panelAnimator.isPresented = false
        panelAnimator.contentSize = targetFrame.size
        LockScreenTimerWidgetManager.shared.notifyMusicPanelFrameChanged(animated: false)

        let hosting = NSHostingView(rootView: LockScreenMusicPanel(animator: panelAnimator))
        hosting.sizingOptions = []
        hosting.frame = NSRect(origin: .zero, size: targetFrame.size)
        hosting.autoresizingMask = [.width, .height]
        window.contentView = hosting

        // Ensure the underlying window content is clipped to rounded corners
        if let content = window.contentView {
            content.wantsLayer = true
            content.layer?.masksToBounds = true
            content.layer?.cornerRadius = collapsedPanelCornerRadius
            content.layer?.backgroundColor = NSColor.clear.cgColor
        }

        if !hasDelegated {
            SkyLightOperator.shared.delegateWindow(window)
            hasDelegated = true
        }

        // Keep the window alive and simply order it out on unlock to avoid SkyLight crashes.
        if presentation.shouldBeVisible(isLocked: LockScreenManager.shared.isLocked, isEnabled: Defaults[.enableLockScreenMediaWidget]) {
            window.orderFrontRegardless()
        } else {
            window.orderOut(nil); publishPanelFrame(nil)
        }

        DispatchQueue.main.async { [weak self] in
            guard let self, self.presentation.canPresent(presentationToken),
                  LockScreenManager.shared.isLocked, Defaults[.enableLockScreenMediaWidget] else { return }
            self.panelAnimator.isPresented = self.presentation.shouldBeVisible(
                isLocked: LockScreenManager.shared.isLocked, isEnabled: Defaults[.enableLockScreenMediaWidget])
        }

        print("[\(timestamp())] LockScreenPanelManager: panel visible")
    }

    /// Size the panel window for the size of screen it is on.
    ///
    /// Read by the panel view so its SwiftUI frame matches the window it is
    /// hosted in when immersive.
    var immersiveSize: CGSize { currentScreen()?.frame.size ?? .zero }

    func updatePanelSize(
        expanded: Bool,
        additionalHeight: CGFloat = 0,
        animated: Bool = true,
        immersive: Bool = false
    ) {
        guard presentation.isRequested, LockScreenManager.shared.isLocked,
              let window = panelWindow, let screen = currentScreen() else {
            return
        }
        isPanelImmersive = immersive

        let resizeDuration: CFTimeInterval = 0.28

        // Immersive takes the whole screen, so it bypasses the two fixed panel
        // sizes and the centring in targetFrame(for:panelSize:) entirely.
        let targetFrame: NSRect
        if immersive {
            targetFrame = screen.frame
        } else {
            let baseSize = expanded ? LockScreenMusicPanel.expandedSize : LockScreenMusicPanel.collapsedSize
            targetFrame = self.targetFrame(
                for: screen.frame,
                panelSize: CGSize(width: baseSize.width, height: baseSize.height + additionalHeight)
            )
        }

        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = resizeDuration
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                window.animator().setFrame(targetFrame, display: true)
            }
        } else {
            window.setFrame(targetFrame, display: true)
        }

        if panelAnimator.contentSize != targetFrame.size { panelAnimator.contentSize = targetFrame.size }
        publishPanelFrame(presentation.mediaAvailable ? targetFrame : nil)

        LockScreenTimerWidgetManager.shared.notifyMusicPanelFrameChanged(animated: animated)

        // Update corner radius to match the SwiftUI panel's style
        let targetRadius = expanded ? expandedPanelCornerRadius : collapsedPanelCornerRadius
        if animated {
            CATransaction.begin()
            CATransaction.setAnimationDuration(resizeDuration)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
            window.contentView?.layer?.cornerRadius = targetRadius
            CATransaction.commit()
        } else {
            window.contentView?.layer?.cornerRadius = targetRadius
        }

        isPanelExpanded = expanded
        currentAdditionalHeight = additionalHeight
    }

    func notifyTimerWidgetFrameChanged(animated: Bool) {
        guard panelWindow?.isVisible == true || panelAnimator.isPresented else { return }
        applyOffsetAdjustment(animated: animated)
    }

    func applyOffsetAdjustment(animated: Bool = true) {
        guard let screen = currentScreen() else { return }
        let screenFrame = screen.frame
        let newCollapsed = collapsedFrame(for: screenFrame)
        collapsedFrame = newCollapsed

        guard panelWindow != nil else { return }
        updatePanelSize(expanded: isPanelExpanded, additionalHeight: currentAdditionalHeight, animated: animated, immersive: isPanelImmersive)
        LockScreenTimerWidgetManager.shared.notifyMusicPanelFrameChanged(animated: animated)
    }

    func hidePanel(animated: Bool = true) {
        let hideToken = presentation.hide()
        panelAnimator.isPresented = false
        hideTask?.cancel(); hideTask = nil
        isPanelImmersive = false; isPanelExpanded = false; currentAdditionalHeight = 0
        panelAnimator.isExpanded = false; panelAnimator.isImmersive = false
        guard let window = panelWindow else { publishPanelFrame(nil); return }
        if !animated || !LockScreenManager.shared.isLocked {
            window.orderOut(nil)
            window.contentView = nil
            panelAnimator.contentSize = .zero
            publishPanelFrame(nil)
            return
        }
        hideTask = Task { @MainActor [weak self, weak window] in
            do { try await Task.sleep(for: .milliseconds(360)) } catch { return }
            guard !Task.isCancelled, let self, self.presentation.canFinishHiding(hideToken) else { return }
            window?.orderOut(nil); window?.contentView = nil
            self.panelAnimator.contentSize = .zero
            self.publishPanelFrame(nil)
            self.hideTask = nil
        }
    }

    private func handleScreenGeometryChange(reason: String) {
        guard presentation.isRequested, LockScreenManager.shared.isLocked, let window = panelWindow else { return }
        guard window.isVisible || panelAnimator.isPresented else { return }
        guard let screen = currentScreen() else { return }

        let screenFrame = screen.frame
        collapsedFrame = collapsedFrame(for: screenFrame)
        updatePanelSize(expanded: isPanelExpanded, additionalHeight: currentAdditionalHeight, animated: false, immersive: isPanelImmersive)
        LockScreenTimerWidgetManager.shared.notifyMusicPanelFrameChanged(animated: false)

        print("[\(timestamp())] LockScreenPanelManager: realigned window due to \(reason)")
    }

    private func observeDefaultChanges() {
        MusicManager.shared.$isPlaying
            .combineLatest(MusicManager.shared.$songTitle, MusicManager.shared.$artistName)
            .debounce(for: .milliseconds(150), scheduler: RunLoop.main)
            .sink { [weak self] _, _, _ in self?.syncMediaVisibility() }
            .store(in: &cancellables)
        for key in [Defaults.Key<Bool>.enablePlaybackMonitoring, .enableLockScreenMediaWidget] {
            Defaults.publisher(key, options: [])
                .receive(on: RunLoop.main)
                .sink { [weak self] change in
                    if !change.newValue { self?.hidePanel(animated: false) }
                    if Defaults[.enablePlaybackMonitoring], Defaults[.enableLockScreenMediaWidget],
                       LockScreenManager.shared.isLocked {
                        self?.showPanel()
                    }
                }
                .store(in: &cancellables)
        }
        Defaults.publisher(.lockScreenMusicPanelWidth)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.applyOffsetAdjustment(animated: true)
            }
            .store(in: &cancellables)
    }

    private func syncMediaVisibility() {
        presentation.setMediaAvailable(MusicManager.shared.hasActiveSession)
        guard presentation.isRequested, LockScreenManager.shared.isLocked, let window = panelWindow else { return }
        let enabled = Defaults[.enablePlaybackMonitoring] && Defaults[.enableLockScreenMediaWidget]
        guard presentation.shouldBeVisible(isLocked: true, isEnabled: enabled) else {
            panelAnimator.isPresented = false
            window.orderOut(nil)
            if FullScreenArtworkWindowManager.shared.isShowing { FullScreenArtworkWindowManager.shared.hide() }
            panelAnimator.isExpanded = false; panelAnimator.isImmersive = false
            isPanelExpanded = false; isPanelImmersive = false; currentAdditionalHeight = 0
            publishPanelFrame(nil)
            return
        }
        if !window.isVisible {
            applyOffsetAdjustment(animated: false)
            window.orderFrontRegardless()
            publishPanelFrame(window.frame)
            panelAnimator.isPresented = true
        }
    }

    private func targetFrame(for screenFrame: NSRect, panelSize: CGSize) -> NSRect {
        let defaultCollapsedFrame = collapsedFrame(for: screenFrame)

        if FullScreenArtworkWindowManager.shared.isShowingSpotifyCanvasFallback {
            return spotifyCanvasFallbackPanelFrame(
                screenFrame: screenFrame,
                defaultCollapsedFrame: defaultCollapsedFrame,
                panelSize: panelSize
            )
        }

        let originX = defaultCollapsedFrame.midX - (panelSize.width / 2)
        return NSRect(
            x: originX,
            y: defaultCollapsedFrame.origin.y,
            width: panelSize.width,
            height: panelSize.height
        )
    }

    private func spotifyCanvasFallbackPanelFrame(
        screenFrame: NSRect,
        defaultCollapsedFrame: NSRect,
        panelSize: CGSize
    ) -> NSRect {
        let fullscreenArtworkManager = FullScreenArtworkWindowManager.shared
        let spacing = fullscreenArtworkManager.spotifyCanvasFallbackInterItemSpacing(screenFrame: screenFrame)
        let artworkSide = fullscreenArtworkManager.spotifyCanvasFallbackArtworkSideLength(
            screenFrame: screenFrame,
            panelSize: panelSize
        )
        if !fullscreenArtworkManager.hasVisibleFullscreenLyrics {
            return GridSolver.fullscreenStackedPanelFrame(
                screen: screenFrame, panelSize: panelSize, artworkSide: artworkSide, spacing: spacing)
        }
        let totalWidth = artworkSide + spacing + panelSize.width
        let horizontalMargin: CGFloat = 48
        let minGroupOriginX = screenFrame.minX + horizontalMargin
        let maxGroupOriginX = max(screenFrame.maxX - horizontalMargin - totalWidth, minGroupOriginX)
        let groupOriginX = min(
            max(screenFrame.midX - (totalWidth / 2), minGroupOriginX),
            maxGroupOriginX
        )

        let baseCenterY = screenFrame.midY
        let largestHalfHeight = max(artworkSide, panelSize.height) / 2
        let minCenterY = screenFrame.minY + largestHalfHeight + 56
        var maxCenterY = screenFrame.maxY - largestHalfHeight - 84

        let widgetClearance: CGFloat = 20
        if let weatherFrame = LockScreenWeatherPanelManager.existing?.latestFrame,
           !weatherFrame.isEmpty {
            let weatherTopConstrainedCenterY = weatherFrame.minY - widgetClearance - largestHalfHeight
            maxCenterY = min(maxCenterY, weatherTopConstrainedCenterY)
        }
        if let timerFrame = LockScreenTimerWidgetPanelManager.shared.latestFrame,
           !timerFrame.isEmpty {
            let timerTopConstrainedCenterY = timerFrame.minY - widgetClearance - largestHalfHeight
            maxCenterY = min(maxCenterY, timerTopConstrainedCenterY)
        }

        let resolvedMaxCenterY = max(maxCenterY, minCenterY)
        let centerY = min(max(baseCenterY, minCenterY), resolvedMaxCenterY)

        return NSRect(
            x: groupOriginX + artworkSide + spacing,
            y: centerY - (panelSize.height / 2),
            width: panelSize.width,
            height: panelSize.height
        )
    }

    private func collapsedFrame(for screenFrame: NSRect) -> NSRect {
        let collapsedSize = LockScreenMusicPanel.collapsedSize
        let originX = screenFrame.midX - (collapsedSize.width / 2)
        let baseOriginY = screenFrame.origin.y + (screenFrame.height / 2) - collapsedSize.height - 32
        let defaultLowering: CGFloat = -28
        let userOffset = CGFloat(Defaults[.lockScreenMusicVerticalOffset])
        let clampedOffset = min(max(userOffset, -160), 160)
        var originY = baseOriginY + defaultLowering + clampedOffset

        if let timerFrame = LockScreenTimerWidgetPanelManager.shared.latestFrame {
            let maxAllowedTop = timerFrame.minY - 12
            let maxOriginY = maxAllowedTop - collapsedSize.height
            originY = min(originY, maxOriginY)
        }

        return NSRect(x: originX, y: originY, width: collapsedSize.width, height: collapsedSize.height)
    }

    private func currentScreen() -> NSScreen? {
        LockScreenDisplayContextProvider.shared.contextSnapshot()?.screen ?? NSScreen.main
    }
}

extension Notification.Name {
    static let atollLockScreenPanelFrameDidChange = Notification.Name("atollLockScreenPanelFrameDidChange")
}
