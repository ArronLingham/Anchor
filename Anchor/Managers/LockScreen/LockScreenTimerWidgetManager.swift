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

import Foundation
import Combine
import Defaults
import SwiftUI
import AppKit
import SkyLightWindow
import QuartzCore

@MainActor
final class LockScreenTimerWidgetAnimator: ObservableObject {
    @Published var isPresented: Bool

    init(isPresented: Bool = false) {
        self.isPresented = isPresented
    }
}

@MainActor
final class LockScreenTimerWidgetManager {
    static let shared = LockScreenTimerWidgetManager()

    private let timerManager = TimerManager.shared
    private var cancellables = Set<AnyCancellable>()
    private var timerObservation: AnyCancellable?
    private var timerObservationSession = UUID()
    private var isLocked: Bool = false
    private var isPreviewing: Bool = false

    private init() {
        observeDefaults()
    }

    func handleLockStateChange(isLocked: Bool) {
        self.isLocked = isLocked
        if isLocked {
            updateVisibility()
        } else {
            updateTimerObservation()
            LockScreenTimerWidgetPanelManager.shared.hide(animated: false)
        }
    }

    func setPreviewMode(_ enabled: Bool) {
        guard isPreviewing != enabled else { return }
        isPreviewing = enabled
        updateVisibility()
    }

    func refreshPositionForOffsets(animated: Bool) {
        LockScreenTimerWidgetPanelManager.shared.refreshPosition(animated: animated)
    }

    func notifyMusicPanelFrameChanged(animated: Bool) {
        LockScreenTimerWidgetPanelManager.shared.refreshRelativeToMusicPanel(animated: animated)
    }

    private func updateTimerObservation() {
        guard wantsTimerPresentation else {
            if timerObservation != nil {
                timerObservationSession = UUID()
                timerObservation = nil
            }
            return
        }
        guard timerObservation == nil else { return }
        let session = timerObservationSession
        timerObservation = timerManager.$isTimerActive
            .combineLatest(timerManager.$activeSource)
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _, _ in
                guard let self, self.timerObservationSession == session else { return }
                self.updateVisibility()
            }
    }

    private func observeDefaults() {
        Defaults.publisher(.enableTimerFeature, options: [])
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateVisibility() }
            .store(in: &cancellables)

        Defaults.publisher(.enableLockScreenTimerWidget, options: [])
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateVisibility() }
            .store(in: &cancellables)

        Defaults.publisher(.lockScreenTimerVerticalOffset, options: [])
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.refreshPositionForOffsets(animated: true)
            }
            .store(in: &cancellables)

        Defaults.publisher(.lockScreenTimerWidgetWidth, options: [])
            .receive(on: RunLoop.main)
            .sink { _ in
                LockScreenTimerWidgetPanelManager.shared.refreshPosition(animated: true)
            }
            .store(in: &cancellables)
    }

    private var wantsTimerPresentation: Bool {
        (isLocked || isPreviewing) && Defaults[.enableTimerFeature] && Defaults[.enableLockScreenTimerWidget]
    }

    private func updateVisibility() {
        updateTimerObservation()
        guard shouldDisplayWidget() else {
            LockScreenTimerWidgetPanelManager.shared.hide()
            return
        }
        LockScreenTimerWidgetPanelManager.shared.showWidget()
    }

    private func shouldDisplayWidget() -> Bool {
        guard wantsTimerPresentation else { return false }
        if isPreviewing {
            return timerManager.isTimerActive
        }
        guard isLocked else { return false }
        return timerManager.hasManualTimerRunning
    }
}

@MainActor
final class LockScreenTimerWidgetPanelManager {
    static let shared = LockScreenTimerWidgetPanelManager()
    static let hideAnimationDurationNanoseconds: UInt64 = 360_000_000

    private var window: NSWindow?
    private var hasDelegated = false
    private let animator = LockScreenTimerWidgetAnimator()
    private var hideTask: Task<Void, Never>?
    private(set) var latestFrame: NSRect?
    private var screenChangeObserver: NSObjectProtocol?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var geometrySession: UUID?

    private init() {}

    func showWidget() {
        guard let screen = currentScreen() else { return }
        if geometrySession == nil { registerScreenChangeObservers() }
        let window = ensureWindow()
        let frame = targetFrame(on: screen)
        window.setFrame(frame, display: true)
        updateHostingViewSize(for: window, size: frame.size)
        latestFrame = frame
        window.alphaValue = 1
        window.orderFrontRegardless()
        hideTask?.cancel()
        hideTask = nil
        animator.isPresented = true
        LockScreenPanelManager.shared.notifyTimerWidgetFrameChanged(animated: false)
        LockScreenReminderWidgetPanelManager.existing?.refreshPosition(animated: true)
    }

