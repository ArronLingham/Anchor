//
//  SettingsView.swift
//  DynamicIsland
//
//  Created by Richard Kunkli on 07/08/2024.
//
import AppKit
import AnchorUtilities
import AVFoundation
import Combine
import Defaults
import EventKit
import KeyboardShortcuts
import LaunchAtLogin
import LottieUI
import Sparkle
import SwiftUI
import SwiftUIIntrospect
import UniformTypeIdentifiers

/// Groups for organizing settings tabs in the sidebar.
enum SettingsTabGroup: String, CaseIterable, Identifiable {
    case core
    case workspace
    case notch
    case mediaAndDisplay
    case productivity
    case system
    case integrations
    case developer
    case info

    var id: String { rawValue }

    /// Display title for the section header.  `nil` means no visible header.
    var title: String? {
        switch self {
        case .core:             return nil
        case .workspace:        return String(localized: "Workspace")
        case .notch:            return String(localized: "Notch & Lock Screen")
        case .mediaAndDisplay:  return String(localized: "Sound & Display")
        case .productivity:     return String(localized: "Productivity")
        case .system:           return String(localized: "System")
        case .integrations:     return String(localized: "Connections & AI")
        case .developer:        return String(localized: "Developer")
        case .info:             return nil
        }
    }
}

enum SettingsTab: String, CaseIterable, Identifiable {
    case features
    case connections
    case general
    case liveActivities
    case appearance
    case lockScreen
    case media
    case vinyl
    case devices
    case timer
    case calendar
    case hudAndOSD
    case battery
    case menuBar
    case dictation
    case launcher
    case docks
    case workspaceModes
    case claudeUsage
    case clipboard
    case downloads
    case shortcuts
    case notes
    case todo
    case cleanup
    case gemini
    case terminal
    case gitCommit
    case about

    var id: String { rawValue }

    /// Which sidebar group this tab belongs to.
    var group: SettingsTabGroup {
        switch self {
        case .general, .appearance, .features, .shortcuts:                   return .core
        case .launcher, .docks, .workspaceModes:                             return .workspace
        case .liveActivities, .lockScreen:                                  return .notch
        case .media, .devices, .vinyl, .hudAndOSD:                            return .mediaAndDisplay
        case .timer, .calendar, .notes, .todo, .clipboard, .dictation:        return .productivity
        case .battery, .menuBar, .downloads, .cleanup:                        return .system
        case .gemini, .connections:                                         return .integrations
        case .terminal, .gitCommit, .claudeUsage:                             return .developer
        case .about:                                                        return .info
        }
    }

    var title: String {
        switch self {
        case .features: return "Features & Tools"
        case .connections: return "Connections"
        case .general: return String(localized: "General")
        case .liveActivities: return String(localized: "Live Activities")
        case .appearance: return String(localized: "Appearance")
        case .lockScreen: return String(localized: "Lock Screen")
        case .media: return String(localized: "Media")
        case .vinyl: return String(localized: "Vinyl")
        case .devices: return String(localized: "Bluetooth Devices")
        case .timer: return String(localized: "Timer")
        case .calendar: return String(localized: "Calendar")
        case .hudAndOSD: return String(localized: "Volume & Brightness")
        case .battery: return String(localized: "Battery")
        case .menuBar: return String(localized: "Menu Bar")
        case .dictation: return String(localized: "Dictation")
        case .docks: return String(localized: "Docks")
        case .workspaceModes: return String(localized: "Workspace Modes")
        case .launcher: return String(localized: "Launcher")
        case .claudeUsage: return String(localized: "AI Usage & Recovery")
        case .clipboard: return String(localized: "Clipboard")
        case .downloads: return String(localized: "Downloads")
        case .shortcuts: return String(localized: "Shortcuts")
        case .notes: return String(localized: "Notes")
        case .todo: return String(localized: "To-Do")
        case .cleanup: return String(localized: "Maintenance")
        case .gemini: return String(localized: "AI Assistant")
        case .terminal: return String(localized: "Terminal")
        case .gitCommit: return String(localized: "Daily Commit")
        case .about: return String(localized: "About")
        }
    }

    var systemImage: String {
        switch self {
        case .features: return "square.grid.2x2"
        case .connections: return "link"
        case .general: return "gear"
        case .liveActivities: return "waveform.path.ecg"
        case .appearance: return "paintpalette"
        case .lockScreen: return "lock.laptopcomputer"
        case .media: return "play.laptopcomputer"
        case .vinyl: return "opticaldisc"
        case .devices: return "headphones"
        case .timer: return "timer"
        case .calendar: return "calendar"
        case .hudAndOSD: return "dial.medium.fill"
        case .battery: return "battery.100.bolt"
        case .menuBar: return "menubar.rectangle"
        case .dictation: return "mic.fill"
        case .docks: return "dock.rectangle"
        case .workspaceModes: return "rectangle.3.group"
        case .launcher: return "square.grid.3x3.fill"
        case .claudeUsage: return "hourglass"
        case .clipboard: return "clipboard"
        case .downloads: return "square.and.arrow.down"
        case .shortcuts: return "keyboard"
        case .notes: return "note.text"
        case .todo: return "checklist"
        case .cleanup: return "wrench.and.screwdriver"
        case .gemini: return "sparkles"
        case .terminal: return "apple.terminal"
        case .gitCommit: return "arrow.triangle.branch"
        case .about: return "info.circle"
        }
    }

    func highlightID(for title: String) -> String {
        "\(rawValue)-\(title)"
    }
}

private struct SettingsSearchEntry: Identifiable {
    let tab: SettingsTab
    let title: String
    let keywords: [String]
    let highlightID: String?

    var id: String { "\(tab.rawValue)-\(title)" }
}

final class SettingsHighlightCoordinator: ObservableObject {
    struct ScrollRequest: Identifiable, Equatable {
        let id: String
        fileprivate let tab: SettingsTab
    }

    @Published fileprivate var pendingScrollRequest: ScrollRequest?
    @Published private(set) var activeHighlightID: String?

    private var clearWorkItem: DispatchWorkItem?

    /// Scroll to and highlight one row, by its highlight id.
    ///
    /// Used by the sidebar's section rows, which know the id of the first row
    /// in the section but have no `SettingsSearchEntry` to hand.
    func focus(onHighlightID highlightID: String, in tab: SettingsTab) {
        pendingScrollRequest = ScrollRequest(id: highlightID, tab: tab)
        activateHighlight(id: highlightID)
    }

    fileprivate func focus(on entry: SettingsSearchEntry) {
        guard let highlightID = entry.highlightID else { return }
        pendingScrollRequest = ScrollRequest(id: highlightID, tab: entry.tab)
        activateHighlight(id: highlightID)
    }

    func consumeScrollRequest(_ request: ScrollRequest) {
        guard pendingScrollRequest?.id == request.id else { return }
        pendingScrollRequest = nil
    }

    private func activateHighlight(id: String) {
        activeHighlightID = id
        clearWorkItem?.cancel()

        let workItem = DispatchWorkItem { [weak self] in
            guard self?.activeHighlightID == id else { return }
            self?.activeHighlightID = nil
        }

        clearWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: workItem)
    }
}

private struct SettingsHighlightModifier: ViewModifier {
    let id: String
    @EnvironmentObject private var highlightCoordinator: SettingsHighlightCoordinator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isActive: Bool {
        highlightCoordinator.activeHighlightID == id
    }

    func body(content: Content) -> some View {
        content
            .id(id)
            .background {
                AnchorCorners.rectangle(cornerRadius: 12)
                    .fill(AnchorDesign.accent.opacity(isActive ? 0.08 : 0))
                    .overlay {
                        AnchorCorners.rectangle(cornerRadius: 12)
                            .stroke(AnchorDesign.accent.opacity(isActive ? 0.8 : 0), lineWidth: 2)
                    }
                    .padding(-4)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: isActive)
            }
    }
}

extension View {
    func settingsHighlight(id: String) -> some View {
        modifier(SettingsHighlightModifier(id: id))
            .containerValue(\.anchorSettingsID, id)
    }

    @ViewBuilder
    func settingsHighlightIfPresent(_ id: String?) -> some View {
        if let id {
            settingsHighlight(id: id)
        } else {
            self
        }
    }
}

private struct SettingsForm<Content: View>: View {
    let tab: SettingsTab
    @ViewBuilder var content: () -> Content

    @EnvironmentObject private var highlightCoordinator: SettingsHighlightCoordinator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { proxy in
            content()
                .onReceive(highlightCoordinator.$pendingScrollRequest.compactMap { request -> SettingsHighlightCoordinator.ScrollRequest? in
                    guard let request, request.tab == tab else { return nil }
                    return request
                }) { request in
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                        proxy.scrollTo(request.id, anchor: .center)
                    }
                    highlightCoordinator.consumeScrollRequest(request)
                }
        }
    }
}

struct SettingsView: View {
    @ObservedObject private var workspace = UtilityWorkspace.shared
    @ObservedObject private var navigation = SettingsNavigationState.shared
    @State private var searchText: String = ""
    @Default(.enableMinimalisticUI) var enableMinimalisticUI

    let updaterController: SPUStandardUpdaterController?

    init(updaterController: SPUStandardUpdaterController? = nil) {
        self.updaterController = updaterController
    }

    var body: some View {
        Group {
            if workspace.controlsVisible { UtilityControlsView() }
            else { primarySettings }
        }
        .onChange(of: navigation.requestID) { _, _ in searchText = "" }
    }

