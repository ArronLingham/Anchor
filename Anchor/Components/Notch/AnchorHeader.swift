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

import AnchorUtilities
import Defaults
import SwiftUI

extension EnvironmentValues {
    @Entry var notchPopoverArrowEdge: Edge = .bottom
    @Entry var notchContentTopInset: CGFloat = 0
}

struct AnchorHeader: View {
    let cameraGap: CGFloat
    @Environment(\.notchPopoverArrowEdge) private var popoverArrowEdge
    @Default(.notchPinnedOpen) private var pinnedOpen
    @EnvironmentObject var vm: AnchorViewModel
    @ObservedObject var batteryModel = BatteryStatusViewModel.shared
    @ObservedObject var coordinator = AnchorViewCoordinator.shared
    @ObservedObject var clipboardManager = ClipboardManager.shared
    @ObservedObject var timerManager = TimerManager.shared
    @ObservedObject var doNotDisturbManager = DoNotDisturbManager.shared
    @State private var showClipboardPopover = false
    @State private var showTimerPopover = false
    @Default(.enableTimerFeature) var enableTimerFeature
    @Default(.timerDisplayMode) var timerDisplayMode
    @Default(.showClipboardIcon) var showClipboardIcon
    @Default(.clipboardDisplayMode) var clipboardDisplayMode
    @Default(.showBatteryIndicator) var showBatteryIndicator
    @Default(.showBatteryPercentInside) var showBatteryPercentInside
    @Default(.showMinimalisticBatteryIndicator) var showMinimalisticBatteryIndicator
    @Default(.enableMinimalisticUI) var enableMinimalisticUI

    init(cameraGap: CGFloat = 0) {
        self.cameraGap = cameraGap
    }

