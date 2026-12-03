/*
 * Anchor
 * Derived from Atoll (DynamicIsland), itself derived from boring.notch.
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * Originally from boring.notch project
 * Modified and adapted for Atoll (DynamicIsland)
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

import SwiftUI
import Defaults
import AppKit

struct TabModel: Identifiable {
    let id: String
    let label: String
    let icon: String
    let view: NotchViews
    let accentColor: Color?

    init(label: String, icon: String, view: NotchViews, accentColor: Color? = nil) {
        self.id = "system-\(view)-\(label)"
        self.label = label
        self.icon = icon
        self.view = view
        self.accentColor = accentColor
    }
}

struct TabSelectionView: View {
    var cameraGap: CGFloat = 0
    @ObservedObject var coordinator = AnchorViewCoordinator.shared
    @Default(.enableTimerFeature) var enableTimerFeature
    @Default(.timerDisplayMode) var timerDisplayMode
    @Default(.showCalendar) private var showCalendar
    @Default(.showStandardMediaControls) private var showStandardMediaControls
    @Default(.enableMinimalisticUI) private var enableMinimalisticUI
    @Default(.enableShelfFeature) private var shelfFeatureEnabled
    @Default(.enableShelf) private var showShelfInNotch
    @Namespace var animation
    
    private var tabs: [TabModel] {
        var tabsArray: [TabModel] = []

        if homeTabVisible {
            tabsArray.append(TabModel(label: "Home", icon: "house.fill", view: .home))
        }

        if enableTimerFeature && timerDisplayMode == .tab {
            tabsArray.append(TabModel(label: "Timer", icon: "timer", view: .timer))
        }

        if Defaults[.enableNotes] || (Defaults[.enableClipboardManager] && Defaults[.clipboardDisplayMode] == .separateTab) {
            let label = Defaults[.enableNotes] ? "Notes" : "Clipboard"
            let icon = Defaults[.enableNotes] ? "note.text" : "doc.on.clipboard"
            tabsArray.append(TabModel(label: label, icon: icon, view: .notes))
        }
        if Defaults[.enableTerminalFeature] {
            tabsArray.append(TabModel(label: "Terminal", icon: "apple.terminal", view: .terminal))
        }
        if Defaults[.enableLyrics] {
            tabsArray.append(TabModel(label: "Lyrics", icon: "quote.bubble", view: .lyrics))
        }
        if shelfFeatureEnabled && showShelfInNotch {
            tabsArray.append(TabModel(label: "Shelf", icon: "tray.full", view: .shelf))
        }
        if Defaults[.enableSystemStats] {
            tabsArray.append(TabModel(label: "Stats", icon: "chart.line.uptrend.xyaxis", view: .stats))
        }
        if Defaults[.enableNotificationMirroring] {
            tabsArray.append(TabModel(label: "Alerts", icon: "bell.badge", view: .notifications))
        }
        if Defaults[.enableTodoFeature] {
            tabsArray.append(TabModel(label: "To-Do", icon: "checklist", view: .todo))
        }
        if Defaults[.enableCameraMirror] {
            tabsArray.append(TabModel(label: "Mirror", icon: "video.fill", view: .cameraMirror))
        }
        if Defaults[.enableAIAssistant] {
            tabsArray.append(TabModel(label: "Gemini", icon: "sparkles", view: .gemini))
        }
        return tabsArray
    }

    var body: some View {
        let availableTabs = tabs
        Group {
            if cameraGap > 0 {
                let split = availableTabs.index(availableTabs.startIndex, offsetBy: (availableTabs.count + 1) / 2)
                GeometryReader { geometry in
                    let gap = min(cameraGap, geometry.size.width)
                    let wing = (geometry.size.width - gap) / 2
                    HStack(spacing: 0) {
                        tabButtons(availableTabs[..<split])
                            .frame(width: wing, alignment: .trailing)
                            .clipped()
                        Color.clear.frame(width: gap)
                            .accessibilityHidden(true)
                        tabButtons(availableTabs[split...])
                            .frame(width: wing, alignment: .leading)
                            .clipped()
                    }
                    .frame(height: geometry.size.height)
                }
            } else {
                tabButtons(availableTabs[...])
                    .clipShape(Capsule())
            }
        }
        .onAppear {
            ensureValidSelection(with: availableTabs)
        }
    }

    private func tabButtons(_ tabs: ArraySlice<TabModel>) -> some View {
        HStack(spacing: cameraGap > 0 ? 6 : 24) {
            ForEach(tabs) { tab in
                let isSelected = isSelected(tab)
                let activeAccent = tab.accentColor ?? .white

                // Render the tab button
                TabButton(label: tab.label, icon: tab.icon, selected: isSelected) {
                    coordinator.currentView = tab.view
                }
                .accessibilityLabel(tab.label)
                .help(tab.label)
                .contextMenu {
                    Button("\(tab.label) Settings...") {
                        SettingsWindowController.shared.showWindow(for: tab.view)
                    }
                }
                .frame(width: cameraGap > 0 ? 28 : nil, height: 26)
                .foregroundStyle(isSelected ? activeAccent : .gray)
                .background {
                    if cameraGap > 0 {
                        Capsule()
                            .fill(isSelected ? activeAccent.opacity(0.18) : .clear)
                    } else if isSelected {
                        Capsule()
                            .fill((tab.accentColor ?? Color(nsColor: .secondarySystemFill)).opacity(0.25))
                            .shadow(color: (tab.accentColor ?? .clear).opacity(0.4), radius: 8)
                            .matchedGeometryEffect(id: "capsule", in: animation)
                    } else {
                        Capsule()
                            .fill(Color.clear)
                            .matchedGeometryEffect(id: "capsule", in: animation)
                            .hidden()
                    }
                }
            }
        }
    }



    private var homeTabVisible: Bool {
        if enableMinimalisticUI {
            return true
        }
        return showStandardMediaControls || showCalendar
    }

    private func isSelected(_ tab: TabModel) -> Bool {
        coordinator.currentView == tab.view
    }

    private func ensureValidSelection(with tabs: [TabModel]) {
        guard !tabs.isEmpty else { return }
        if tabs.contains(where: { isSelected($0) }) {
            return
        }
        guard let first = tabs.first else { return }
        coordinator.currentView = first.view
    }
}

#Preview {
    AnchorHeader().environmentObject(AnchorViewModel())
}