    private var primarySettings: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    Image(systemName: "mountain.2.fill").font(.system(size: 22)).foregroundStyle(AnchorDesign.accent)
                        .frame(width: 44, height: 44).background(AnchorSurface(depth: .raised, radius: 14))
                        .anchorCornerContainer(radius: 14)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("ANCHOR").font(.system(size: 10, weight: .bold)).tracking(3).foregroundStyle(AnchorDesign.muted)
                        Text("Settings").font(.system(size: 21, weight: .semibold, design: .rounded))
                    }
                }.padding(.horizontal, 20).padding(.top, 28)
                SettingsSidebarSearchBar(text: $searchText, suggestions: searchSuggestions, onSuggestionSelected: handleSearchSuggestionSelection)
                    .padding(.horizontal, 14)
                List {
                    if groupedFilteredTabs.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("No matching settings", systemImage: "magnifyingglass")
                                .font(.callout.weight(.semibold))
                            Text("Try a feature name, a control, or a permission.")
                                .font(.caption).foregroundStyle(.secondary)
                            Button("Clear search") { searchText = "" }
                        }
                        .padding(.vertical, 12)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                    ForEach(groupedFilteredTabs, id: \.group) { section in
                        Section {
                            ForEach(section.tabs) { tab in
                                Button { searchText = ""; navigation.selectedTab = tab } label: {
                                    sidebarRow(for: tab)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal, 10).padding(.vertical, 5)
                                        .background {
                                            if tab == resolvedSelection { AnchorSurface(depth: .raised, radius: 12) }
                                        }
                                }.buttonStyle(.plain)
                                    .accessibilityAddTraits(tab == resolvedSelection ? .isSelected : [])
                                    .listRowInsets(EdgeInsets(top: 3, leading: 8, bottom: 3, trailing: 8))
                                    .listRowBackground(Color.clear)
                                    .listRowSeparator(.hidden)
                            }
                        } header: {
                            if let title = section.group.title {
                                Text(title.uppercased()).font(.system(size: 10, weight: .semibold)).tracking(0.7).foregroundStyle(AnchorDesign.muted)
                            }
                        }
                    }
                }.listStyle(.plain).scrollContentBackground(.hidden)
                Button { DashboardWindowController.shared.show() } label: {
                    Label("Open dashboard", systemImage: "square.grid.2x2").frame(maxWidth: .infinity)
                }.padding(.horizontal, 16).padding(.bottom, 18)
            }.frame(width: 238).background(AnchorDesign.canvas.opacity(0.65))
            Rectangle().fill(AnchorDesign.edge).frame(width: 1)
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 12) {
                    AnchorPageHeader(title: resolvedSelection.title, subtitle: settingsSubtitle, symbol: resolvedSelection.systemImage)
                    sectionMenu
                }
                .padding(.horizontal, 28).padding(.top, 24).padding(.bottom, 20)
                Rectangle().fill(AnchorDesign.edge).frame(height: 1).padding(.horizontal, 28)
                detailView(for: resolvedSelection).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(AnchorCanvas().ignoresSafeArea())
        .environmentObject(navigation.highlightCoordinator)
        .formStyle(AnchorFormStyle())
        .frame(minWidth: 900, idealWidth: 980, minHeight: 640)
        .anchorTheme()
        .onAppear { SettingsWindowController.shared.updateTitle(for: resolvedSelection) }
        .onChange(of: resolvedSelection) { _, tab in SettingsWindowController.shared.updateTitle(for: tab) }
        .onChange(of: searchText) { _, newValue in
            let matches = tabsMatchingSearch(newValue)
            guard let firstMatch = matches.first else { return }
            if !matches.contains(resolvedSelection) { navigation.selectedTab = firstMatch }
        }
    }

    private var settingsSubtitle: String {
        switch resolvedSelection {
        case .general: return "Startup, notch behavior, input, and system alerts."
        case .appearance: return "Notch dimensions, animation, artwork, and color."
        case .features: return "Discover tools and choose your dashboard favorites."
        case .connections: return "Connection status, account access, and repair actions."
        case .shortcuts: return "Set the keys you use to open and control Anchor."
        case .launcher: return "App search, the switcher, widgets, and quicklinks."
        case .docks: return "Create and arrange app docks across your displays."
        case .workspaceModes: return "Save app layouts and switch them by context."
        case .liveActivities: return "Choose the activity and privacy indicators in the notch."
        case .hudAndOSD: return "Choose how volume and brightness controls appear."
        case .clipboard: return "Capture, retention, privacy, and backup of copied items."
        case .lockScreen: return "Choose widgets, materials, and information shown while locked."
        case .timer: return "Timer controls, focus sessions, presets, and sounds."
        case .media: return "Playback, per-app audio, input, and external displays."
        case .devices: return "Connection notifications and headphone battery indicators."
        case .vinyl: return "A desktop record widget for the music you play."
        case .calendar: return "Choose calendars, events, and meeting behavior."
        case .notes: return "Quick notes and optional Apple Notes synchronization."
        case .todo: return "Task sorting, appearance, and Reminders synchronization."
        case .dictation: return "Voice capture, text insertion, and dictation feedback."
        case .menuBar: return "Resource readouts and menu bar organization."
        case .battery: return "Charge information, history, and battery notifications."
        case .downloads: return "Choose how Anchor detects and presents downloads."
        case .cleanup: return "Review reclaimable storage and available app updates."
        case .gemini: return "Choose an AI provider, model, and account credentials."
        case .claudeUsage: return "Usage-limit notifications and optional session recovery."
        case .terminal: return "Shell, text, colors, and terminal input."
        case .gitCommit: return "Choose repositories and a daily commit schedule."
        case .about: return "Version, updates, credits, and support."

        }
    }

    private var resolvedSelection: SettingsTab {
        availableTabs.contains(navigation.selectedTab) ? navigation.selectedTab : (availableTabs.first ?? .general)
    }

    private var filteredTabs: [SettingsTab] {
        tabsMatchingSearch(searchText)
    }

    @ViewBuilder
    private var sectionMenu: some View {
        let sections = SettingsSectionIndex.sections(for: resolvedSelection)
        if !sections.isEmpty {
            Menu {
                ForEach(sections) { entry in
                    Button(entry.title) {
                        navigation.highlightCoordinator.focus(
                            onHighlightID: resolvedSelection.highlightID(for: entry.anchor),
                            in: resolvedSelection)
                    }
                }
            } label: {
                Label("Sections", systemImage: "list.bullet")
            }
            .fixedSize()
            .help("Jump to a section in \(resolvedSelection.title)")
        }
    }

    @ViewBuilder
    private func sidebarIcon(for tab: SettingsTab) -> some View {
        Image(systemName: tab.systemImage)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(tab == resolvedSelection ? AnchorDesign.accent : AnchorDesign.muted)
            .frame(width: 28, height: 28)
            .background(AnchorSurface(depth: .inset, radius: 9))
    }

    @ViewBuilder
    private func sidebarRow(for tab: SettingsTab) -> some View {
        HStack(spacing: 10) {
            sidebarIcon(for: tab)
            Text(LocalizedStringKey(tab.title))
            if tab == .downloads {
                Spacer()
                Text("BETA")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(AnchorDesign.canvas)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule()
                            .fill(AnchorDesign.accent)
                    )

            }
        }
        .padding(.vertical, 4)
    }

    private var availableTabs: [SettingsTab] {
        // Keep task-related panes together. Section shortcuts live in the
        // pane header so choosing a pane never shifts the sidebar below it.
        let ordered: [SettingsTab] = [
            .general, .appearance, .features, .shortcuts,
            .launcher, .docks, .workspaceModes,
            .liveActivities, .lockScreen,
            .media, .hudAndOSD, .devices, .vinyl,
            .timer, .calendar, .todo, .notes, .clipboard, .dictation,
            .menuBar, .battery, .downloads, .cleanup,
            .connections, .gemini,
            .terminal, .gitCommit, .claudeUsage,
            .about
        ]

        // This array is what draws the sidebar. Adding a `SettingsTab` case
        // with a view, an icon and a tint is *not* enough — a tab missing from
        // here is invisible, with no build error and no other symptom. Five had
        // gone missing that way, including Claude Usage, which had never been
        // reachable at all.
        assert(
            Set(SettingsTab.allCases).subtracting(ordered).isEmpty,
            """
            SettingsTab cases missing from availableTabs: \
            \(Set(SettingsTab.allCases).subtracting(ordered).map(\.rawValue).sorted())
            """)

        return ordered.filter { isTabVisible($0) }
    }

    /// Groups the filtered tabs into sidebar sections, preserving both
    /// the group order and the per-group tab order from `availableTabs`.
    private var groupedFilteredTabs: [(group: SettingsTabGroup, tabs: [SettingsTab])] {
        let visible = filteredTabs
        var result: [(group: SettingsTabGroup, tabs: [SettingsTab])] = []

        for group in SettingsTabGroup.allCases {
            let tabs = visible.filter { $0.group == group }
            if !tabs.isEmpty {
                result.append((group: group, tabs: tabs))
            }
        }

        return result
    }

    private func tabsMatchingSearch(_ query: String) -> [SettingsTab] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return availableTabs }

        let entryMatches = searchEntries(matching: trimmed)
        let matchingTabs = Set(entryMatches.map(\.tab))

        return availableTabs.filter { tab in
            tab.title.localizedCaseInsensitiveContains(trimmed) || matchingTabs.contains(tab)
        }
    }

    private var searchSuggestions: [SettingsSearchEntry] {
        Array(searchEntries(matching: searchText).prefix(8))
    }

    private func handleSearchSuggestionSelection(_ suggestion: SettingsSearchEntry) {
        searchText = ""
        navigation.highlightCoordinator.focus(on: suggestion)
        navigation.selectedTab = suggestion.tab
    }

    private struct SettingsSidebarSearchBar: View {
        @Binding var text: String
        let suggestions: [SettingsSearchEntry]
        let onSuggestionSelected: (SettingsSearchEntry) -> Void

        @State private var isFocused = false
        @State private var hoveredSuggestionID: SettingsSearchEntry.ID?
        @State private var keyboardSelectionID: SettingsSearchEntry.ID?
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            VStack(spacing: 6) {
                searchField
                if showSuggestions {
                    suggestionList
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: showSuggestions)
            .onChange(of: text) { _, _ in keyboardSelectionID = nil }
        }

        private var showSuggestions: Bool {
            isFocused && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !suggestions.isEmpty
        }

        private var searchField: some View {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(Color.secondary)

                SettingsSearchInput(text: $text, isFocused: $isFocused,
                    onMove: moveSuggestion, onSubmit: triggerFirstSuggestion, onCancel: { text = "" })
                    .frame(height: 18)

                if !text.isEmpty {
                    Button {
                        text = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(Color.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                AnchorCorners.rectangle(cornerRadius: 12)
                    .fill(AnchorDesign.inset)
            )
            .clipShape(AnchorCorners.rectangle(cornerRadius: 12))
            .overlay(
                AnchorCorners.rectangle(cornerRadius: 12)
                    .stroke(Color.white.opacity(0.08))
            )
        }

        private var suggestionList: some View {
            VStack(spacing: 0) {
                ForEach(suggestions) { suggestion in
                    Button {
                        selectSuggestion(suggestion)
                    } label: {
                        HStack(spacing: 10) {
                            AnchorCorners.rectangle(cornerRadius: 8)
                                .fill(AnchorDesign.raised)
                                .frame(width: 28, height: 28)
                                .overlay {
                                    Image(systemName: suggestion.tab.systemImage)
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(AnchorDesign.text)
                                }

                            VStack(alignment: .leading, spacing: 2) {
                                Text(LocalizedStringKey(suggestion.title))
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Color.primary)
                                Text(LocalizedStringKey(suggestion.tab.title))
                                    .font(.system(size: 11))
                                    .foregroundStyle(Color.secondary)
                            }

                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .contentShape(Rectangle())
                        .background(rowBackground(for: suggestion))
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in
                        hoveredSuggestionID = hovering ? suggestion.id : (hoveredSuggestionID == suggestion.id ? nil : hoveredSuggestionID)
                    }

                    if suggestion.id != suggestions.last?.id {
                        Divider()
                            .padding(.leading, 48)
                    }
                }
            }
            .background(
                AnchorCorners.rectangle(cornerRadius: 12)
                    .fill(AnchorDesign.inset)
            )
            .overlay(
                AnchorCorners.rectangle(cornerRadius: 12)
                    .stroke(Color.white.opacity(0.08))
            )
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
        }

        private func rowBackground(for suggestion: SettingsSearchEntry) -> some View {
            AnchorCorners.rectangle(cornerRadius: 8)
                .fill(hoveredSuggestionID == suggestion.id || keyboardSelectionID == suggestion.id ? Color.white.opacity(0.08) : Color.clear)
        }

        private func selectSuggestion(_ suggestion: SettingsSearchEntry) {
            onSuggestionSelected(suggestion)
            isFocused = false
        }

        private func moveSuggestion(by offset: Int) {
            guard !suggestions.isEmpty else { return }
            let current = suggestions.firstIndex { $0.id == keyboardSelectionID }
            let next = current.map { ($0 + offset + suggestions.count) % suggestions.count }
                ?? (offset > 0 ? 0 : suggestions.count - 1)
            keyboardSelectionID = suggestions[next].id
        }

        private func triggerFirstSuggestion() {
            guard let selection = suggestions.first(where: { $0.id == keyboardSelectionID }) ?? suggestions.first else { return }
            selectSuggestion(selection)
        }
    }

    /// AppKit's field editor consumes arrow commands before SwiftUI's
    /// onMoveCommand. Its delegate handles only suggestion navigation, leaving
    /// ordinary editing, selection, and input methods to the native control.
    private struct SettingsSearchInput: NSViewRepresentable {
        @Binding var text: String
        @Binding var isFocused: Bool
        let onMove: (Int) -> Void
        let onSubmit: () -> Void
        let onCancel: () -> Void

        func makeCoordinator() -> Coordinator { Coordinator(self) }
        func makeNSView(context: Context) -> NSTextField {
            let field = NSTextField()
            field.isBordered = false
            field.drawsBackground = false
            field.focusRingType = .none
            field.font = .systemFont(ofSize: 13)
            field.textColor = .labelColor
            field.placeholderString = String(localized: "Search Settings")
            field.setAccessibilityLabel(String(localized: "Search Settings"))
            field.delegate = context.coordinator
            return field
        }
        func updateNSView(_ field: NSTextField, context: Context) {
            context.coordinator.parent = self
            if field.stringValue != text { field.stringValue = text }
            if !isFocused, field.currentEditor() != nil { field.window?.makeFirstResponder(nil) }
        }
        static func dismantleNSView(_ field: NSTextField, coordinator: Coordinator) { field.delegate = nil }

        final class Coordinator: NSObject, NSTextFieldDelegate {
            var parent: SettingsSearchInput
            init(_ parent: SettingsSearchInput) { self.parent = parent }
            func controlTextDidBeginEditing(_ notification: Notification) { parent.isFocused = true }
            func controlTextDidEndEditing(_ notification: Notification) { parent.isFocused = false }
            func controlTextDidChange(_ notification: Notification) {
                if let field = notification.object as? NSTextField { parent.text = field.stringValue }
            }
            func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
                switch command {
                case #selector(NSResponder.moveDown(_:)): parent.onMove(1)
                case #selector(NSResponder.moveUp(_:)): parent.onMove(-1)
                case #selector(NSResponder.insertNewline(_:)): parent.onSubmit()
                case #selector(NSResponder.cancelOperation(_:)): parent.onCancel()
                default: return false
                }
                return true
            }
        }
    }

    private func searchEntries(matching query: String) -> [SettingsSearchEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let visibleTabs = Set(availableTabs)
        return Self.settingsSearchIndex.filter { entry in
            visibleTabs.contains(entry.tab) && (
                entry.title.localizedCaseInsensitiveContains(trimmed) ||
                entry.keywords.contains { $0.localizedCaseInsensitiveContains(trimmed) })
        }
    }

    private static let settingsSearchIndex: [SettingsSearchEntry] = [
            SettingsSearchEntry(tab: .docks, title: "Enable Desktop Docks", keywords: ["dock", "desktop", "hide", "show", "disable"], highlightID: SettingsTab.docks.highlightID(for: "Enable Desktop Docks")),
            SettingsSearchEntry(tab: .docks, title: "Add Dock", keywords: ["dock", "multiple", "left", "right", "floating", "vertical", "horizontal"], highlightID: SettingsTab.docks.highlightID(for: "Add Dock")),
            SettingsSearchEntry(tab: .workspaceModes, title: "Automatically switch modes", keywords: ["travel", "desktop", "monitor", "charging", "power", "automation"], highlightID: SettingsTab.workspaceModes.highlightID(for: "Automatically switch modes")),
            SettingsSearchEntry(tab: .workspaceModes, title: "Choose a mode", keywords: ["workspace", "apps", "layout", "capture", "sizing", "profile"], highlightID: SettingsTab.workspaceModes.highlightID(for: "Choose a mode")),
            // General
            SettingsSearchEntry(tab: .vinyl, title: "Show the vinyl widget", keywords: ["vinyl", "record", "turntable", "desktop widget", "album art"], highlightID: SettingsTab.vinyl.highlightID(for: "Show the vinyl widget")),
            SettingsSearchEntry(tab: .menuBar, title: "Shrink the menu bar", keywords: ["menu bar", "menubar", "ice", "bartender", "hide icons", "status items"], highlightID: SettingsTab.menuBar.highlightID(for: "Shrink the menu bar")),
            SettingsSearchEntry(tab: .launcher, title: "Enable app switcher", keywords: ["cmd tab", "command tab", "alt tab", "switcher", "ring", "radial"], highlightID: SettingsTab.launcher.highlightID(for: "Enable app switcher")),
            SettingsSearchEntry(tab: .launcher, title: "Use ⌘Tab for Anchor’s app switcher", keywords: ["cmd tab", "command tab", "replace", "system shortcut"], highlightID: SettingsTab.launcher.highlightID(for: "Use ⌘Tab for Anchor’s app switcher")),
            SettingsSearchEntry(tab: .launcher, title: "Use ⌘Space for Launchpad", keywords: ["cmd space", "command space", "spotlight", "replace", "system shortcut"], highlightID: SettingsTab.launcher.highlightID(for: "Use ⌘Space for Launchpad")),
            SettingsSearchEntry(tab: .gitCommit, title: "Commit once a day", keywords: ["git", "commit", "daily", "streak", "contribution"], highlightID: SettingsTab.gitCommit.highlightID(for: "Commit once a day")),
            SettingsSearchEntry(tab: .launcher, title: "Show Apple Shortcuts", keywords: ["shortcuts", "apple shortcuts", "workflow", "automation", "run shortcut"], highlightID: SettingsTab.launcher.highlightID(for: "Show Apple Shortcuts")),
            SettingsSearchEntry(tab: .connections, title: "Connections", keywords: ["lunar", "spotify", "calendar", "reminders", "repair", "integration", "reconnect"], highlightID: nil),
            SettingsSearchEntry(tab: .gemini, title: "AI Assistant", keywords: ["gemini", "ai", "assistant", "chat", "google ai", "llm"], highlightID: SettingsTab.gemini.highlightID(for: "AI Assistant")),
            SettingsSearchEntry(tab: .gemini, title: "API key", keywords: ["gemini key", "api key", "google ai studio"], highlightID: nil),
            SettingsSearchEntry(tab: .gemini, title: "Model", keywords: ["model", "gemini", "gpt", "claude", "llm", "which model", "model list"], highlightID: SettingsTab.gemini.highlightID(for: "Model")),
            SettingsSearchEntry(tab: .media, title: "Show the volume control", keywords: ["per-app volume", "app volume", "volume stepper", "hide volume"], highlightID: SettingsTab.media.highlightID(for: "Show the volume control")),
            SettingsSearchEntry(tab: .media, title: "Volume control", keywords: ["preset volumes", "volume booster", "boost", "louder", "per-app volume mode"], highlightID: SettingsTab.media.highlightID(for: "Volume control")),
            SettingsSearchEntry(tab: .cleanup, title: "Scan", keywords: ["clean", "cleaner", "storage", "free space", "disk space", "caches", "reclaim"], highlightID: SettingsTab.cleanup.highlightID(for: "Scan")),
            SettingsSearchEntry(tab: .cleanup, title: "Move to Trash", keywords: ["clear caches", "derived data", "npm cache", "homebrew cache", "clean up"], highlightID: SettingsTab.cleanup.highlightID(for: "Move to Trash")),
            SettingsSearchEntry(tab: .cleanup, title: "Check for updates", keywords: ["homebrew", "brew outdated", "app updates", "outdated packages", "upgrade"], highlightID: SettingsTab.cleanup.highlightID(for: "Check for updates")),
            SettingsSearchEntry(tab: .todo, title: "Sync with Reminders", keywords: ["iphone", "phone", "icloud", "sync", "mobile", "notes"], highlightID: SettingsTab.todo.highlightID(for: "Sync with Reminders")),
            SettingsSearchEntry(tab: .menuBar, title: "Choose Menu Bar Icons", keywords: ["always hidden", "hide icon", "menu bar", "arrange"], highlightID: SettingsTab.menuBar.highlightID(for: "Choose Menu Bar Icons")),
            SettingsSearchEntry(tab: .todo, title: "Enable to-do list", keywords: ["todo", "to-do", "task", "checklist"], highlightID: SettingsTab.todo.highlightID(for: "Enable to-do list")),
            SettingsSearchEntry(tab: .todo, title: "Sort by", keywords: ["todo order", "task sort"], highlightID: SettingsTab.todo.highlightID(for: "Sort by")),
            SettingsSearchEntry(tab: .todo, title: "Direction", keywords: ["sort direction", "invert", "reverse", "ascending", "descending", "todo"], highlightID: SettingsTab.todo.highlightID(for: "Direction")),
            SettingsSearchEntry(tab: .todo, title: "Then sort by", keywords: ["secondary sort", "nested sort", "tie breaker", "todo"], highlightID: SettingsTab.todo.highlightID(for: "Then sort by")),
            SettingsSearchEntry(tab: .general, title: "Enable Minimalistic UI", keywords: ["minimalistic", "ui mode", "general"], highlightID: SettingsTab.general.highlightID(for: "Enable Minimalistic UI")),
            SettingsSearchEntry(tab: .general, title: "Dynamic Island", keywords: ["notch", "island", "enable", "disable"], highlightID: SettingsTab.general.highlightID(for: "Dynamic Island")),
            SettingsSearchEntry(tab: .general, title: "Keep the notch open", keywords: ["pin", "pinned", "stay open", "notch pin"], highlightID: SettingsTab.general.highlightID(for: "Keep the notch open")),
            SettingsSearchEntry(tab: .general, title: "Show a pill on displays without a notch", keywords: ["external display", "external monitor", "pill", "second monitor", "second screen", "multi-display", "non-notch", "no notch", "permanent pill", "hover to open", "always show on external displays"], highlightID: SettingsTab.general.highlightID(for: "Show a pill on displays without a notch")),
            SettingsSearchEntry(tab: .shortcuts, title: "Pick a colour", keywords: ["colour picker", "color picker", "eyedropper", "pick colour"], highlightID: nil),
            SettingsSearchEntry(tab: .general, title: "Offer to install apps from disk images", keywords: ["dmg", "disk image", "install app", "drag to applications"], highlightID: SettingsTab.general.highlightID(for: "Offer to install apps from disk images")),
            SettingsSearchEntry(tab: .menuBar, title: "Show CPU", keywords: ["menu bar cpu", "cpu readout", "cpu meter", "istat"], highlightID: SettingsTab.menuBar.highlightID(for: "Show CPU")),
            SettingsSearchEntry(tab: .menuBar, title: "Show memory", keywords: ["menu bar ram", "memory readout", "ram meter"], highlightID: SettingsTab.menuBar.highlightID(for: "Show memory")),
            SettingsSearchEntry(tab: .menuBar, title: "Show network throughput", keywords: ["menu bar network", "bandwidth", "network speed", "upload download"], highlightID: SettingsTab.menuBar.highlightID(for: "Show network throughput")),
            SettingsSearchEntry(tab: .general, title: "Warn when the battery is low", keywords: ["battery alert", "low battery", "battery warning"], highlightID: SettingsTab.general.highlightID(for: "Warn when the battery is low")),
            SettingsSearchEntry(tab: .general, title: "Warn when the disk is nearly full", keywords: ["disk alert", "disk full", "storage warning", "free space"], highlightID: SettingsTab.general.highlightID(for: "Warn when the disk is nearly full")),
            SettingsSearchEntry(tab: .general, title: "Warn when the CPU stays busy", keywords: ["cpu alert", "high cpu", "cpu warning", "runaway process"], highlightID: SettingsTab.general.highlightID(for: "Warn when the CPU stays busy")),
            SettingsSearchEntry(tab: .general, title: "Quit apps when their last window closes", keywords: ["quit on close", "close last window", "windows behaviour", "auto quit"], highlightID: SettingsTab.general.highlightID(for: "Quit apps when their last window closes")),
            SettingsSearchEntry(tab: .general, title: "Never quit these apps", keywords: ["quit exclusion", "exclude app", "protect app"], highlightID: SettingsTab.general.highlightID(for: "Never quit these apps")),
            SettingsSearchEntry(tab: .general, title: "Focus follows the mouse", keywords: ["focus follows mouse", "hover focus", "x11", "sloppy focus"], highlightID: SettingsTab.general.highlightID(for: "Focus follows the mouse")),
            SettingsSearchEntry(tab: .general, title: "Filter repeated keystrokes", keywords: ["debounce", "double letters", "chatter", "worn keyboard", "key repeat"], highlightID: SettingsTab.general.highlightID(for: "Filter repeated keystrokes")),
            SettingsSearchEntry(tab: .general, title: "Stop Music opening itself", keywords: ["music autolaunch", "itunes opens", "bluetooth music", "headphones open music"], highlightID: SettingsTab.general.highlightID(for: "Stop Music opening itself")),
            SettingsSearchEntry(tab: .media, title: "Camera mirror", keywords: ["camera", "webcam", "mirror", "selfie", "video preview"], highlightID: SettingsTab.media.highlightID(for: "Camera mirror")),
            SettingsSearchEntry(tab: .media, title: "External display brightness", keywords: ["ddc", "monitor brightness", "external monitor", "second screen brightness", "ddc/ci"], highlightID: SettingsTab.media.highlightID(for: "External display brightness")),
            SettingsSearchEntry(tab: .media, title: "Pin microphone", keywords: ["microphone", "mic", "input device", "default input", "pin mic", "airpods steal"], highlightID: SettingsTab.media.highlightID(for: "Pin microphone")),
            SettingsSearchEntry(tab: .media, title: "Audio device HUD", keywords: ["output device", "speaker switch", "audio hud"], highlightID: SettingsTab.media.highlightID(for: "Audio device HUD")),
            SettingsSearchEntry(tab: .shortcuts, title: "Next output device", keywords: ["cycle output", "switch speakers", "audio output shortcut"], highlightID: nil),
            SettingsSearchEntry(tab: .shortcuts, title: "Toggle external monitors", keywords: ["disconnect", "reconnect", "external display", "monitor"], highlightID: SettingsTab.shortcuts.highlightID(for: "Toggle external monitors")),
            SettingsSearchEntry(tab: .shortcuts, title: "Toggle built-in display blackout", keywords: ["internal screen", "blackout", "screen recovery", "monitor shortcut"], highlightID: SettingsTab.shortcuts.highlightID(for: "Toggle built-in display blackout")),
            SettingsSearchEntry(tab: .shortcuts, title: "Mute all microphones", keywords: ["mute mic", "microphone mute", "mute all"], highlightID: nil),
            SettingsSearchEntry(tab: .general, title: "Menubar icon", keywords: ["menu bar", "status bar", "icon"], highlightID: SettingsTab.general.highlightID(for: "Menubar icon")),
            SettingsSearchEntry(tab: .general, title: "Launch at login", keywords: ["autostart", "startup"], highlightID: SettingsTab.general.highlightID(for: "Launch at login")),
            SettingsSearchEntry(tab: .general, title: "Show on all displays", keywords: ["multi-display", "external monitor"], highlightID: SettingsTab.general.highlightID(for: "Show on all displays")),
            SettingsSearchEntry(tab: .general, title: "Show on a specific display", keywords: ["preferred screen", "display picker"], highlightID: SettingsTab.general.highlightID(for: "Show on a specific display")),
            SettingsSearchEntry(tab: .general, title: "Automatically switch displays", keywords: ["auto switch", "displays"], highlightID: SettingsTab.general.highlightID(for: "Automatically switch displays")),
            SettingsSearchEntry(tab: .general, title: "Hide Dynamic Island during screenshots & recordings", keywords: ["privacy", "screenshot", "recording"], highlightID: SettingsTab.general.highlightID(for: "Hide Dynamic Island during screenshots & recordings")),
            SettingsSearchEntry(tab: .general, title: "Enable gestures", keywords: ["gestures", "trackpad"], highlightID: SettingsTab.general.highlightID(for: "Enable gestures")),
            SettingsSearchEntry(tab: .general, title: "Close gesture", keywords: ["pinch", "swipe"], highlightID: SettingsTab.general.highlightID(for: "Close gesture")),
            SettingsSearchEntry(tab: .general, title: "Reverse swipe gestures", keywords: ["reverse", "swipe", "media"], highlightID: SettingsTab.general.highlightID(for: "Reverse swipe gestures")),
            SettingsSearchEntry(tab: .general, title: "Reverse scroll gestures", keywords: ["reverse", "scroll", "open", "close"], highlightID: SettingsTab.general.highlightID(for: "Reverse scroll gestures")),
            SettingsSearchEntry(tab: .general, title: "Extend hover area", keywords: ["hover", "cursor"], highlightID: SettingsTab.general.highlightID(for: "Extend hover area")),
            SettingsSearchEntry(tab: .general, title: "Enable haptics", keywords: ["haptic", "feedback"], highlightID: SettingsTab.general.highlightID(for: "Enable haptics")),
            SettingsSearchEntry(tab: .general, title: "Open notch on hover", keywords: ["hover to open", "auto open"], highlightID: SettingsTab.general.highlightID(for: "Open notch on hover")),
            SettingsSearchEntry(tab: .general, title: "External display style", keywords: ["dynamic island", "pill", "external display", "non-notch", "floating", "capsule"], highlightID: SettingsTab.general.highlightID(for: "External display style")),
            SettingsSearchEntry(tab: .general, title: "Hide until hovered", keywords: ["hide", "hover", "external", "non-notch", "auto hide", "slide"], highlightID: SettingsTab.general.highlightID(for: "Hide until hovered")),
            SettingsSearchEntry(tab: .general, title: "Notch display height", keywords: ["display height", "menu bar size"], highlightID: SettingsTab.general.highlightID(for: "Notch display height")),

            // Live Activities
            SettingsSearchEntry(tab: .liveActivities, title: "Enable Screen Recording Detection", keywords: ["screen recording", "indicator"], highlightID: SettingsTab.liveActivities.highlightID(for: "Enable Screen Recording Detection")),
            SettingsSearchEntry(tab: .liveActivities, title: "Show Recording Indicator", keywords: ["recording indicator", "red dot"], highlightID: SettingsTab.liveActivities.highlightID(for: "Show Recording Indicator")),
            SettingsSearchEntry(tab: .liveActivities, title: "Enable Focus Detection", keywords: ["focus", "do not disturb", "dnd"], highlightID: SettingsTab.liveActivities.highlightID(for: "Enable Focus Detection")),
            SettingsSearchEntry(tab: .liveActivities, title: "Show Focus Indicator", keywords: ["focus icon", "moon"], highlightID: SettingsTab.liveActivities.highlightID(for: "Show Focus Indicator")),
            SettingsSearchEntry(tab: .liveActivities, title: "Show Focus Label", keywords: ["focus label", "text"], highlightID: SettingsTab.liveActivities.highlightID(for: "Show Focus Label")),
            SettingsSearchEntry(tab: .liveActivities, title: "Enable Microphone Detection", keywords: ["microphone", "privacy"], highlightID: SettingsTab.liveActivities.highlightID(for: "Enable Microphone Detection")),
            SettingsSearchEntry(tab: .liveActivities, title: "Enable music live activity", keywords: ["music", "now playing"], highlightID: SettingsTab.liveActivities.highlightID(for: "Enable music live activity")),
            SettingsSearchEntry(tab: .liveActivities, title: "Enable reminder live activity", keywords: ["reminder", "live activity"], highlightID: SettingsTab.liveActivities.highlightID(for: "Enable reminder live activity")),

            // Battery (Charge)
            SettingsSearchEntry(tab: .battery, title: "Show battery indicator", keywords: ["battery hud", "charge"], highlightID: SettingsTab.battery.highlightID(for: "Show battery indicator")),
            SettingsSearchEntry(tab: .battery, title: "Show battery percentage", keywords: ["battery percent"], highlightID: SettingsTab.battery.highlightID(for: "Show battery percentage")),
            SettingsSearchEntry(tab: .battery, title: "Show power status notifications", keywords: ["notifications", "power"], highlightID: SettingsTab.battery.highlightID(for: "Show power status notifications")),
            SettingsSearchEntry(tab: .battery, title: "Show power status icons", keywords: ["power icons", "charging icon"], highlightID: SettingsTab.battery.highlightID(for: "Show power status icons")),
            SettingsSearchEntry(tab: .battery, title: "Play low battery alert sound", keywords: ["low battery", "alert", "sound"], highlightID: SettingsTab.battery.highlightID(for: "Play low battery alert sound")),
            SettingsSearchEntry(tab: .battery, title: "Charging HUD", keywords: ["battery", "charging", "temporary activity"], highlightID: SettingsTab.battery.highlightID(for: "Charging HUD")),
            SettingsSearchEntry(tab: .battery, title: "Disconnected HUD", keywords: ["battery", "disconnected", "unplugged", "temporary activity"], highlightID: SettingsTab.battery.highlightID(for: "Disconnected HUD")),
            SettingsSearchEntry(tab: .battery, title: "Low battery HUD", keywords: ["battery", "low", "temporary activity"], highlightID: SettingsTab.battery.highlightID(for: "Low battery HUD")),
            SettingsSearchEntry(tab: .battery, title: "Fully charged HUD", keywords: ["battery", "full", "temporary activity"], highlightID: SettingsTab.battery.highlightID(for: "Fully charged HUD")),
            SettingsSearchEntry(tab: .battery, title: "Charging duration", keywords: ["charging", "duration", "seconds"], highlightID: SettingsTab.battery.highlightID(for: "Charging duration")),
            SettingsSearchEntry(tab: .battery, title: "Disconnected duration", keywords: ["disconnected", "unplugged", "duration", "seconds"], highlightID: SettingsTab.battery.highlightID(for: "Disconnected duration")),
            SettingsSearchEntry(tab: .battery, title: "Low battery duration", keywords: ["low battery", "duration", "seconds"], highlightID: SettingsTab.battery.highlightID(for: "Low battery duration")),
            SettingsSearchEntry(tab: .battery, title: "Full battery duration", keywords: ["full battery", "duration", "seconds"], highlightID: SettingsTab.battery.highlightID(for: "Full battery duration")),
            SettingsSearchEntry(tab: .battery, title: "Test charging HUD", keywords: ["battery", "test", "charging", "preview"], highlightID: nil),
            SettingsSearchEntry(tab: .battery, title: "Test disconnected HUD", keywords: ["battery", "test", "disconnected", "unplugged", "preview"], highlightID: nil),
            SettingsSearchEntry(tab: .battery, title: "Test low battery HUD", keywords: ["battery", "test", "low", "preview"], highlightID: nil),
            SettingsSearchEntry(tab: .battery, title: "Test full battery HUD", keywords: ["battery", "test", "full", "preview"], highlightID: nil),
            SettingsSearchEntry(tab: .battery, title: "Low battery style", keywords: ["battery", "style", "compact", "standard"], highlightID: SettingsTab.battery.highlightID(for: "Low battery style")),
            SettingsSearchEntry(tab: .battery, title: "Low battery threshold", keywords: ["battery", "threshold", "percent"], highlightID: SettingsTab.battery.highlightID(for: "Low battery threshold")),
            SettingsSearchEntry(tab: .battery, title: "Full battery style", keywords: ["battery", "style", "compact", "standard"], highlightID: SettingsTab.battery.highlightID(for: "Full battery style")),
            SettingsSearchEntry(tab: .battery, title: "Full charge threshold", keywords: ["battery", "threshold", "full"], highlightID: SettingsTab.battery.highlightID(for: "Full charge threshold")),

            // HUDs
            SettingsSearchEntry(tab: .devices, title: "Show Bluetooth device connections", keywords: ["bluetooth", "hud"], highlightID: SettingsTab.devices.highlightID(for: "Show Bluetooth device connections")),
            SettingsSearchEntry(tab: .devices, title: "Use circular battery indicator", keywords: ["battery", "circular"], highlightID: SettingsTab.devices.highlightID(for: "Use circular battery indicator")),
            SettingsSearchEntry(tab: .devices, title: "Show battery percentage text in HUD", keywords: ["battery text"], highlightID: SettingsTab.devices.highlightID(for: "Show battery percentage text in HUD")),
            SettingsSearchEntry(tab: .devices, title: "Scroll device name in HUD", keywords: ["marquee", "device name"], highlightID: SettingsTab.devices.highlightID(for: "Scroll device name in HUD")),
            SettingsSearchEntry(tab: .devices, title: "Use 3D Bluetooth HUD icon", keywords: ["bluetooth", "3d", "animation", "mov"], highlightID: SettingsTab.devices.highlightID(for: "Use 3D Bluetooth HUD icon")),
            SettingsSearchEntry(tab: .devices, title: "Color-coded battery display", keywords: ["color", "battery"], highlightID: SettingsTab.devices.highlightID(for: "Color-coded battery display")),
            SettingsSearchEntry(tab: .hudAndOSD, title: "Color-coded volume display", keywords: ["volume", "color"], highlightID: SettingsTab.hudAndOSD.highlightID(for: "Color-coded volume display")),
            SettingsSearchEntry(tab: .hudAndOSD, title: "Smooth color transitions", keywords: ["gradient", "smooth"], highlightID: SettingsTab.hudAndOSD.highlightID(for: "Smooth color transitions")),
            SettingsSearchEntry(tab: .hudAndOSD, title: "Show percentages beside progress bars", keywords: ["percentages", "progress"], highlightID: SettingsTab.hudAndOSD.highlightID(for: "Show percentages beside progress bars")),
            SettingsSearchEntry(tab: .hudAndOSD, title: "HUD style", keywords: ["inline", "compact"], highlightID: SettingsTab.hudAndOSD.highlightID(for: "HUD style")),
            SettingsSearchEntry(tab: .hudAndOSD, title: "Progressbar style", keywords: ["progress", "style"], highlightID: SettingsTab.hudAndOSD.highlightID(for: "Progressbar style")),
            SettingsSearchEntry(tab: .hudAndOSD, title: "Enable glowing effect", keywords: ["glow", "indicator"], highlightID: SettingsTab.hudAndOSD.highlightID(for: "Enable glowing effect")),
            SettingsSearchEntry(tab: .hudAndOSD, title: "Use accent color", keywords: ["accent", "color"], highlightID: SettingsTab.hudAndOSD.highlightID(for: "Use accent color")),

            // Custom OSD
            SettingsSearchEntry(tab: .hudAndOSD, title: "Volume OSD", keywords: ["volume", "osd"], highlightID: SettingsTab.hudAndOSD.highlightID(for: "Volume OSD")),
            SettingsSearchEntry(tab: .hudAndOSD, title: "Brightness OSD", keywords: ["brightness", "osd"], highlightID: SettingsTab.hudAndOSD.highlightID(for: "Brightness OSD")),
            SettingsSearchEntry(tab: .hudAndOSD, title: "Keyboard Backlight OSD", keywords: ["keyboard", "backlight", "osd"], highlightID: SettingsTab.hudAndOSD.highlightID(for: "Keyboard Backlight OSD")),
            SettingsSearchEntry(tab: .hudAndOSD, title: "Material", keywords: ["material", "frosted", "liquid", "glass", "solid", "osd"], highlightID: SettingsTab.hudAndOSD.highlightID(for: "Material")),
            SettingsSearchEntry(tab: .hudAndOSD, title: "Icon & Progress Color", keywords: ["color", "icon", "white", "black", "gray", "osd"], highlightID: SettingsTab.hudAndOSD.highlightID(for: "Icon & Progress Color")),
            SettingsSearchEntry(tab: .hudAndOSD, title: "Volume step", keywords: ["volume", "step", "percent"], highlightID: SettingsTab.hudAndOSD.highlightID(for: "Volume step")),
            SettingsSearchEntry(tab: .hudAndOSD, title: "Volume fine step", keywords: ["volume", "fine", "step", "percent"], highlightID: SettingsTab.hudAndOSD.highlightID(for: "Volume fine step")),
            SettingsSearchEntry(tab: .hudAndOSD, title: "Brightness step", keywords: ["brightness", "step", "percent"], highlightID: SettingsTab.hudAndOSD.highlightID(for: "Brightness step")),
            SettingsSearchEntry(tab: .hudAndOSD, title: "Brightness fine step", keywords: ["brightness", "fine", "step", "percent"], highlightID: SettingsTab.hudAndOSD.highlightID(for: "Brightness fine step")),
            SettingsSearchEntry(tab: .hudAndOSD, title: "Third-party DDC app integration", keywords: ["ddc", "third party", "external", "display", "betterdisplay", "lunar"], highlightID: SettingsTab.hudAndOSD.highlightID(for: "Third-party DDC app integration")),
            SettingsSearchEntry(tab: .hudAndOSD, title: "Third-party DDC provider", keywords: ["provider", "betterdisplay", "lunar", "integration", "refresh detection"], highlightID: SettingsTab.hudAndOSD.highlightID(for: "Third-party DDC provider")),
            SettingsSearchEntry(tab: .hudAndOSD, title: "Enable external volume control listener", keywords: ["external volume", "ddc volume", "betterdisplay volume", "lunar volume", "disable native volume"], highlightID: SettingsTab.hudAndOSD.highlightID(for: "Enable external volume control listener")),

            // Media
            SettingsSearchEntry(tab: .media, title: "Music Source", keywords: ["media source", "controller"], highlightID: SettingsTab.media.highlightID(for: "Music Source")),
            SettingsSearchEntry(tab: .media, title: "Skip buttons", keywords: ["skip", "controls", "±10"], highlightID: SettingsTab.media.highlightID(for: "Skip buttons")),
            SettingsSearchEntry(tab: .media, title: "Sneak Peek Style", keywords: ["sneak peek", "preview"], highlightID: SettingsTab.media.highlightID(for: "Sneak Peek Style")),
            SettingsSearchEntry(tab: .media, title: "Enable lyrics", keywords: ["lyrics", "song text"], highlightID: SettingsTab.media.highlightID(for: "Enable lyrics")),
            SettingsSearchEntry(tab: .media, title: "Show live canvas in Dynamic Island", keywords: ["canvas", "live canvas", "album art", "dynamic island", "spotify canvas"], highlightID: SettingsTab.media.highlightID(for: "Show live canvas in Dynamic Island")),
            SettingsSearchEntry(tab: .media, title: "Auto-hide inactive notch media player", keywords: ["auto hide", "inactive", "placeholder", "notch media"], highlightID: SettingsTab.media.highlightID(for: "Auto-hide inactive notch media player")),
            SettingsSearchEntry(tab: .media, title: "Show Change Media Output control", keywords: ["airplay", "route picker", "media output"], highlightID: SettingsTab.media.highlightID(for: "Show Change Media Output control")),
            SettingsSearchEntry(tab: .media, title: "Enable album art parallax effect", keywords: ["parallax", "parallax effect", "album art"], highlightID: SettingsTab.media.highlightID(for: "Enable album art parallax effect")),

            // Calendar
            SettingsSearchEntry(tab: .calendar, title: "Show calendar", keywords: ["calendar", "events"], highlightID: SettingsTab.calendar.highlightID(for: "Show calendar")),
            SettingsSearchEntry(tab: .calendar, title: "Enable reminder live activity", keywords: ["reminder", "live activity"], highlightID: SettingsTab.calendar.highlightID(for: "Enable reminder live activity")),
            SettingsSearchEntry(tab: .calendar, title: "Countdown style", keywords: ["reminder countdown"], highlightID: SettingsTab.calendar.highlightID(for: "Countdown style")),
            SettingsSearchEntry(tab: .calendar, title: "Hide all-day events", keywords: ["calendar", "all-day"], highlightID: SettingsTab.calendar.highlightID(for: "Hide all-day events")),
            SettingsSearchEntry(tab: .calendar, title: "Hide completed reminders", keywords: ["reminder", "completed"], highlightID: SettingsTab.calendar.highlightID(for: "Hide completed reminders")),
            SettingsSearchEntry(tab: .calendar, title: "Show full event titles", keywords: ["calendar", "titles"], highlightID: SettingsTab.calendar.highlightID(for: "Show full event titles")),
            SettingsSearchEntry(tab: .calendar, title: "Auto-scroll to next event", keywords: ["calendar", "scroll"], highlightID: SettingsTab.calendar.highlightID(for: "Auto-scroll to next event")),

            // Shelf

            // Appearance
            SettingsSearchEntry(tab: .appearance, title: "Main screen style", keywords: ["dynamic island", "pill", "non-notch", "display style", "notch style"], highlightID: SettingsTab.appearance.highlightID(for: "Main screen style")),
            SettingsSearchEntry(tab: .appearance, title: "Settings icon in notch", keywords: ["settings button", "toolbar"], highlightID: SettingsTab.appearance.highlightID(for: "Settings icon in notch")),
            SettingsSearchEntry(tab: .appearance, title: "Enable window shadow", keywords: ["shadow", "appearance"], highlightID: SettingsTab.appearance.highlightID(for: "Enable window shadow")),
            SettingsSearchEntry(tab: .appearance, title: "Corner radius scaling", keywords: ["corner radius", "shape"], highlightID: SettingsTab.appearance.highlightID(for: "Corner radius scaling")),
            SettingsSearchEntry(tab: .appearance, title: "Use simpler close animation", keywords: ["close animation", "notch"], highlightID: SettingsTab.appearance.highlightID(for: "Use simpler close animation")),
            SettingsSearchEntry(tab: .appearance, title: "Notch Width", keywords: ["expanded notch", "width", "resize"], highlightID: nil),
            SettingsSearchEntry(tab: .appearance, title: "Enable colored spectrograms", keywords: ["spectrogram", "audio"], highlightID: SettingsTab.appearance.highlightID(for: "Enable colored spectrograms")),
            SettingsSearchEntry(tab: .appearance, title: "Enable blur effect behind album art", keywords: ["blur", "album art"], highlightID: SettingsTab.appearance.highlightID(for: "Enable blur effect behind album art")),
            SettingsSearchEntry(tab: .appearance, title: "Slider color", keywords: ["slider", "accent"], highlightID: SettingsTab.appearance.highlightID(for: "Slider color")),
            SettingsSearchEntry(tab: .appearance, title: "Idle Animation", keywords: ["face animation", "idle", "cool face"], highlightID: SettingsTab.appearance.highlightID(for: "Idle Animation")),
            SettingsSearchEntry(tab: .appearance, title: "App icon", keywords: ["app icon", "custom icon"], highlightID: SettingsTab.appearance.highlightID(for: "App icon")),

            // Lock Screen
            SettingsSearchEntry(tab: .lockScreen, title: "Preview lock screen widgets", keywords: ["preview", "lock screen", "widgets"], highlightID: SettingsTab.lockScreen.highlightID(for: "Preview lock screen widgets")),
            SettingsSearchEntry(tab: .lockScreen, title: "Enable lock screen live activity", keywords: ["lock screen", "live activity"], highlightID: SettingsTab.lockScreen.highlightID(for: "Enable lock screen live activity")),
            SettingsSearchEntry(tab: .lockScreen, title: "Play lock/unlock sounds", keywords: ["chime", "sound"], highlightID: SettingsTab.lockScreen.highlightID(for: "Play lock/unlock sounds")),
            SettingsSearchEntry(tab: .lockScreen, title: "Material", keywords: ["glass", "frosted", "liquid"], highlightID: SettingsTab.lockScreen.highlightID(for: "Material")),
            SettingsSearchEntry(tab: .lockScreen, title: "Show lock screen media panel", keywords: ["media panel", "lock screen media"], highlightID: SettingsTab.lockScreen.highlightID(for: "Show lock screen media panel")),
            SettingsSearchEntry(tab: .lockScreen, title: "Show media app icon", keywords: ["app icon", "media"], highlightID: SettingsTab.lockScreen.highlightID(for: "Show media app icon")),
            SettingsSearchEntry(tab: .lockScreen, title: "Show panel border", keywords: ["panel border"], highlightID: SettingsTab.lockScreen.highlightID(for: "Show panel border")),
            SettingsSearchEntry(tab: .lockScreen, title: "Enable media panel blur", keywords: ["blur", "media panel"], highlightID: SettingsTab.lockScreen.highlightID(for: "Enable media panel blur")),
            SettingsSearchEntry(tab: .lockScreen, title: "Show lock screen timer", keywords: ["timer widget", "lock screen timer"], highlightID: SettingsTab.lockScreen.highlightID(for: "Show lock screen timer")),
            SettingsSearchEntry(tab: .lockScreen, title: "Timer surface", keywords: ["timer glass", "classic", "blur"], highlightID: SettingsTab.lockScreen.highlightID(for: "Timer surface")),
            SettingsSearchEntry(tab: .lockScreen, title: "Timer glass material", keywords: ["frosted", "liquid", "timer material"], highlightID: SettingsTab.lockScreen.highlightID(for: "Timer glass material")),
            SettingsSearchEntry(tab: .lockScreen, title: "Timer liquid mode", keywords: ["timer", "standard", "custom"], highlightID: SettingsTab.lockScreen.highlightID(for: "Timer liquid mode")),
            SettingsSearchEntry(tab: .lockScreen, title: "Timer widget variant", keywords: ["timer variant", "liquid"], highlightID: nil),
            SettingsSearchEntry(tab: .lockScreen, title: "Show lock screen weather", keywords: ["weather widget"], highlightID: SettingsTab.lockScreen.highlightID(for: "Show lock screen weather")),
            SettingsSearchEntry(tab: .lockScreen, title: "Layout", keywords: ["inline", "circular", "weather layout"], highlightID: SettingsTab.lockScreen.highlightID(for: "Layout")),
            SettingsSearchEntry(tab: .lockScreen, title: "Weather data provider", keywords: ["wttr", "open meteo"], highlightID: SettingsTab.lockScreen.highlightID(for: "Weather data provider")),
            SettingsSearchEntry(tab: .lockScreen, title: "Temperature unit", keywords: ["celsius", "fahrenheit"], highlightID: SettingsTab.lockScreen.highlightID(for: "Temperature unit")),
            SettingsSearchEntry(tab: .lockScreen, title: "Show location label", keywords: ["location", "weather"], highlightID: SettingsTab.lockScreen.highlightID(for: "Show location label")),
            SettingsSearchEntry(tab: .lockScreen, title: "Show charging status", keywords: ["charging", "weather"], highlightID: SettingsTab.lockScreen.highlightID(for: "Show charging status")),
            SettingsSearchEntry(tab: .lockScreen, title: "Show charging percentage", keywords: ["charging percentage"], highlightID: SettingsTab.lockScreen.highlightID(for: "Show charging percentage")),
            SettingsSearchEntry(tab: .lockScreen, title: "Show battery indicator", keywords: ["battery gauge", "weather"], highlightID: SettingsTab.lockScreen.highlightID(for: "Show battery indicator")),
            SettingsSearchEntry(tab: .lockScreen, title: "Use MacBook icon when on battery", keywords: ["laptop icon", "battery"], highlightID: SettingsTab.lockScreen.highlightID(for: "Use MacBook icon when on battery")),
            SettingsSearchEntry(tab: .lockScreen, title: "Show Bluetooth battery", keywords: ["bluetooth", "gauge"], highlightID: SettingsTab.lockScreen.highlightID(for: "Show Bluetooth battery")),
            SettingsSearchEntry(tab: .lockScreen, title: "Show AQI widget", keywords: ["air quality", "aqi"], highlightID: SettingsTab.lockScreen.highlightID(for: "Show AQI widget")),
            SettingsSearchEntry(tab: .lockScreen, title: "Air quality scale", keywords: ["aqi", "scale"], highlightID: SettingsTab.lockScreen.highlightID(for: "Air quality scale")),
            SettingsSearchEntry(tab: .lockScreen, title: "Use colored gauges", keywords: ["gauge tint", "monochrome"], highlightID: SettingsTab.lockScreen.highlightID(for: "Use colored gauges")),
            SettingsSearchEntry(tab: .lockScreen, title: "Show lock screen reminder", keywords: ["lock screen", "reminder widget"], highlightID: SettingsTab.lockScreen.highlightID(for: "Show lock screen reminder")),
            SettingsSearchEntry(tab: .lockScreen, title: "Chip color", keywords: ["reminder chip", "color"], highlightID: SettingsTab.lockScreen.highlightID(for: "Chip color")),
            SettingsSearchEntry(tab: .lockScreen, title: "Reminder alignment", keywords: ["reminder", "alignment", "position"], highlightID: SettingsTab.lockScreen.highlightID(for: "Reminder alignment")),
            SettingsSearchEntry(tab: .lockScreen, title: "Reminder vertical offset", keywords: ["reminder", "offset", "position"], highlightID: SettingsTab.lockScreen.highlightID(for: "Reminder vertical offset")),

            // Extensions

            // Shortcuts
            SettingsSearchEntry(tab: .shortcuts, title: "Enable global keyboard shortcuts", keywords: ["keyboard", "shortcut"], highlightID: SettingsTab.shortcuts.highlightID(for: "Enable global keyboard shortcuts")),

            // Timer
            SettingsSearchEntry(tab: .timer, title: "Enable timer feature", keywords: ["timer", "enable"], highlightID: SettingsTab.timer.highlightID(for: "Enable timer feature")),
            SettingsSearchEntry(tab: .timer, title: "Mirror macOS Clock timers", keywords: ["system timer", "clock app"], highlightID: SettingsTab.timer.highlightID(for: "Mirror macOS Clock timers")),
            SettingsSearchEntry(tab: .timer, title: "Timer tint", keywords: ["timer colour", "preset"], highlightID: SettingsTab.timer.highlightID(for: "Timer tint")),
            SettingsSearchEntry(tab: .timer, title: "Solid colour", keywords: ["timer colour", "custom"], highlightID: SettingsTab.timer.highlightID(for: "Solid colour")),
            SettingsSearchEntry(tab: .timer, title: "Progress style", keywords: ["progress", "bar", "ring"], highlightID: SettingsTab.timer.highlightID(for: "Progress style")),
            SettingsSearchEntry(tab: .timer, title: "Accent colour", keywords: ["accent", "timer"], highlightID: nil),

            // Stats

            // Clipboard
            SettingsSearchEntry(tab: .clipboard, title: "Enable Clipboard Manager", keywords: ["clipboard", "manager"], highlightID: SettingsTab.clipboard.highlightID(for: "Enable Clipboard Manager")),
            SettingsSearchEntry(tab: .clipboard, title: "Show Clipboard Icon", keywords: ["icon", "clipboard"], highlightID: SettingsTab.clipboard.highlightID(for: "Show Clipboard Icon")),
            SettingsSearchEntry(tab: .clipboard, title: "Display Mode", keywords: ["list", "grid", "clipboard"], highlightID: SettingsTab.clipboard.highlightID(for: "Display Mode")),
            SettingsSearchEntry(tab: .clipboard, title: "History Size", keywords: ["history", "clipboard"], highlightID: SettingsTab.clipboard.highlightID(for: "History Size")),

            // Dictation
            SettingsSearchEntry(tab: .dictation, title: "Enable Dictation", keywords: ["dictation", "speech", "voice", "transcribe", "wispr"], highlightID: SettingsTab.dictation.highlightID(for: "Enable Dictation")),
            SettingsSearchEntry(tab: .dictation, title: "Push-to-talk", keywords: ["shortcut", "hotkey", "dictation", "push to talk"], highlightID: SettingsTab.dictation.highlightID(for: "Push-to-talk")),
            SettingsSearchEntry(tab: .dictation, title: "Paste into the focused app", keywords: ["paste", "clipboard", "dictation", "accessibility"], highlightID: SettingsTab.dictation.highlightID(for: "Paste into the focused app")),
            SettingsSearchEntry(tab: .dictation, title: "Tidy spacing", keywords: ["whitespace", "trim", "dictation"], highlightID: SettingsTab.dictation.highlightID(for: "Tidy spacing")),
            SettingsSearchEntry(tab: .dictation, title: "Play a sound when finished", keywords: ["sound", "feedback", "dictation"], highlightID: SettingsTab.dictation.highlightID(for: "Play a sound when finished")),
            SettingsSearchEntry(tab: .dictation, title: "Show in the notch while dictating", keywords: ["notch", "live activity", "dictation", "waveform"], highlightID: SettingsTab.dictation.highlightID(for: "Show in the notch while dictating")),

            // Launcher
            SettingsSearchEntry(tab: .launcher, title: "Enable Launcher", keywords: ["launcher", "launchpad", "spotlight", "apps", "search"], highlightID: SettingsTab.launcher.highlightID(for: "Enable Launcher")),
            SettingsSearchEntry(tab: .launcher, title: "Open launcher", keywords: ["shortcut", "hotkey", "launcher", "option space"], highlightID: SettingsTab.launcher.highlightID(for: "Open launcher")),
            SettingsSearchEntry(tab: .launcher, title: "Show all apps when the field is empty", keywords: ["grid", "launchpad", "apps"], highlightID: SettingsTab.launcher.highlightID(for: "Show all apps when the field is empty")),
            SettingsSearchEntry(tab: .launcher, title: "Evaluate arithmetic", keywords: ["calculator", "maths", "math", "launcher"], highlightID: SettingsTab.launcher.highlightID(for: "Evaluate arithmetic")),
            SettingsSearchEntry(tab: .launcher, title: "Show file paths in results", keywords: ["path", "folder", "launcher"], highlightID: SettingsTab.launcher.highlightID(for: "Show file paths in results")),
            SettingsSearchEntry(tab: .launcher, title: "Rebuild index now", keywords: ["index", "rescan", "refresh", "launcher"], highlightID: SettingsTab.launcher.highlightID(for: "Rebuild index now")),
            SettingsSearchEntry(tab: .launcher, title: "Reset ranking", keywords: ["frecency", "history", "ranking", "launcher"], highlightID: SettingsTab.launcher.highlightID(for: "Reset ranking")),
            SettingsSearchEntry(tab: .launcher, title: "Clear icon cache", keywords: ["icons", "cache", "launcher"], highlightID: SettingsTab.launcher.highlightID(for: "Clear icon cache")),

            // Terminal
            SettingsSearchEntry(tab: .terminal, title: "Enable terminal", keywords: ["terminal", "guake", "shell"], highlightID: SettingsTab.terminal.highlightID(for: "Enable terminal")),
            SettingsSearchEntry(tab: .terminal, title: "Shell path", keywords: ["shell", "zsh", "bash", "terminal"], highlightID: SettingsTab.terminal.highlightID(for: "Shell path")),
            SettingsSearchEntry(tab: .terminal, title: "Font size", keywords: ["terminal", "font", "text size"], highlightID: SettingsTab.terminal.highlightID(for: "Font size")),
            SettingsSearchEntry(tab: .terminal, title: "Terminal opacity", keywords: ["terminal", "opacity", "transparency", "blur", "background"], highlightID: SettingsTab.terminal.highlightID(for: "Terminal opacity")),
            SettingsSearchEntry(tab: .terminal, title: "Maximum height", keywords: ["terminal", "height", "size"], highlightID: SettingsTab.terminal.highlightID(for: "Maximum height")),
            SettingsSearchEntry(tab: .terminal, title: "Background color", keywords: ["terminal", "background", "color", "theme"], highlightID: SettingsTab.terminal.highlightID(for: "Background color")),
            SettingsSearchEntry(tab: .terminal, title: "Foreground color", keywords: ["terminal", "foreground", "text color", "theme"], highlightID: SettingsTab.terminal.highlightID(for: "Foreground color")),
            SettingsSearchEntry(tab: .terminal, title: "Cursor color", keywords: ["terminal", "cursor", "caret", "color"], highlightID: SettingsTab.terminal.highlightID(for: "Cursor color")),
            SettingsSearchEntry(tab: .terminal, title: "Bold as bright", keywords: ["terminal", "bold", "bright", "colors"], highlightID: SettingsTab.terminal.highlightID(for: "Bold as bright")),
            SettingsSearchEntry(tab: .terminal, title: "Cursor style", keywords: ["terminal", "cursor", "block", "underline", "bar", "blink"], highlightID: SettingsTab.terminal.highlightID(for: "Cursor style")),
            SettingsSearchEntry(tab: .terminal, title: "Scrollback lines", keywords: ["terminal", "scrollback", "buffer", "history"], highlightID: SettingsTab.terminal.highlightID(for: "Scrollback lines")),
            SettingsSearchEntry(tab: .terminal, title: "Option as Meta", keywords: ["terminal", "option", "meta", "alt", "key"], highlightID: SettingsTab.terminal.highlightID(for: "Option as Meta")),
            SettingsSearchEntry(tab: .terminal, title: "Mouse reporting", keywords: ["terminal", "mouse", "reporting", "vim", "tmux"], highlightID: SettingsTab.terminal.highlightID(for: "Mouse reporting")),

            // ---- Rows that existed in the panes but were not searchable ----
            //
            // The index above is hand-maintained, and had drifted badly: 317
            // rows carry a .settingsHighlight(id:) and only 217 were listed, so
            // 121 settings could not be found by searching for them.
            // These entries are generated from the panes' own highlight ids, so
            // the title and the scroll target cannot disagree.
            // tests/run_settingssearch_tests.sh fails if the two drift again.
            SettingsSearchEntry(tab: .appearance, title: "Closed notch / pill width", keywords: ["closed", "notch", "pill", "width", "appearance"], highlightID: SettingsTab.appearance.highlightID(for: "Closed notch / pill width")),
            SettingsSearchEntry(tab: .appearance, title: "Copy as", keywords: ["copy", "appearance"], highlightID: SettingsTab.appearance.highlightID(for: "Copy as")),
            SettingsSearchEntry(tab: .appearance, title: "Customize physical notch width", keywords: ["customize", "physical", "notch", "width", "appearance"], highlightID: SettingsTab.appearance.highlightID(for: "Customize physical notch width")),
            SettingsSearchEntry(tab: .appearance, title: "Expanded notch width", keywords: ["expanded", "notch", "width", "appearance"], highlightID: SettingsTab.appearance.highlightID(for: "Expanded notch width")),
            SettingsSearchEntry(tab: .appearance, title: "Open and close", keywords: ["open", "close", "appearance"], highlightID: SettingsTab.appearance.highlightID(for: "Open and close")),
            SettingsSearchEntry(tab: .appearance, title: "Screen colour picker", keywords: ["screen", "colour", "picker", "appearance"], highlightID: SettingsTab.appearance.highlightID(for: "Screen colour picker")),
            SettingsSearchEntry(tab: .appearance, title: "Tint the player with the album art", keywords: ["tint", "player", "album", "art", "appearance"], highlightID: SettingsTab.appearance.highlightID(for: "Tint the player with the album art")),
            SettingsSearchEntry(tab: .battery, title: "Record battery history", keywords: ["record", "battery", "history"], highlightID: SettingsTab.battery.highlightID(for: "Record battery history")),
            SettingsSearchEntry(tab: .calendar, title: "Calendar App", keywords: ["calendar", "app"], highlightID: SettingsTab.calendar.highlightID(for: "Calendar App")),
            SettingsSearchEntry(tab: .calendar, title: "Enable third-party calendar app launch", keywords: ["third-party", "calendar", "app", "launch"], highlightID: SettingsTab.calendar.highlightID(for: "Enable third-party calendar app launch")),
            SettingsSearchEntry(tab: .calendar, title: "Fantastical Default View", keywords: ["fantastical", "default", "view", "calendar"], highlightID: SettingsTab.calendar.highlightID(for: "Fantastical Default View")),
            SettingsSearchEntry(tab: .claudeUsage, title: "Resume the halted session automatically", keywords: ["resume", "halted", "session", "automatically", "claude usage"], highlightID: SettingsTab.claudeUsage.highlightID(for: "Resume the halted session automatically")),
            SettingsSearchEntry(tab: .claudeUsage, title: "Codex recovery", keywords: ["codex", "ai", "tracker", "reset", "usage", "auto", "resume", "continue"], highlightID: SettingsTab.claudeUsage.highlightID(for: "Codex recovery")),
            SettingsSearchEntry(tab: .claudeUsage, title: "Resume with", keywords: ["resume", "claude usage"], highlightID: SettingsTab.claudeUsage.highlightID(for: "Resume with")),
            SettingsSearchEntry(tab: .claudeUsage, title: "Show in the notch", keywords: ["notch", "claude usage"], highlightID: SettingsTab.claudeUsage.highlightID(for: "Show in the notch")),
            SettingsSearchEntry(tab: .claudeUsage, title: "Watch for usage limits", keywords: ["watch", "usage", "limits", "claude usage"], highlightID: SettingsTab.claudeUsage.highlightID(for: "Watch for usage limits")),
            SettingsSearchEntry(tab: .claudeUsage, title: "ntfy topic", keywords: ["ntfy", "topic", "claude usage"], highlightID: SettingsTab.claudeUsage.highlightID(for: "ntfy topic")),
            SettingsSearchEntry(tab: .clipboard, title: "Clear clipboard on sleep and lock", keywords: ["also", "clear", "sleep", "lock", "clipboard"], highlightID: SettingsTab.clipboard.highlightID(for: "Clear clipboard on sleep and lock")),
            SettingsSearchEntry(tab: .clipboard, title: "Clean tracking parameters from copied links", keywords: ["clean", "tracking", "parameters", "copied", "links", "clipboard"], highlightID: SettingsTab.clipboard.highlightID(for: "Clean tracking parameters from copied links")),
            SettingsSearchEntry(tab: .clipboard, title: "Empty the clipboard after a delay", keywords: ["empty", "clipboard", "after", "delay"], highlightID: SettingsTab.clipboard.highlightID(for: "Empty the clipboard after a delay")),
            SettingsSearchEntry(tab: .downloads, title: "Download indicator style", keywords: ["download", "indicator", "style", "downloads"], highlightID: SettingsTab.downloads.highlightID(for: "Download indicator style")),
            SettingsSearchEntry(tab: .downloads, title: "Enable download detection", keywords: ["download", "detection", "downloads"], highlightID: SettingsTab.downloads.highlightID(for: "Enable download detection")),
            SettingsSearchEntry(tab: .downloads, title: "Icon", keywords: ["icon", "downloads"], highlightID: SettingsTab.downloads.highlightID(for: "Icon")),
            SettingsSearchEntry(tab: .gemini, title: "AI Assistant", keywords: ["assistant", "gemini"], highlightID: SettingsTab.gemini.highlightID(for: "AI Assistant")),
            SettingsSearchEntry(tab: .general, title: "Count fullscreen apps as desktops", keywords: ["count", "fullscreen", "apps", "desktops", "general"], highlightID: SettingsTab.general.highlightID(for: "Count fullscreen apps as desktops")),
            SettingsSearchEntry(tab: .general, title: "Eye break reminders", keywords: ["eye", "break", "reminders", "general"], highlightID: SettingsTab.general.highlightID(for: "Eye break reminders")),
            SettingsSearchEntry(tab: .general, title: "File shelf", keywords: ["file", "shelf", "general"], highlightID: SettingsTab.general.highlightID(for: "File shelf")),
            SettingsSearchEntry(tab: .general, title: "Gesture skip behavior", keywords: ["gesture", "skip", "behavior", "general"], highlightID: SettingsTab.general.highlightID(for: "Gesture skip behavior")),
            SettingsSearchEntry(tab: .general, title: "Horizontal media gestures", keywords: ["horizontal", "media", "gestures", "general"], highlightID: SettingsTab.general.highlightID(for: "Horizontal media gestures")),
            SettingsSearchEntry(tab: .general, title: "Ignore repeats within", keywords: ["ignore", "repeats", "within", "general"], highlightID: SettingsTab.general.highlightID(for: "Ignore repeats within")),
            SettingsSearchEntry(tab: .general, title: "Invert horizontal scrolling", keywords: ["invert", "horizontal", "scrolling", "general"], highlightID: SettingsTab.general.highlightID(for: "Invert horizontal scrolling")),
            SettingsSearchEntry(tab: .general, title: "Invert mouse wheel scrolling", keywords: ["invert", "mouse", "wheel", "scrolling", "general"], highlightID: SettingsTab.general.highlightID(for: "Invert mouse wheel scrolling")),
            SettingsSearchEntry(tab: .general, title: "Lock clipboard history", keywords: ["lock", "clipboard", "history", "general"], highlightID: SettingsTab.general.highlightID(for: "Lock clipboard history")),
            SettingsSearchEntry(tab: .general, title: "Lock notes", keywords: ["lock", "notes", "general"], highlightID: SettingsTab.general.highlightID(for: "Lock notes")),
            SettingsSearchEntry(tab: .general, title: "Mouse side buttons go back and forward", keywords: ["mouse", "side", "buttons", "back", "forward", "general"], highlightID: SettingsTab.general.highlightID(for: "Mouse side buttons go back and forward")),
            SettingsSearchEntry(tab: .general, title: "Settle for", keywords: ["settle", "general"], highlightID: SettingsTab.general.highlightID(for: "Settle for")),
            SettingsSearchEntry(tab: .general, title: "Show battery indicator in Minimalistic UI", keywords: ["battery", "indicator", "minimalistic", "general"], highlightID: SettingsTab.general.highlightID(for: "Show battery indicator in Minimalistic UI")),
            SettingsSearchEntry(tab: .general, title: "Show battery percentage inside icon", keywords: ["battery", "percentage", "inside", "icon", "general"], highlightID: SettingsTab.general.highlightID(for: "Show battery percentage inside icon")),
            SettingsSearchEntry(tab: .general, title: "Show desktop number", keywords: ["desktop", "number", "general"], highlightID: SettingsTab.general.highlightID(for: "Show desktop number")),
            SettingsSearchEntry(tab: .general, title: "Window tiling (macOS)", keywords: ["snap", "edges", "tile", "native", "macos", "drag windows"], highlightID: SettingsTab.general.highlightID(for: "Window tiling (macOS)")),
            SettingsSearchEntry(tab: .general, title: "Enable custom window shortcuts", keywords: ["snap", "windows", "screen", "edges", "general"], highlightID: SettingsTab.general.highlightID(for: "Enable custom window shortcuts")),
            SettingsSearchEntry(tab: .general, title: "Stay unlocked for", keywords: ["stay", "unlocked", "general"], highlightID: SettingsTab.general.highlightID(for: "Stay unlocked for")),
            SettingsSearchEntry(tab: .general, title: "System stats", keywords: ["system", "stats", "general", "cpu", "gpu", "temperature", "network", "memory pressure", "battery"], highlightID: SettingsTab.general.highlightID(for: "System stats")),
            SettingsSearchEntry(tab: .gitCommit, title: "Add Repository…", keywords: ["add", "repository…", "git commit"], highlightID: SettingsTab.gitCommit.highlightID(for: "Add Repository…")),
            SettingsSearchEntry(tab: .gitCommit, title: "Also commit uncommitted changes", keywords: ["also", "commit", "uncommitted", "changes", "git commit"], highlightID: SettingsTab.gitCommit.highlightID(for: "Also commit uncommitted changes")),
            SettingsSearchEntry(tab: .gitCommit, title: "Commit Now", keywords: ["commit", "now", "git commit"], highlightID: SettingsTab.gitCommit.highlightID(for: "Commit Now")),
            SettingsSearchEntry(tab: .gitCommit, title: "Commit at a random time", keywords: ["commit", "random", "time", "git commit"], highlightID: nil),
            SettingsSearchEntry(tab: .gitCommit, title: "Commits per day", keywords: ["commits", "per", "day", "git commit"], highlightID: nil),
            SettingsSearchEntry(tab: .gitCommit, title: "Random number of commits", keywords: ["random", "number", "commits", "daily", "range"], highlightID: nil),
            SettingsSearchEntry(tab: .gitCommit, title: "Minimum commits per day", keywords: ["minimum", "commits", "daily", "range"], highlightID: nil),
            SettingsSearchEntry(tab: .gitCommit, title: "Maximum commits per day", keywords: ["maximum", "commits", "daily", "range"], highlightID: nil),
            SettingsSearchEntry(tab: .gitCommit, title: "Message", keywords: ["message", "git commit"], highlightID: SettingsTab.gitCommit.highlightID(for: "Message")),
            SettingsSearchEntry(tab: .gitCommit, title: "Not after", keywords: ["not", "after", "git commit"], highlightID: nil),
            SettingsSearchEntry(tab: .gitCommit, title: "Not before", keywords: ["not", "before", "git commit"], highlightID: nil),
            SettingsSearchEntry(tab: .gitCommit, title: "Push after committing", keywords: ["push", "after", "committing", "git commit"], highlightID: SettingsTab.gitCommit.highlightID(for: "Push after committing")),
            SettingsSearchEntry(tab: .gitCommit, title: "Time of day", keywords: ["time", "day", "git commit"], highlightID: SettingsTab.gitCommit.highlightID(for: "Time of day")),
            SettingsSearchEntry(tab: .gitCommit, title: "Vary the commit message", keywords: ["vary", "commit", "message", "git commit"], highlightID: nil),
            SettingsSearchEntry(tab: .hudAndOSD, title: "Play feedback when volume is changed", keywords: ["play", "feedback", "volume", "changed", "hud and o s d"], highlightID: SettingsTab.hudAndOSD.highlightID(for: "Play feedback when volume is changed")),
            SettingsSearchEntry(tab: .hudAndOSD, title: "Use F1 and F2 for brightness", keywords: ["brightness", "hud and o s d"], highlightID: SettingsTab.hudAndOSD.highlightID(for: "Use F1 and F2 for brightness")),
            SettingsSearchEntry(tab: .hudAndOSD, title: "Use F10, F11 and F12 for volume", keywords: ["volume keys", "function keys", "external keyboard", "f10", "f11", "f12", "mute", "system hud"], highlightID: SettingsTab.hudAndOSD.highlightID(for: "Use F10, F11 and F12 for volume")),
            SettingsSearchEntry(tab: .launcher, title: "Open switcher", keywords: ["open", "switcher", "launcher"], highlightID: SettingsTab.launcher.highlightID(for: "Open switcher")),
            SettingsSearchEntry(tab: .launcher, title: "Open switcher backwards", keywords: ["open", "switcher", "backwards", "launcher"], highlightID: SettingsTab.launcher.highlightID(for: "Open switcher backwards")),
            SettingsSearchEntry(tab: .launcher, title: "Ring size", keywords: ["ring", "size", "launcher"], highlightID: SettingsTab.launcher.highlightID(for: "Ring size")),
            SettingsSearchEntry(tab: .liveActivities, title: "Caps Lock color", keywords: ["caps", "lock", "color", "live activities"], highlightID: SettingsTab.liveActivities.highlightID(for: "Caps Lock color")),
            SettingsSearchEntry(tab: .liveActivities, title: "Show Caps Lock Indicator", keywords: ["caps", "lock", "indicator", "live activities"], highlightID: SettingsTab.liveActivities.highlightID(for: "Show Caps Lock Indicator")),
            SettingsSearchEntry(tab: .liveActivities, title: "Show Caps Lock label", keywords: ["caps", "lock", "label", "live activities"], highlightID: SettingsTab.liveActivities.highlightID(for: "Show Caps Lock label")),
            SettingsSearchEntry(tab: .liveActivities, title: "Show Focus as brief toast", keywords: ["focus", "brief", "toast", "live activities"], highlightID: SettingsTab.liveActivities.highlightID(for: "Show Focus as brief toast")),
            SettingsSearchEntry(tab: .lockScreen, title: "Fullscreen artwork on right-click", keywords: ["fullscreen", "artwork", "right-click", "lock screen"], highlightID: SettingsTab.lockScreen.highlightID(for: "Fullscreen artwork on right-click")),
            SettingsSearchEntry(tab: .lockScreen, title: "Glass mode", keywords: ["glass", "mode", "lock screen"], highlightID: SettingsTab.lockScreen.highlightID(for: "Glass mode")),
            SettingsSearchEntry(tab: .lockScreen, title: "Hide active event and show next upcoming event", keywords: ["hide", "active", "event", "next", "upcoming", "lock screen"], highlightID: SettingsTab.lockScreen.highlightID(for: "Hide active event and show next upcoming event")),
            SettingsSearchEntry(tab: .lockScreen, title: "Keep album art visible during fullscreen artwork", keywords: ["keep", "album", "art", "visible", "during", "lock screen"], highlightID: SettingsTab.lockScreen.highlightID(for: "Keep album art visible during fullscreen artwork")),
            SettingsSearchEntry(tab: .lockScreen, title: "Show countdown", keywords: ["countdown", "lock screen"], highlightID: SettingsTab.lockScreen.highlightID(for: "Show countdown")),
            SettingsSearchEntry(tab: .lockScreen, title: "Show event for entire duration", keywords: ["event", "entire", "duration", "lock screen"], highlightID: SettingsTab.lockScreen.highlightID(for: "Show event for entire duration")),
            SettingsSearchEntry(tab: .lockScreen, title: "Show events from all calendars", keywords: ["events", "all", "calendars", "lock screen"], highlightID: SettingsTab.lockScreen.highlightID(for: "Show events from all calendars")),
            SettingsSearchEntry(tab: .lockScreen, title: "Show events within the next", keywords: ["events", "within", "next", "lock screen"], highlightID: SettingsTab.lockScreen.highlightID(for: "Show events within the next")),
            SettingsSearchEntry(tab: .lockScreen, title: "Show focus widget", keywords: ["focus", "widget", "lock screen"], highlightID: SettingsTab.lockScreen.highlightID(for: "Show focus widget")),
            SettingsSearchEntry(tab: .lockScreen, title: "Show merged AirPlay and output devices", keywords: ["merged", "airplay", "output", "devices", "lock screen"], highlightID: SettingsTab.lockScreen.highlightID(for: "Show merged AirPlay and output devices")),
            SettingsSearchEntry(tab: .lockScreen, title: "Show next calendar event", keywords: ["next", "calendar", "event", "lock screen"], highlightID: SettingsTab.lockScreen.highlightID(for: "Show next calendar event")),
            SettingsSearchEntry(tab: .lockScreen, title: "Show start time after event begins", keywords: ["start", "time", "after", "event", "begins", "lock screen"], highlightID: SettingsTab.lockScreen.highlightID(for: "Show start time after event begins")),
            SettingsSearchEntry(tab: .lockScreen, title: "Show sunrise time", keywords: ["sunrise", "time", "lock screen"], highlightID: SettingsTab.lockScreen.highlightID(for: "Show sunrise time")),
            SettingsSearchEntry(tab: .lockScreen, title: "Show time remaining", keywords: ["time", "remaining", "lock screen"], highlightID: SettingsTab.lockScreen.highlightID(for: "Show time remaining")),
            SettingsSearchEntry(tab: .lockScreen, title: "Use album art layout over fullscreen canvas", keywords: ["album", "art", "layout", "over", "fullscreen", "lock screen"], highlightID: SettingsTab.lockScreen.highlightID(for: "Use album art layout over fullscreen canvas")),
            SettingsSearchEntry(tab: .lockScreen, title: "Use enhanced liquid border", keywords: ["enhanced", "liquid", "border", "lock screen"], highlightID: SettingsTab.lockScreen.highlightID(for: "Use enhanced liquid border")),
            SettingsSearchEntry(tab: .media, title: "Enable real-time waveform", keywords: ["real-time", "waveform", "media"], highlightID: SettingsTab.media.highlightID(for: "Enable real-time waveform")),
            SettingsSearchEntry(tab: .media, title: "Lyrics timing", keywords: ["lyrics", "timing", "media"], highlightID: SettingsTab.media.highlightID(for: "Lyrics timing")),
            SettingsSearchEntry(tab: .media, title: "Per-app mute", keywords: ["per-app", "mute", "media"], highlightID: SettingsTab.media.highlightID(for: "Per-app mute")),
            SettingsSearchEntry(tab: .media, title: "Show media controls in Dynamic Island", keywords: ["media", "controls", "dynamic", "island"], highlightID: SettingsTab.media.highlightID(for: "Show media controls in Dynamic Island")),
            SettingsSearchEntry(tab: .media, title: "Show song title and artist in closed notch", keywords: ["song", "title", "artist", "closed", "notch", "media"], highlightID: SettingsTab.media.highlightID(for: "Show song title and artist in closed notch")),
            SettingsSearchEntry(tab: .media, title: "Translate lyrics", keywords: ["translate", "lyrics", "media"], highlightID: SettingsTab.media.highlightID(for: "Translate lyrics")),
            SettingsSearchEntry(tab: .menuBar, title: "Add an always-hidden section", keywords: ["add", "always-hidden", "section", "menu bar"], highlightID: SettingsTab.menuBar.highlightID(for: "Add an always-hidden section")),
            SettingsSearchEntry(tab: .menuBar, title: "Expand on hover", keywords: ["expand", "hover", "menu bar"], highlightID: SettingsTab.menuBar.highlightID(for: "Expand on hover")),
            SettingsSearchEntry(tab: .menuBar, title: "Hide again after", keywords: ["hide", "again", "after", "menu bar"], highlightID: SettingsTab.menuBar.highlightID(for: "Hide again after")),
            SettingsSearchEntry(tab: .menuBar, title: "Show Items", keywords: ["items", "menu bar"], highlightID: SettingsTab.menuBar.highlightID(for: "Show Items")),
            SettingsSearchEntry(tab: .menuBar, title: "Show or hide", keywords: ["hide", "menu bar"], highlightID: SettingsTab.menuBar.highlightID(for: "Show or hide")),
            SettingsSearchEntry(tab: .notes, title: "Sync Now", keywords: ["sync", "now", "notes"], highlightID: SettingsTab.notes.highlightID(for: "Sync Now")),
            SettingsSearchEntry(tab: .notes, title: "Sync with Apple Notes", keywords: ["sync", "apple", "notes"], highlightID: SettingsTab.notes.highlightID(for: "Sync with Apple Notes")),
            SettingsSearchEntry(tab: .terminal, title: "Font family", keywords: ["font", "family", "terminal"], highlightID: SettingsTab.terminal.highlightID(for: "Font family")),
            SettingsSearchEntry(tab: .terminal, title: "Keep terminal open", keywords: ["keep", "terminal", "open"], highlightID: SettingsTab.terminal.highlightID(for: "Keep terminal open")),
            SettingsSearchEntry(tab: .timer, title: "Custom timer style", keywords: ["custom", "timer", "style"], highlightID: SettingsTab.timer.highlightID(for: "Custom timer style")),
            SettingsSearchEntry(tab: .timer, title: "Show preset list in timer tab", keywords: ["preset", "list", "timer", "tab"], highlightID: SettingsTab.timer.highlightID(for: "Show preset list in timer tab")),
            SettingsSearchEntry(tab: .timer, title: "Timer controls appear as", keywords: ["timer", "controls", "appear"], highlightID: SettingsTab.timer.highlightID(for: "Timer controls appear as")),
            SettingsSearchEntry(tab: .todo, title: "Clear Completed", keywords: ["clear", "completed", "todo"], highlightID: SettingsTab.todo.highlightID(for: "Clear Completed")),
            SettingsSearchEntry(tab: .todo, title: "Show completed items", keywords: ["completed", "items", "todo"], highlightID: SettingsTab.todo.highlightID(for: "Show completed items")),
            SettingsSearchEntry(tab: .todo, title: "Storage & Backup", keywords: ["backup", "restore", "export", "persistence", "todo", "file"], highlightID: SettingsTab.todo.highlightID(for: "Storage & Backup")),
            SettingsSearchEntry(tab: .vinyl, title: "Backing", keywords: ["backing", "vinyl"], highlightID: SettingsTab.vinyl.highlightID(for: "Backing")),
            SettingsSearchEntry(tab: .vinyl, title: "Layer", keywords: ["layer", "vinyl"], highlightID: SettingsTab.vinyl.highlightID(for: "Layer")),
            SettingsSearchEntry(tab: .vinyl, title: "Show progress", keywords: ["progress", "vinyl"], highlightID: SettingsTab.vinyl.highlightID(for: "Show progress")),
            SettingsSearchEntry(tab: .vinyl, title: "Show the tonearm", keywords: ["tonearm", "vinyl"], highlightID: SettingsTab.vinyl.highlightID(for: "Show the tonearm")),
            SettingsSearchEntry(tab: .vinyl, title: "Tint with the album colour", keywords: ["tint", "album", "colour", "vinyl"], highlightID: SettingsTab.vinyl.highlightID(for: "Tint with the album colour")),
            SettingsSearchEntry(tab: .launcher, title: "Clock", keywords: ["clock", "launcher"], highlightID: SettingsTab.launcher.highlightID(for: "Clock")),
            SettingsSearchEntry(tab: .launcher, title: "Now playing", keywords: ["now", "playing", "launcher"], highlightID: SettingsTab.launcher.highlightID(for: "Now playing")),
            SettingsSearchEntry(tab: .launcher, title: "Order", keywords: ["order", "launcher"], highlightID: SettingsTab.launcher.highlightID(for: "Order")),
            SettingsSearchEntry(tab: .launcher, title: "Paging", keywords: ["paging", "launcher"], highlightID: SettingsTab.launcher.highlightID(for: "Paging")),
            SettingsSearchEntry(tab: .launcher, title: "Remember the last search for", keywords: ["remember", "last", "search", "launcher"], highlightID: SettingsTab.launcher.highlightID(for: "Remember the last search for")),
            SettingsSearchEntry(tab: .launcher, title: "Weather", keywords: ["weather", "launcher"], highlightID: SettingsTab.launcher.highlightID(for: "Weather")),
            SettingsSearchEntry(tab: .launcher, title: "When typing", keywords: ["typing", "launcher"], highlightID: SettingsTab.launcher.highlightID(for: "When typing")),
            SettingsSearchEntry(tab: .media, title: "Lines shown", keywords: ["lines", "shown", "media"], highlightID: SettingsTab.media.highlightID(for: "Lines shown")),
            SettingsSearchEntry(tab: .hudAndOSD, title: "Drag the HUD to set the value", keywords: ["drag", "hud", "set", "value", "hud and o s d"], highlightID: SettingsTab.hudAndOSD.highlightID(for: "Drag the HUD to set the value")),
            SettingsSearchEntry(tab: .launcher, title: "Remove all folders", keywords: ["remove", "all", "folders", "launcher"], highlightID: SettingsTab.launcher.highlightID(for: "Remove all folders")),
            SettingsSearchEntry(tab: .launcher, title: "Reset custom order", keywords: ["reset", "custom", "order", "launcher"], highlightID: SettingsTab.launcher.highlightID(for: "Reset custom order")),
            SettingsSearchEntry(tab: .launcher, title: "Background style", keywords: ["background", "style", "launcher"], highlightID: SettingsTab.launcher.highlightID(for: "Background style")),
            SettingsSearchEntry(tab: .launcher, title: "Hot corner trigger", keywords: ["hot", "corner", "trigger", "launcher"], highlightID: SettingsTab.launcher.highlightID(for: "Hot corner trigger")),
            SettingsSearchEntry(tab: .launcher, title: "Launchpad size", keywords: ["presentation", "fullscreen", "compact", "panel", "launcher"], highlightID: SettingsTab.launcher.highlightID(for: "Launchpad size")),
            SettingsSearchEntry(tab: .launcher, title: "Show Categories page", keywords: ["categories", "library", "launcher"], highlightID: SettingsTab.launcher.highlightID(for: "Show Categories page")),
            SettingsSearchEntry(tab: .menuBar, title: "Always-hidden", keywords: ["always-hidden", "menu bar"], highlightID: SettingsTab.menuBar.highlightID(for: "Always-hidden")),
            SettingsSearchEntry(tab: .menuBar, title: "Show Always-Hidden", keywords: ["always-hidden", "menu bar"], highlightID: SettingsTab.menuBar.highlightID(for: "Show Always-Hidden")),
            SettingsSearchEntry(tab: .todo, title: "Secondary direction", keywords: ["secondary", "direction", "todo"], highlightID: SettingsTab.todo.highlightID(for: "Secondary direction")),
            SettingsSearchEntry(tab: .clipboard, title: "Clipboard history retention", keywords: ["clipboard", "history", "retention"], highlightID: SettingsTab.clipboard.highlightID(for: "Clipboard history retention")),
            SettingsSearchEntry(tab: .clipboard, title: "Export clipboard backup", keywords: ["export", "clipboard", "backup"], highlightID: SettingsTab.clipboard.highlightID(for: "Export clipboard backup")),
            SettingsSearchEntry(tab: .clipboard, title: "Import clipboard backup", keywords: ["import", "clipboard", "backup"], highlightID: SettingsTab.clipboard.highlightID(for: "Import clipboard backup")),
            SettingsSearchEntry(tab: .clipboard, title: "Pause clipboard capture", keywords: ["pause", "clipboard", "capture"], highlightID: SettingsTab.clipboard.highlightID(for: "Pause clipboard capture")),
            SettingsSearchEntry(tab: .clipboard, title: "Skip private clipboard copies", keywords: ["skip", "private", "clipboard", "copies"], highlightID: SettingsTab.clipboard.highlightID(for: "Skip private clipboard copies")),
            SettingsSearchEntry(tab: .hudAndOSD, title: "Circular diameter", keywords: ["circular", "diameter", "hud and o s d"], highlightID: SettingsTab.hudAndOSD.highlightID(for: "Circular diameter")),
            SettingsSearchEntry(tab: .hudAndOSD, title: "Circular percentage", keywords: ["circular", "percentage", "hud and o s d"], highlightID: SettingsTab.hudAndOSD.highlightID(for: "Circular percentage")),
            SettingsSearchEntry(tab: .hudAndOSD, title: "Circular preview", keywords: ["circular", "preview", "hud and o s d"], highlightID: SettingsTab.hudAndOSD.highlightID(for: "Circular preview")),
            SettingsSearchEntry(tab: .hudAndOSD, title: "Circular ring thickness", keywords: ["circular", "ring", "thickness", "hud and o s d"], highlightID: SettingsTab.hudAndOSD.highlightID(for: "Circular ring thickness")),
            SettingsSearchEntry(tab: .hudAndOSD, title: "Circular size preset", keywords: ["circular", "size", "preset", "hud and o s d"], highlightID: SettingsTab.hudAndOSD.highlightID(for: "Circular size preset")),
            SettingsSearchEntry(tab: .launcher, title: "Add quicklink", keywords: ["add", "quicklink", "launcher"], highlightID: SettingsTab.launcher.highlightID(for: "Add quicklink")),
            SettingsSearchEntry(tab: .timer, title: "Automatic focus phases", keywords: ["automatic", "focus", "phases", "timer"], highlightID: SettingsTab.timer.highlightID(for: "Automatic focus phases")),
            SettingsSearchEntry(tab: .timer, title: "Focus duration", keywords: ["focus", "duration", "timer"], highlightID: SettingsTab.timer.highlightID(for: "Focus duration")),
            SettingsSearchEntry(tab: .timer, title: "Focus rounds", keywords: ["focus", "rounds", "timer"], highlightID: SettingsTab.timer.highlightID(for: "Focus rounds")),
            SettingsSearchEntry(tab: .timer, title: "Long break duration", keywords: ["long", "break", "duration", "timer"], highlightID: SettingsTab.timer.highlightID(for: "Long break duration")),
            SettingsSearchEntry(tab: .timer, title: "Short break duration", keywords: ["short", "break", "duration", "timer"], highlightID: SettingsTab.timer.highlightID(for: "Short break duration")),
            SettingsSearchEntry(tab: .appearance, title: "Customize lock screen widgets", keywords: ["customize", "lock", "screen", "widgets", "appearance"], highlightID: SettingsTab.appearance.highlightID(for: "Customize lock screen widgets")),
            SettingsSearchEntry(tab: .timer, title: "Customize the lock screen timer", keywords: ["customize", "lock", "screen", "timer"], highlightID: SettingsTab.timer.highlightID(for: "Customize the lock screen timer")),
            SettingsSearchEntry(tab: .calendar, title: "Customize lock screen calendar and reminders", keywords: ["customize", "lock", "screen", "calendar", "reminders"], highlightID: SettingsTab.calendar.highlightID(for: "Customize lock screen calendar and reminders")),
            SettingsSearchEntry(tab: .devices, title: "Show AirPods listening mode changes", keywords: ["airpods", "listening", "mode", "changes", "devices"], highlightID: SettingsTab.devices.highlightID(for: "Show AirPods listening mode changes")),
            SettingsSearchEntry(tab: .lockScreen, title: "Enable album art parallax", keywords: ["album", "art", "parallax", "lock screen"], highlightID: SettingsTab.lockScreen.highlightID(for: "Enable album art parallax")),
            SettingsSearchEntry(tab: .media, title: "Customize the lock screen player", keywords: ["customize", "lock", "screen", "player", "media"], highlightID: SettingsTab.media.highlightID(for: "Customize the lock screen player")),
            SettingsSearchEntry(tab: .workspaceModes, title: "Enable Workspace Modes", keywords: ["workspace", "modes", "workspace modes"], highlightID: SettingsTab.workspaceModes.highlightID(for: "Enable Workspace Modes")),
            SettingsSearchEntry(tab: .launcher, title: "Opening page", keywords: ["opening", "page", "launcher"], highlightID: SettingsTab.launcher.highlightID(for: "Opening page")),
            SettingsSearchEntry(tab: .launcher, title: "Customize all player layouts", keywords: ["customize", "all", "player", "layouts", "launcher"], highlightID: SettingsTab.launcher.highlightID(for: "Customize all player layouts")),
            SettingsSearchEntry(tab: .lockScreen, title: "Use animated fullscreen artwork", keywords: ["animated", "fullscreen", "artwork", "lock screen"], highlightID: SettingsTab.lockScreen.highlightID(for: "Use animated fullscreen artwork")),
            SettingsSearchEntry(tab: .media, title: "Monitor media playback", keywords: ["monitor", "media", "playback"], highlightID: SettingsTab.media.highlightID(for: "Monitor media playback")),
            SettingsSearchEntry(tab: .general, title: "Show Shelf in notch", keywords: ["shelf", "notch", "general"], highlightID: SettingsTab.general.highlightID(for: "Show Shelf in notch")),
            SettingsSearchEntry(tab: .calendar, title: "Enable Calendar events", keywords: ["calendar", "events"], highlightID: SettingsTab.calendar.highlightID(for: "Enable Calendar events")),
        ]

    private func isTabVisible(_ tab: SettingsTab) -> Bool {
        switch tab {
        case .timer, .clipboard, .notes, .terminal:
            return !enableMinimalisticUI
        default:
            return true
        }
    }

    @ViewBuilder
    private func detailView(for tab: SettingsTab) -> some View {
        switch tab {
        case .general:
            SettingsForm(tab: .general) {
                GeneralSettings()
            }
        case .liveActivities:
            SettingsForm(tab: .liveActivities) {
                LiveActivitiesSettings()
            }
        case .appearance:
            SettingsForm(tab: .appearance) {
                Appearance()
            }
        case .lockScreen:
            SettingsForm(tab: .lockScreen) {
                LockScreenSettings()
            }
        case .media:
            SettingsForm(tab: .media) {
                Media()
            }
        case .vinyl:
            SettingsForm(tab: .vinyl) {
                VinylSettings()
            }
        case .devices:
            SettingsForm(tab: .devices) {
                DevicesSettingsView()
            }
        case .timer:
            SettingsForm(tab: .timer) {
                TimerSettings()
            }
        case .calendar:
            SettingsForm(tab: .calendar) {
                CalendarSettings()
            }
        case .hudAndOSD:
            SettingsForm(tab: .hudAndOSD) {
                HUDAndOSDSettingsView()
            }
        case .battery:
            SettingsForm(tab: .battery) {
                Charge()
            }
        case .menuBar:
            SettingsForm(tab: .menuBar) {
                MenuBarSettings()
            }
        case .dictation:
            SettingsForm(tab: .dictation) {
                DictationSettings()
            }
        case .connections:
            SettingsForm(tab: .connections) { SettingsIntegrations() }
        case .docks:
            SettingsForm(tab: .docks) { Form { SettingsDocks() } }
        case .workspaceModes:
            SettingsForm(tab: .workspaceModes) { Form { SettingsWorkspaceModes() } }
        case .launcher:
            SettingsForm(tab: .launcher) {
                LauncherSettings()
            }
        case .claudeUsage:
            SettingsForm(tab: .claudeUsage) {
                ClaudeUsageSettings()
            }
        case .clipboard:
            SettingsForm(tab: .clipboard) {
                ClipboardSettings()
            }
        case .downloads:
            SettingsForm(tab: .downloads) {
                Downloads()
            }
        case .shortcuts:
            SettingsForm(tab: .shortcuts) {
                Shortcuts()
            }
        case .notes:
            SettingsForm(tab: .notes) {
                NotesSettingsView()
            }
        case .cleanup:
            SettingsCleanup()
        case .features:
            SettingsFeatures()
        case .gemini:
            AIAssistantSettings()
        case .todo:
            SettingsForm(tab: .todo) {
                TodoSettings()
            }
        case .terminal:
            SettingsForm(tab: .terminal) {
                TerminalSettings()
            }
        case .gitCommit:
            SettingsForm(tab: .gitCommit) {
                GitCommitSettings()
            }
        case .about:
            if let controller = updaterController {
                SettingsForm(tab: .about) {
                    About(updaterController: controller)
                }
            } else {
                SettingsForm(tab: .about) {
                    About(updaterController: SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil))
                }
            }
        }
    }
}

func customBadge(text: String) -> some View {
    Text(LocalizedStringKey(text))
        .foregroundStyle(.secondary)
        .font(.footnote.bold())
        .padding(.vertical, 3)
        .padding(.horizontal, 6)
        .background(Color(nsColor: .secondarySystemFill))
        .clipShape(.capsule)
}

func alphaBadge() -> some View {
    Text("ALPHA")
        .font(.system(size: 10, weight: .bold))
        .foregroundStyle(Color.white)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(
            Capsule()
                .fill(Color.orange.opacity(0.9))
        )
}
