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
import SwiftUI
import SkyLightWindow
import QuartzCore
import Defaults
import Combine

@MainActor
final class LockScreenReminderWidgetPanelManager {
    private static weak var existingInstance: LockScreenReminderWidgetPanelManager?
    static let shared: LockScreenReminderWidgetPanelManager = {
        let manager = LockScreenReminderWidgetPanelManager()
        existingInstance = manager
        return manager
    }()
    static var existing: LockScreenReminderWidgetPanelManager? { existingInstance }

    private var window: NSWindow?
    private var hasDelegated = false
    private var screenChangeObserver: NSObjectProtocol?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var geometrySession: UUID?

    var isVisible: Bool {
        window?.isVisible == true
    }

    private let calendarConsumerID = UUID()
    private var preferences = Set<AnyCancellable>()
    private var reminderObservation: AnyCancellable?
    private var refreshTask: Task<Void, Never>?
    private var presentationSession: UUID?
    private var isLocked = false
    private var displayedSnapshot: LockScreenReminderWidgetSnapshot?

    private init() {
        for key in [Defaults.Key<Bool>.enableLockScreenReminderWidget, .hideCompletedReminders, .hideAllDayEvents] {
            Defaults.publisher(key, options: [])
                .receive(on: DispatchQueue.main)
                .sink { [weak self] change in
                    guard let self else { return }
                    if key.name == Defaults.Keys.enableLockScreenReminderWidget.name, !change.newValue {
                        self.stopPresentation()
                    }
                    self.reconcilePresentation()
                }
                .store(in: &preferences)
        }
        Publishers.Merge(
            Defaults.publisher(.reminderLeadTime, options: []).map { _ in () },
            Defaults.publisher(.reminderSneakPeekDuration, options: []).map { _ in () }
        )
        .merge(with: Defaults.publisher(.lockScreenReminderChipStyle, options: []).map { _ in () })
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in self?.refreshReminder() }
        .store(in: &preferences)