    func hide(animated: Bool = true) {
        removeScreenChangeObservers()
        guard let window, animator.isPresented || (!animated && hideTask != nil) else { return }
        hideTask?.cancel()
        animator.isPresented = false

        let delay: UInt64 = animated ? Self.hideAnimationDurationNanoseconds : 0
        if delay == 0 {
            window.orderOut(nil)
            hideTask = nil
            latestFrame = nil
            LockScreenPanelManager.shared.notifyTimerWidgetFrameChanged(animated: true)
            LockScreenReminderWidgetPanelManager.existing?.refreshPosition(animated: true)
            return
        }

        hideTask = Task { [weak window, weak self] in
            do { try await Task.sleep(nanoseconds: delay) } catch { return }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                window?.orderOut(nil)
                self?.hideTask = nil
                self?.latestFrame = nil
                LockScreenPanelManager.shared.notifyTimerWidgetFrameChanged(animated: true)
                LockScreenReminderWidgetPanelManager.existing?.refreshPosition(animated: true)
            }
        }
    }


    func refreshPosition(animated: Bool) {
        guard let window, window.isVisible, let screen = currentScreen() else { return }
        let frame = targetFrame(on: screen)
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.22
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                window.animator().setFrame(frame, display: true)
            }
        } else {
            window.setFrame(frame, display: true)
        }
        updateHostingViewSize(for: window, size: frame.size)
        latestFrame = frame
        LockScreenReminderWidgetPanelManager.existing?.refreshPosition(animated: animated)
    }

    func refreshRelativeToMusicPanel(animated: Bool) {
        guard window?.isVisible == true else { return }
        refreshPosition(animated: animated)
    }

    private func ensureWindow() -> NSWindow {
        if let window {
            if window.contentView == nil {
                window.contentView = hostingView()
            }
            return window
        }

        let frame = NSRect(origin: .zero, size: LockScreenTimerWidget.preferredSize)
        let newWindow = NSWindow(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        newWindow.isReleasedWhenClosed = false
        newWindow.isOpaque = false
        newWindow.backgroundColor = .clear
        newWindow.hasShadow = false
        newWindow.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        newWindow.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        newWindow.ignoresMouseEvents = false
        newWindow.isMovable = false
        newWindow.contentView = hostingView()

        ScreenCaptureVisibilityManager.shared.register(newWindow, scope: .entireInterface)

        window = newWindow

        if !hasDelegated {
            SkyLightOperator.shared.delegateWindow(newWindow)
            hasDelegated = true
        }

        return newWindow
    }

    private func hostingView() -> NSHostingView<LockScreenTimerWidget> {
        let view = LockScreenTimerWidget(animator: animator)
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(origin: .zero, size: LockScreenTimerWidget.preferredSize)
        hosting.autoresizingMask = [.width, .height]
        hosting.wantsLayer = true
        hosting.layer?.masksToBounds = true
        hosting.layer?.cornerRadius = LockScreenTimerWidget.cornerRadius
        return hosting
    }

    private func updateHostingViewSize(for window: NSWindow, size: CGSize) {
        window.contentView?.frame = NSRect(origin: .zero, size: NSSize(width: size.width, height: size.height))
    }

    private func targetFrame(on screen: NSScreen) -> NSRect {
        let size = LockScreenTimerWidget.preferredSize
        let originX = screen.frame.midX - (size.width / 2)
        let defaultLowering: CGFloat = -18
        let baseY = screen.frame.midY + 24 + defaultLowering

        let offset = CGFloat(clampedTimerOffset())
        var originY = baseY + offset

        if let weatherFrame = LockScreenWeatherPanelManager.existing?.latestFrame {
            originY = min(originY, weatherFrame.minY - size.height - 20)
        } else {
            let topLimit = screen.frame.maxY - size.height - 72
            originY = min(originY, topLimit)
        }

        if let musicFrame = LockScreenPanelManager.shared.latestFrame {
            let minAllowedY = musicFrame.maxY + 12
            originY = max(originY, minAllowedY)
        }

        let minY = screen.frame.minY + 100
        originY = max(originY, minY)

        return NSRect(x: originX, y: originY, width: size.width, height: size.height)
    }

    private func clampedTimerOffset() -> Double {
        let raw = Defaults[.lockScreenTimerVerticalOffset]
        return min(max(raw, -160), 160)
    }

    private func registerScreenChangeObservers() {
        let session = UUID()
        geometrySession = session
        screenChangeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // queue: .main / AppKit animation completion both run on the
            // main thread; assumeIsolated states that and traps if it ever
            // stops being true, rather than assuming it silently.
            MainActor.assumeIsolated {
                guard let self, self.geometrySession == session else { return }
                self.handleScreenGeometryChange(reason: "screen-parameters")
            }
        }

        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let wakeObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // queue: .main / AppKit animation completion both run on the
            // main thread; assumeIsolated states that and traps if it ever
            // stops being true, rather than assuming it silently.
            MainActor.assumeIsolated {
                guard let self, self.geometrySession == session else { return }
                self.handleScreenGeometryChange(reason: "screens-did-wake")
            }
        }

        workspaceObservers = [wakeObserver]
    }

    private func removeScreenChangeObservers() {
        geometrySession = nil
        if let screenChangeObserver {
            NotificationCenter.default.removeObserver(screenChangeObserver)
            self.screenChangeObserver = nil
        }
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        workspaceObservers.forEach { workspaceCenter.removeObserver($0) }
        workspaceObservers.removeAll()
    }

    private func handleScreenGeometryChange(reason: String) {
        guard window?.isVisible == true else { return }
        refreshPosition(animated: false)
        print("LockScreenTimerWidgetPanelManager: realigned window due to \(reason)")
    }

    private func currentScreen() -> NSScreen? {
        LockScreenDisplayContextProvider.shared.contextSnapshot()?.screen ?? NSScreen.main
    }
}