    var body: some View {
        Group {
            if cameraGap > 0 {
                GeometryReader { geometry in
                    let gap = min(cameraGap, geometry.size.width)
                    let sideWidth = (geometry.size.width - gap) / 2
                    HStack(spacing: 0) {
                        fittingRow(alignment: .trailing) { tabStrip }
                            .frame(width: sideWidth)
                        Color.clear.frame(width: gap)
                            .accessibilityHidden(true)
                        fittingRow(alignment: .leading) { controls }
                            .frame(width: sideWidth)
                    }
                    .frame(height: geometry.size.height)
                }
            } else {
                HStack(spacing: 0) {
                    tabStrip
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)

                    if vm.notchState == .open {
                        Color.clear.frame(width: min(vm.closedNotchSize.width, 300))
                            .accessibilityHidden(true)
                    }

                    controls
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .opacity(vm.notchState == .closed ? 0 : 1)
                .blur(radius: vm.notchState == .closed ? 20 : 0)
                .animation(.smooth.delay(0.1), value: vm.notchState)
                .zIndex(2)
            }
        }
        .foregroundStyle(AnchorDesign.text)
        .environmentObject(vm)
        .onChange(of: coordinator.shouldToggleClipboardPopover) { _, _ in
            // Only toggle if clipboard is enabled
            if Defaults[.enableClipboardManager] {
                switch clipboardDisplayMode {
                case .panel:
                    ClipboardPanelManager.shared.toggleClipboardPanel()
                case .popover:
                    showClipboardPopover.toggle()
                case .separateTab:
                    if coordinator.currentView == .notes {
                        coordinator.currentView = .home
                    } else {
                        coordinator.currentView = .notes
                    }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("ToggleClipboardPopover"))) { _ in
            // Handle keyboard shortcut for popover mode
            if Defaults[.enableClipboardManager] && clipboardDisplayMode == .popover {
                showClipboardPopover.toggle()
            }
        }
        .onChange(of: enableTimerFeature) { _, newValue in
            if !newValue {
                showTimerPopover = false
                vm.isTimerPopoverActive = false
            }
        }
        .onChange(of: timerDisplayMode) { _, mode in
            if mode == .tab {
                showTimerPopover = false
                vm.isTimerPopoverActive = false
            }
        }
    }

    @ViewBuilder
    private var tabStrip: some View {
        if !enableMinimalisticUI && (coordinator.alwaysShowTabs || vm.notchState == .open) {
            TabSelectionView(compact: cameraGap > 0)
        }
    }

    private func fittingRow<Content: View>(alignment: Alignment, @ViewBuilder content: () -> Content) -> some View {
        ViewThatFits(in: .horizontal) {
            content().fixedSize(horizontal: true, vertical: false)
            ScrollView(.horizontal) {
                content()
            }
            .scrollIndicators(.hidden)
        }
        .frame(maxWidth: .infinity, alignment: alignment)
    }

    private var controls: some View {
        HStack(spacing: 4) {
            if vm.notchState == .open {
                dashboardButton
                if cameraGap > 0 {
                    if !enableMinimalisticUI { pinButton }
                    batteryIndicator
                }
            }
            if vm.notchState == .open && !enableMinimalisticUI {

                if Defaults[.enableClipboardManager]
                    && showClipboardIcon
                    && clipboardDisplayMode != .separateTab {
                    Button(action: {
                        // Switch behavior based on display mode
                        switch clipboardDisplayMode {
                        case .panel:
                            ClipboardPanelManager.shared.toggleClipboardPanel()
                        case .popover:
                            showClipboardPopover.toggle()
                        case .separateTab:
                            coordinator.currentView = .notes
                        }
                    }) {
                        Capsule()
                            .fill(AnchorDesign.surface)
                            .frame(width: 30, height: 30)
                            .overlay {
                                Image(systemName: "doc.on.clipboard")
                                    .foregroundColor(.white)
                                    .padding()
                                    .imageScale(.medium)
                            }
                    }
                    .buttonStyle(PlainButtonStyle())
                    .popover(isPresented: $showClipboardPopover, arrowEdge: popoverArrowEdge) {
                        ClipboardPopover()
                    }
                    .onChange(of: showClipboardPopover) { _, isActive in
                        vm.isClipboardPopoverActive = isActive

                        // If popover was closed, trigger a hover recheck
                        if !isActive {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                                vm.shouldRecheckHover.toggle()
                            }
                        }
                    }
                    .onAppear {
                        ClipboardToolsManager.shared.syncPasteboardWatch()
                    }
                }


                if Defaults[.enableTimerFeature] && timerDisplayMode == .popover {
                    Button(action: {
                        withAnimation(.smooth) {
                            showTimerPopover.toggle()
                        }
                    }) {
                        Capsule()
                            .fill(AnchorDesign.surface)
                            .frame(width: 30, height: 30)
                            .overlay {
                                Image(systemName: "timer")
                                    .foregroundColor(.white)
                                    .padding()
                                    .imageScale(.medium)
                            }
                    }
                    .buttonStyle(PlainButtonStyle())
                    .popover(isPresented: $showTimerPopover, arrowEdge: popoverArrowEdge) {
                        TimerPopover()
                    }
                    .onChange(of: showTimerPopover) { _, isActive in
                        vm.isTimerPopoverActive = isActive
                        if !isActive {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                                vm.shouldRecheckHover.toggle()
                            }
                        }
                    }
                }

                if cameraGap == 0 { pinButton }

                if Defaults[.settingsIconInNotch] {
                    Button(action: {
                        SettingsWindowController.shared.showWindow(for: coordinator.currentView)
                    }) {
                        Capsule()
                            .fill(AnchorDesign.surface)
                            .frame(width: 30, height: 30)
                            .overlay {
                                Image(systemName: "gear")
                                    .foregroundColor(.white)
                                    .padding()
                                    .imageScale(.medium)
                            }
                    }
                    .buttonStyle(PlainButtonStyle())
                }

                if Defaults[.showSpaceIndicator] && !shouldSuppressStatusIndicators {
                    SpaceIndicatorBadge(screenName: vm.screen)
                        .frame(width: 30, height: 30)
                }

                // Screen Recording Indicator
                if Defaults[.enableScreenRecordingDetection] && Defaults[.showRecordingIndicator] && !shouldSuppressStatusIndicators {
                    RecordingIndicator()
                        .frame(width: 30, height: 30) // Same size as other header elements
                }

                if Defaults[.enableDoNotDisturbDetection]
                    && Defaults[.showDoNotDisturbIndicator]
                    && doNotDisturbManager.isDoNotDisturbActive
                    && !shouldSuppressStatusIndicators {
                    FocusIndicator()
                        .frame(width: 30, height: 30)
                        .transition(.opacity)
                }
            }

            if cameraGap == 0 { batteryIndicator }
        }
        .font(.system(.headline, design: .rounded))
    }

    private var dashboardButton: some View {
        Button { DashboardWindowController.shared.show() } label: {
            Image(systemName: "square.grid.2x2").frame(width: 30, height: 30)
        }.buttonStyle(.plain).help("Open dashboard")
    }

    private var pinButton: some View {
        // Pin. Always present while the notch is open, because its
        // whole purpose is being reachable at the moment the notch
        // is about to close under you.
        Button {
            Defaults[.notchPinnedOpen].toggle()
        } label: {
            Capsule()
                .fill(pinnedOpen ? AnchorPalette.accent : AnchorDesign.surface)
                .frame(width: 30, height: 30)
                .overlay { Capsule().strokeBorder(AnchorDesign.accent.opacity(pinnedOpen ? 0.72 : 0)) }
                .overlay {
                    Image(systemName: pinnedOpen ? "pin.fill" : "pin")
                        .foregroundStyle(pinnedOpen ? AnchorPalette.onAccent : AnchorDesign.text)
                        .padding()
                        .imageScale(.medium)
                        .rotationEffect(.degrees(pinnedOpen ? 0 : 32))
                }
        }
        .buttonStyle(PlainButtonStyle())
        .help(pinnedOpen
              ? "Unpin — the notch closes normally again (⌘⇧K)"
              : "Pin open — stops the notch closing when you click away or type (⌘⇧K)")
    }

    @ViewBuilder
    private var batteryIndicator: some View {
        if vm.notchState == .open && showBatteryIndicator {
            if enableMinimalisticUI {
                // In minimalistic notch mode, show the battery pill only when
                // showMinimalisticBatteryIndicator is enabled (and not DI mode).
                if !shouldUseDynamicIslandMode(for: vm.screen) && showMinimalisticBatteryIndicator {
                    MinimalisticBatteryView(
                        levelBattery: batteryModel.levelBattery,
                        isPluggedIn: batteryModel.isPluggedIn,
                        isCharging: batteryModel.isCharging,
                        isInLowPowerMode: batteryModel.isInLowPowerMode,
                        bodyWidth: 28,
                        bodyHeight: 14,
                        isForNotification: false,
                        showPercentInside: showBatteryPercentInside
                    )
                    .padding(.trailing, 4)
                    .transition(.opacity.combined(with: .scale(scale: 0.85)))
                }
            } else {
                AnchorBatteryView(
                    batteryWidth: 30,
                    isCharging: batteryModel.isCharging,
                    isInLowPowerMode: batteryModel.isInLowPowerMode,
                    isPluggedIn: batteryModel.isPluggedIn,
                    levelBattery: batteryModel.levelBattery,
                    maxCapacity: batteryModel.maxCapacity,
                    timeToFullCharge: batteryModel.timeToFullCharge,
                    isForNotification: false
                )
            }
        }
    }
}

private extension AnchorHeader {
    var shouldSuppressStatusIndicators: Bool {
        Defaults[.settingsIconInNotch]
            && Defaults[.enableClipboardManager]
            && Defaults[.showClipboardIcon]
            && Defaults[.enableTimerFeature]
    }
}

#Preview {
    AnchorHeader()
        .environmentObject(AnchorViewModel())
}