        Defaults.publisher(.lockScreenReminderWidgetHorizontalAlignment, options: []).map { _ in () }
            .merge(with: Defaults.publisher(.lockScreenReminderWidgetVerticalOffset, options: []).map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshPosition(animated: true) }
            .store(in: &preferences)
    }

    func handleLockStateChange(isLocked: Bool) {
        self.isLocked = isLocked
        reconcilePresentation()
    }

    private var wantsPresentation: Bool {
        isLocked && Defaults[.enableLockScreenReminderWidget]
    }

    private func reconcilePresentation() {
        guard wantsPresentation else {
            stopPresentation()
            return
        }
        if presentationSession == nil {
            let session = UUID()
            presentationSession = session
            let calendar = CalendarManager.shared
            calendar.setConsumer(.lockScreenReminder, id: calendarConsumerID, mounted: true)
            reminderObservation = calendar.$lockScreenReminders
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard let self, self.presentationSession == session else { return }
                    self.refreshReminder()
                }
        }
        refreshReminder()
    }

    private func stopPresentation() {
        if presentationSession != nil {
            presentationSession = nil
            reminderObservation = nil
            CalendarManager.shared.setConsumer(.lockScreenReminder, id: calendarConsumerID, mounted: false)
        }
        refreshTask?.cancel()
        refreshTask = nil
        hide()
    }

    private func refreshReminder() {
        refreshTask?.cancel()
        refreshTask = nil
        guard let session = presentationSession, wantsPresentation else { return }
        let now = Date()
        let reminder = CalendarManager.shared.lockScreenReminders
            .filter { event in
                guard event.start > now, case let .reminder(completed) = event.type else { return false }
                return !(Defaults[.hideCompletedReminders] && completed)
                    && !(Defaults[.hideAllDayEvents] && event.isAllDay)
            }
            .min { $0.start < $1.start }

        guard let reminder else {
            hide()
            return
        }
        let remaining = reminder.start.timeIntervalSince(now)
        let leadSeconds = TimeInterval(max(1, Defaults[.reminderLeadTime])) * 60
        if remaining <= leadSeconds, SystemActivityGate.sessionLockStatus() == true {
            let criticalWindow = TimeInterval(Defaults[.reminderSneakPeekDuration])
            let isCritical = remaining <= criticalWindow
            let minutes = Int(ceil(remaining / 60))
            let remainingText = minutes == 1
                ? String(format: String(localized: "in %@"), String(localized: "1 min"))
                : "\(String(localized: "in \(minutes)")) \(String(localized: "min"))"
            let calendarColor = NSColor(Color(nsColor: reminder.calendar.color).ensureMinimumBrightness(factor: 0.7))
            let snapshot = LockScreenReminderWidgetSnapshot(
                title: reminder.title.isEmpty ? String(localized: "Upcoming Reminder") : reminder.title,
                eventTimeText: reminder.start.formatted(date: .omitted, time: .shortened),
                relativeDescription: remainingText,
                accent: .init(nsColor: isCritical ? .systemRed : calendarColor),
                chipStyle: Defaults[.lockScreenReminderChipStyle],
                isCritical: isCritical,
                iconName: isCritical ? ReminderLiveActivityManager.criticalIconName : ReminderLiveActivityManager.standardIconName
            )
            if displayedSnapshot != snapshot || !isVisible {
                render(snapshot: snapshot)
                displayedSnapshot = snapshot
            }
            scheduleReminderRefresh(after: min(remaining - Double(minutes - 1) * 60,
                isCritical ? remaining : remaining - criticalWindow), session: session)
        } else {
            hide()
            scheduleReminderRefresh(after: remaining > leadSeconds ? remaining - leadSeconds : remaining, session: session)
        }
    }

    private func scheduleReminderRefresh(after delay: TimeInterval, session: UUID) {
        refreshTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0.05, delay))) } catch { return }
            guard let self, !Task.isCancelled, self.presentationSession == session else { return }
            self.refreshTask = nil
            self.refreshReminder()
        }
    }

    private func hide() {
        displayedSnapshot = nil
        removeScreenChangeObservers()
        guard let window else { return }
        window.orderOut(nil)
        window.contentView = nil
    }

    func refreshPosition(animated: Bool) {
        guard let window, window.isVisible, let screen = currentScreen() else { return }
        let target = frame(for: window.frame.size, on: screen)
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.22
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                window.animator().setFrame(target, display: true)
            }
        } else {
            window.setFrame(target, display: true)
        }
    }

    private func render(snapshot: LockScreenReminderWidgetSnapshot) {
        guard let screen = currentScreen() else { return }

        let view = LockScreenReminderWidget(snapshot: snapshot)
        let hostingView = NSHostingView(rootView: view)
        let fittingSize = hostingView.fittingSize
        hostingView.frame = NSRect(origin: .zero, size: fittingSize)

        let window = ensureWindow()
        window.setFrame(frame(for: fittingSize, on: screen), display: true)
        window.contentView = hostingView

        if geometrySession == nil { registerScreenChangeObservers() }
        window.orderFrontRegardless()
    }

    private func ensureWindow() -> NSWindow {
        if let window {
            return window
        }

        let frame = NSRect(origin: .zero, size: CGSize(width: 220, height: 48))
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
        newWindow.ignoresMouseEvents = true
        newWindow.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        newWindow.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]

        ScreenCaptureVisibilityManager.shared.register(newWindow, scope: .entireInterface)

        window = newWindow
        if !hasDelegated {
            SkyLightOperator.shared.delegateWindow(newWindow)
            hasDelegated = true
        }
        return newWindow
    }

    private func frame(for size: CGSize, on screen: NSScreen) -> NSRect {
        let screenFrame = screen.frame
        let horizontalPadding: CGFloat = 24
        let alignment = Defaults[.lockScreenReminderWidgetHorizontalAlignment].lowercased()
        let originX: CGFloat

        switch alignment {
        case "leading", "left":
            originX = screenFrame.minX + horizontalPadding
        case "trailing", "right":
            originX = screenFrame.maxX - size.width - horizontalPadding
        default:
            originX = screenFrame.midX - (size.width / 2)
        }
        let musicTop = LockScreenPanelManager.shared.latestFrame?.maxY ?? (screenFrame.midY - 32)
        let timerFrame = LockScreenTimerWidgetPanelManager.shared.latestFrame

        let marginAboveMusic: CGFloat = 16
        let marginAboveTimer: CGFloat = 24
        let marginBelowWeather: CGFloat = 16

        let baseLowerBound = musicTop + marginAboveMusic
        let timerLowerBound = timerFrame.map { $0.maxY + marginAboveTimer }
        let minYFloor = screenFrame.minY + 80
        let lowerBound = max(timerLowerBound ?? baseLowerBound, minYFloor)

        let defaultWeatherBottom = screenFrame.midY + (screenFrame.height * 0.14)
        let minimumWeatherBottom = lowerBound + size.height + marginBelowWeather
        let weatherBottom = LockScreenWeatherPanelManager.existing?.latestFrame?.minY ?? min(screenFrame.maxY - 120, max(defaultWeatherBottom, minimumWeatherBottom))

        let upperBound = weatherBottom - marginBelowWeather - size.height
        let clampedUpperBound = max(upperBound, lowerBound)

        let prefersTopAlignment = timerFrame != nil
        var proposedY: CGFloat

        if prefersTopAlignment {
            proposedY = clampedUpperBound
        } else {
            proposedY = (lowerBound + clampedUpperBound) / 2
        }

        let rawOffset = CGFloat(Defaults[.lockScreenReminderWidgetVerticalOffset])
        let clampedOffset = min(max(rawOffset, -160), 160)
        proposedY = max(lowerBound, min(proposedY + clampedOffset, clampedUpperBound))

        return NSRect(x: originX, y: proposedY, width: size.width, height: size.height)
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
        print("LockScreenReminderWidgetPanelManager: realigned window due to \(reason)")
    }

    private func currentScreen() -> NSScreen? {
        LockScreenDisplayContextProvider.shared.contextSnapshot()?.screen ?? NSScreen.main
    }
}

