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
import AnchorUtilities
import Defaults
import Sparkle
import SwiftUI

/// Renders UI to PNGs so it can be reviewed without a screen-recording grant.
///
/// Set `ANCHOR_RENDER_UI` to a directory and launch the app: it writes a
/// snapshot of each major surface there and exits. Development aid only.
///
/// Uses a real `NSHostingView` in a window rather than `ImageRenderer`, because
/// ImageRenderer draws a placeholder for AppKit-backed controls (`TextField`
/// comes out as a solid yellow bar) and never materialises lazy containers, so
/// a `LazyHStack` of app tiles renders completely empty.
enum UISnapshotHarness {
    /// Debug-only. The harness renders settings panes, and a settings pane may
    /// read a credential to display it — `ClaudeUsageSettings` loads the ntfy
    /// topic out of the Keychain on `onAppear`. In a signed Release that turned
    /// the Keychain ACL into a no-op: the process doing the reading *is* Anchor,
    /// so securityd hands the secret over without a prompt, and the harness then
    /// writes it to a PNG at a path the caller chose via the environment. Anyone
    /// running as the user could `open -n /Applications/Anchor.app
    /// --env ANCHOR_RENDER_UI=/tmp/x` and read the topic out of the image.
    static var requestedDirectory: URL? {
        #if DEBUG
        return ProcessInfo.processInfo.environment["ANCHOR_RENDER_UI"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        }
        #else
        return nil
        #endif
    }

    @MainActor
    static func renderAndExit(into directory: URL) {
        try? FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)

        AppIndex.shared.refresh()

        Task { @MainActor in
            // Let the index scan and the first icons land, or the grid would be
            // a sheet of placeholder rectangles.
            try? await Task.sleep(for: .seconds(4))

            #if DEBUG
            if ProcessInfo.processInfo.environment["ANCHOR_SEARCH_REVIEW"] == "1" {
                let index = AppIndex.shared
                var lines = ["Indexed apps: \(index.apps.count)"]
                var failures = 0
                let cases = [
                    ("saf", "com.apple.Safari"),
                    ("safrai", "com.apple.Safari"),
                    ("ss", "com.apple.systempreferences"),
                    ("system preferences", "com.apple.systempreferences"),
                    ("monitor activity", "com.apple.ActivityMonitor"),
                    ("task manager", "com.apple.ActivityMonitor"),
                    ("disk utility", "com.apple.DiskUtility")
                ]
                for (query, identifier) in cases {
                    let results = index.search(query)
                    let passed = results.first?.app.bundleIdentifier == identifier
                    if !passed { failures += 1 }
                    lines.append("\(passed ? "PASS" : "FAIL") \(query): " + results.prefix(5).map { $0.app.name }.joined(separator: ", "))
                }
                let home = index.search("", limit: Int.max)
                if home.contains(where: { $0.app.isSearchOnly }) { failures += 1 }
                lines.append("Home excludes search-only utilities: \(!home.contains(where: { $0.app.isSearchOnly }))")
                let begin = Date()
                for _ in 0..<20 { for (query, _) in cases { _ = index.search(query) } }
                lines.append("Actual AppIndex mean query ms: \(Date().timeIntervalSince(begin) * 1000 / 140)")
                lines.append("Failures: \(failures)")
                try? lines.joined(separator: "\n").write(to: directory.appendingPathComponent("search-results.txt"), atomically: true, encoding: .utf8)
                NSApplication.shared.terminate(nil)
                return
            }
            #endif

            let highlight = SettingsHighlightCoordinator()
            let viewModel = AnchorViewModel()

            #if DEBUG
            if ProcessInfo.processInfo.environment["ANCHOR_AUDIT_REVIEW"] == "1" {
                let hardware = DashboardHardwareState()
                hardware.start()
                for section in DashboardSection.allCases {
                    for width in [CGFloat(1040), 620] {
                        await capture(DashboardView(hardware: hardware, section: section),
                            size: CGSize(width: width, height: 1000), scheme: .dark,
                            to: directory.appendingPathComponent("dashboard-\(section.rawValue)-\(Int(width)).png"))
                    }
                }
                hardware.stop()
                for tab in [SettingsTab.general, .appearance, .lockScreen, .calendar, .media, .devices] {
                    SettingsRouter.shared.request(FeatureSettingsDestination(tab.page))
                    await capture(SettingsWindowController.shared.makeSettingsView(), size: CGSize(width: 980, height: 760), scheme: .dark,
                        to: directory.appendingPathComponent("settings-\(tab.rawValue).png"))
                }
                await DashboardWindowController.shared.reviewResourceLifecycle(into: directory)
                NSApplication.shared.terminate(nil)
                return
            }
            if ProcessInfo.processInfo.environment["ANCHOR_CORNER_REVIEW"] == "1" {
                await AppSwitcherPanelManager.shared.reviewCornerNavigation(into: directory)
                let index = AppIndex.shared
                var launcherChecks: [String] = []
                func checkLauncher(_ name: String, _ passed: Bool) {
                    launcherChecks.append("\(passed ? "PASS" : "FAIL"): \(name)")
                }
                checkLauncher("explicit lock commands remain searchable", ["lock", "lock screen", "lock mac", "secure mac"].allSatisfy { query in
                    LauncherCommand.search(query).contains { $0.id == "toggle.lockScreen" }
                })
                checkLauncher("ambiguous queries cannot offer lock", ["s", "screen", "away", "secure", "clock"].allSatisfy { query in
                    !LauncherCommand.search(query).contains { $0.id == "toggle.lockScreen" }
                })
                checkLauncher("utility apps are indexed", index.apps.contains { $0.bundleIdentifier == "com.apple.FontBook" }
                    && index.apps.contains { $0.bundleIdentifier == "com.apple.DiskUtility" })
                checkLauncher("home results hide utilities", !index.search("", limit: Int.max).contains { $0.app.isSearchOnly })
                checkLauncher("all categories hide utilities", AppCategory.allCases.allSatisfy { category in
                    !index.apps(in: category).contains { $0.isSearchOnly }
                })
                for (query, identifier) in [("Font Book", "com.apple.FontBook"), ("Disk Utility", "com.apple.DiskUtility")] {
                    checkLauncher("\(query) remains searchable", index.search(query, limit: Int.max).contains { $0.app.bundleIdentifier == identifier })
                }
                for (query, identifier) in [("Font Book", "com.apple.FontBook"), ("Disk Utility", "com.apple.DiskUtility")] {
                    checkLauncher("explicit utility name ranks first for \(query)", index.search(query).first?.app.bundleIdentifier == identifier)
                }
                launcherChecks.append("Search-only tools: " + index.apps.filter(\.isSearchOnly).map(\.name).joined(separator: ", "))
                try? launcherChecks.joined(separator: "\n").write(to: directory.appendingPathComponent("launcher-results.txt"), atomically: true, encoding: .utf8)
                let originalArguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
                defer { UserDefaults.standard.setVolatileDomain(originalArguments, forName: UserDefaults.argumentDomain) }
                var arguments = originalArguments
                arguments["AnchorDashboardLayout"] = Data()
                UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
                if ProcessInfo.processInfo.environment["ANCHOR_TODO_TEST_DIRECTORY"] != nil {
                    _ = TodoManager.shared.add("Send the project update", priority: 3)
                    _ = TodoManager.shared.add("Review the next milestone", priority: 2)
                    _ = TodoManager.shared.add("Organize reference notes", priority: 1)
                    _ = TodoManager.shared.add("Plan tomorrow")
                }
                let hardware = DashboardHardwareState()
                await capture(DashboardView(hardware: hardware), size: CGSize(width: 1040, height: 900), scheme: .dark,
                              to: directory.appendingPathComponent("dashboard.png"))
                await capture(DashboardView(hardware: hardware), size: CGSize(width: 620, height: 800), scheme: .dark,
                              to: directory.appendingPathComponent("dashboard-narrow.png"))
                await capture(DashboardCustomizationView(section: .overview, savedLayout: .constant(Data()), shelfEnabled: true, onDone: {}),
                              size: CGSize(width: 340, height: 470), scheme: .dark,
                              to: directory.appendingPathComponent("dashboard-customize.png"))
                var layout = DashboardLayout()
                for card in DashboardCard.allCases { layout.setVisible(false, card: card, in: .overview) }
                arguments["AnchorDashboardLayout"] = layout.data
                UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
                await capture(DashboardView(hardware: hardware), size: CGSize(width: 620, height: 650), scheme: .dark,
                              to: directory.appendingPathComponent("dashboard-empty.png"))
                layout.setVisible(true, card: .tasks, in: .overview)
                layout.setVisible(true, card: .soundDisplay, in: .overview)
                arguments["AnchorDashboardLayout"] = layout.data
                UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
                await capture(DashboardView(hardware: hardware), size: CGSize(width: 1040, height: 800), scheme: .dark,
                              to: directory.appendingPathComponent("dashboard-custom-layout.png"))
                await capture(LauncherView(onLaunch: { _ in }, onDismiss: {}), size: CGSize(width: 1040, height: 800), scheme: .dark,
                              to: directory.appendingPathComponent("launcher-home.png"))
                NSApp.terminate(nil)
                return
            }
            if ProcessInfo.processInfo.environment["ANCHOR_WORKSPACE_REVIEW"] == "1" {
                await WorkspaceReviewHarness.run(into: directory)
                NSApp.terminate(nil)
                return
            }
            if ProcessInfo.processInfo.environment["ANCHOR_DESIGN_REVIEW"] == "1" {
                await captureDesignReview(into: directory, highlight: highlight, viewModel: viewModel)
                NSApp.terminate(nil)
                return
            }
            if ProcessInfo.processInfo.environment["ANCHOR_RESEARCH_REVIEW"] == "1" {
                await captureResearchReview(into: directory, highlight: highlight)
                NSApp.terminate(nil)
                return
            }
            if ProcessInfo.processInfo.environment["ANCHOR_PILL_REVIEW"] == "1" {
                await captureExternalPillReview(into: directory)
                NSApp.terminate(nil)
                return
            }
            if ProcessInfo.processInfo.environment["ANCHOR_TODO_TEST_DIRECTORY"] != nil {
                await captureTodoReview(into: directory, viewModel: viewModel, highlight: highlight)
                NSApp.terminate(nil)
                return
            }
            #endif

            // The lyrics tab renders an "off" placeholder unless the feature is
            // enabled, and the key defaults to false. Flip it for the render and
            // put it back before exiting — this runs against the real defaults
            // domain, and a snapshot run must not change the user's settings.
            let lyricsWereEnabled = Defaults[.enableLyrics]
            Defaults[.enableLyrics] = true

            for scheme in [ColorScheme.dark, ColorScheme.light] {
                let suffix = scheme == .dark ? "dark" : "light"

                await capture(
                    LauncherView(onLaunch: { _ in }, onDismiss: {}),
                    size: CGSize(width: 860, height: 560),
                    scheme: scheme,
                    to: directory.appendingPathComponent("launcher-grid-\(suffix).png"))

                // Settings panes are Forms; without .formStyle(AnchorFormStyle()) and a
                // window background they render as unstyled floating labels,
                // which is nothing like how they appear in the real window.
                await capture(
                    DictationSettings()
                        .formStyle(AnchorFormStyle())
                        .environmentObject(highlight),
                    size: CGSize(width: 720, height: 720),
                    scheme: scheme,
                    to: directory.appendingPathComponent("settings-dictation-\(suffix).png"))

                await capture(
                    LauncherSettings()
                        .formStyle(AnchorFormStyle())
                        .environmentObject(highlight),
                    size: CGSize(width: 720, height: 780),
                    scheme: scheme,
                    to: directory.appendingPathComponent("settings-launcher-\(suffix).png"))

                await capture(
                    ClaudeUsageSettings()
                        .formStyle(AnchorFormStyle())
                        .environmentObject(highlight),
                    size: CGSize(width: 720, height: 860),
                    scheme: scheme,
                    to: directory.appendingPathComponent("settings-claude-usage-\(suffix).png"))

                // The lyrics tab, seeded so it renders the real list rather
                // than its "nothing playing" state. MusicManager.shared is the
                // only source these views read, and this process exits without
                // ever starting playback.
                await capture(
                    seededLyricsTab(timed: true),
                    size: CGSize(width: 560, height: 260),
                    scheme: scheme,
                    to: directory.appendingPathComponent("notch-lyrics-\(suffix).png"))

                // The untimed variant: LRCLIB frequently has only a plain
                // version, and that path renders differently.
                await capture(
                    seededLyricsTab(timed: false),
                    size: CGSize(width: 560, height: 260),
                    scheme: scheme,
                    to: directory.appendingPathComponent("notch-lyrics-untimed-\(suffix).png"))

                // The lock screen's immersive player, with and without lyrics
                // — the layout differs, since artwork centres when there is no
                // lyric column to sit beside.
                await capture(
                    seededImmersivePlayer(withLyrics: true),
                    size: CGSize(width: 1280, height: 800),
                    scheme: scheme,
                    to: directory.appendingPathComponent("lockscreen-immersive-lyrics-\(suffix).png"))
                await capture(
                    seededImmersivePlayer(withLyrics: false),
                    size: CGSize(width: 1280, height: 800),
                    scheme: scheme,
                    to: directory.appendingPathComponent("lockscreen-immersive-plain-\(suffix).png"))

                // The stats tab, which samples for real — acquire() runs on
                // appear, so this render exercises the actual readings rather
                // than a fixture.
                await capture(
                    NotchStatsView().padding(12).background(Color.black),
                    size: CGSize(width: 420, height: 130),
                    scheme: scheme,
                    to: directory.appendingPathComponent("notch-stats-\(suffix).png"))

                // The app-switcher ring, populated from the processes actually
                // running while the sweep runs — `show()` takes the same
                // snapshot it takes in earnest, so this renders real icons and
                // real names rather than a fixture that could drift.
                // The per-app audio list only renders when the feature is on,
                // and it is the pane most worth seeing.
                Defaults[.enablePerAppAudio] = true
                Defaults[.appSwitcherRingDiameter] = 420
                AppSwitcherManager.shared.show()
                await capture(
                    AppSwitcherView(diameter: 420).background(Color.black.opacity(0.35)),
                    size: CGSize(width: 460, height: 460),
                    scheme: scheme,
                    to: directory.appendingPathComponent("app-switcher-\(suffix).png"))

                // The vinyl widget, at its Regular size. The record is drawn
                // in CALayers, so this render proves the layer tree lays out —
                // the spin itself is a render-server animation and cannot show
                // in a still.
                await capture(
                    VinylWidgetView(),
                    size: VinylWidgetSize.regular.size,
                    scheme: scheme,
                    to: directory.appendingPathComponent("vinyl-widget-\(suffix).png"))

                // Installs the menu bar divider for real before the Menu Bar
                // pane is rendered, so that pane reports its true state
                // ("Collapsed") rather than "Not installed". Status items do
                // not appear in a CGWindowList query, so this render is the
                // only headless evidence that the divider was actually created.
                MenuBarShrinkManager.shared.start()

                // Every remaining settings pane. These were one 7,784-line file
                // until they were split out, and nothing else exercises them
                // without opening the window and clicking each tab.
                for pane in settingsPanes(highlight: highlight, viewModel: viewModel) {
                    await capture(
                        pane.view,
                        size: pane.size,
                        scheme: scheme,
                        to: directory.appendingPathComponent("settings-\(pane.name)-\(suffix).png"))
                }
            }

            // Restored explicitly rather than with `defer`: exit() terminates
            // the process without unwinding, so a deferred block never runs.
            Defaults[.enableLyrics] = lyricsWereEnabled

            NSLog("UISnapshotHarness: wrote snapshots to \(directory.path)")
            exit(0)
        }
    }

    /// Every pane reachable from the settings sidebar.
    ///
    /// One tall canvas for all of them rather than a hand-tuned size each: the
    /// point is to catch a pane that renders empty or crashes, and whitespace at
    /// the bottom of a short pane costs nothing. A pane that outgrows this will
    /// be visibly cut off, which is itself the signal to raise it.
    ///
    /// 1200 -> 1800 -> 2400 -> 3200, each time because General grew. At 2400 its
    /// last section ("Notch behavior") rendered as a header with nothing under
    /// it, hard against the bottom edge — so the external-pill toggle that lives
    /// there was outside every snapshot the sweep took. A cut-off pane looks
    /// like a rendered one unless you check the bottom band, which is the whole
    /// reason this note keeps getting a new number.
    @MainActor
    private static func settingsPanes(
        highlight: SettingsHighlightCoordinator,
        viewModel: AnchorViewModel
    ) -> [(name: String, size: CGSize, view: AnyView)] {
        let size = CGSize(width: 720, height: 3200)

        func pane<V: View>(_ name: String, _ view: V) -> (String, CGSize, AnyView) {
            (name, size, AnyView(
                view
                    .formStyle(AnchorFormStyle())
                    .environmentObject(highlight)
                    .environmentObject(viewModel)))
        }

        // The width a pane actually gets in the app: the Settings window is 700
        // and the sidebar takes ~210 (SettingsView uses ideal: 210).
        //
        // Rendering the sweep at 720 is fine for reading a pane's content, and
        // useless for catching horizontal overflow — a row 160pt too wide looks
        // perfect at 720 and, in the real window, clips its own last item AND
        // pushes the NavigationSplitView so the sidebar is cut off. That is
        // exactly how a five-card row at a fixed 110pt each shipped unnoticed.
        //
        // Panes with fixed-width horizontal content get a second render here at
        // the real width, where overflow is visible.
        let realWidth = CGSize(width: 490, height: 3200)
        func narrowPane<V: View>(_ name: String, _ view: V) -> (String, CGSize, AnyView) {
            (name, realWidth, AnyView(
                view
                    .formStyle(AnchorFormStyle())
                    .environmentObject(highlight)
                    .environmentObject(viewModel)))
        }

        return [
            pane("features", UtilityLibraryView()),
            pane("general", GeneralSettings()),
            pane("charge", Charge()),
            pane("downloads", Downloads()),
            // HUD() is a sub-view of the Controls tab, not the tab itself.
            // SettingsView renders HUDAndOSDSettingsView for .hudAndOSD, and
            // that is the one carrying the HUD-style card row — so the sweep
            // covered everything on that tab EXCEPT the part that overflowed.
            // Both are rendered now.
            pane("hud", HUD()),
            pane("controls", HUDAndOSDSettingsView()),
            narrowPane("controls-realwidth", HUDAndOSDSettingsView()),
            pane("media", Media()),
            pane("calendar", CalendarSettings()),
            // startingUpdater: false, matching AnchorApp. Sparkle must
            // never run here — every channel in UpdateChannel points at upstream
            // Atoll's appcast, and a live updater replaced Anchor with upstream
            // once already.
            pane("about", About(updaterController: SPUStandardUpdaterController(
                startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil))),
            pane("live-activities", LiveActivitiesSettings()),
            pane("appearance", Appearance()),
            pane("lock-screen", LockScreenSettings()),
            pane("shortcuts", Shortcuts()),
            pane("timer", TimerSettings()),
            pane("clipboard", ClipboardSettings()),
            pane("custom-osd", CustomOSDSettings()),
            pane("notes", NotesSettingsView()),
            pane("todo", TodoSettings()),
            pane("cleanup", SettingsCleanup()),
            pane("gemini", AIAssistantSettings()),
            pane("terminal", TerminalSettings()),
            pane("git-commit", GitCommitSettings()),
            pane("menu-bar", MenuBarSettings()),
            pane("vinyl", VinylSettings()),
            pane("connections", SettingsIntegrations()),
            pane("launcher", LauncherSettings()),
            pane("dictation", DictationSettings()),
            pane("claude-usage", ClaudeUsageSettings()),
        ]
    }

    /// The lyrics tab with fixture lyrics in place.
    ///
    /// Positioned mid-song so the render shows what actually matters: the
    /// current line highlighted, the neighbours fading with distance, and lines
    /// both above and below it.
    @MainActor
    private static func seededLyricsTab(timed: Bool) -> AnyView {
        let manager = MusicManager.shared

        guard timed else {
            // Untimed lyrics: every stamp 0, which is what
            // `MusicManager.untimedLines(from:)` produces from a plain blob.
            manager.syncedLyrics = MusicManager.untimedLines(from: """
                Emiliana, it's been so long since you texted me
                I finally took a break and now I feel like I'm on ecstasy
                You say what my work means to me will one day be the death of me
                But I keep going anyway
                """)
            manager.currentLyricIndex = -1
            manager.currentLyrics = ""
            return AnyView(NotchLyricsView().padding(12).background(Color.black))
        }

        // Setting `currentLyricIndex` directly does not hold: MusicManager runs
        // a 300 ms sync task that recomputes it from the playback position, and
        // with nothing playing every fixture timestamp is already in the past,
        // so it settles on the final line and the render shows no lines below
        // the highlight. Instead the later timestamps are pushed past any
        // position that task can produce, which pins the current line at index 2
        // no matter when the capture lands.
        let farFuture: TimeInterval = 86_400
        manager.syncedLyrics = [
            LyricLine(timestamp: 0, text: "Is this the real life?"),
            LyricLine(timestamp: 4, text: "Is this just fantasy?"),
            LyricLine(timestamp: 8, text: "Caught in a landslide"),
            LyricLine(timestamp: farFuture, text: "No escape from reality"),
            LyricLine(timestamp: farFuture + 4, text: "Open your eyes"),
            LyricLine(timestamp: farFuture + 8, text: "Look up to the skies and see"),
        ]
        manager.currentLyricIndex = 2
        manager.currentLyrics = manager.syncedLyrics[2].text
        return AnyView(NotchLyricsView().padding(12).background(Color.black))
    }

    @MainActor
    private static func seededImmersivePlayer(withLyrics: Bool) -> AnyView {
        let manager = MusicManager.shared
        manager.songTitle = "Bohemian Rhapsody"
        manager.artistName = "Queen"
        manager.isPlaying = true
        if withLyrics {
            _ = seededLyricsTab(timed: true)
        } else {
            manager.syncedLyrics = []
        }
        return AnyView(LockScreenImmersivePlayer())
    }

    #if DEBUG
    @MainActor
    private static func captureExternalPillReview(into directory: URL) async {
        guard let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top == 0 }) else {
            NSLog("Pill review requires an unnotched display")
            return
        }
        let original = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        var arguments = original
        arguments["firstLaunch"] = false
        arguments["alwaysShowOnExternalDisplays"] = true
        arguments["hideNonNotchUntilHover"] = true // Deliberately conflicting legacy preference.
        arguments["externalDisplayStyle"] = ExternalDisplayStyle.bridge.serialize(.notch)
        arguments["nonNotchHeightMode"] = WindowHeightMode.bridge.serialize(.custom)
        arguments["nonNotchHeight"] = 0
        arguments["enableDoNotDisturbDetection"] = true
        arguments["showDoNotDisturbIndicator"] = true
        UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        defer { UserDefaults.standard.setVolatileDomain(original, forName: UserDefaults.argumentDomain) }
        let transitions = AppDelegate().verifyExternalPillWindowTransitions()
        try? transitions.write(to: directory.appendingPathComponent("window-transitions.txt"), atomically: true, encoding: .utf8)
        MusicManager.shared.isPlaying = false
        MusicManager.shared.isPlayerIdle = true
        let model = AnchorViewModel(screen: screen.localizedName)
        assert(model.closedNotchSize.height >= 32)
        assert(shouldUseDynamicIslandMode(for: screen.localizedName))
        for (name, face, focus) in [("idle-face", true, false), ("idle-plain", false, false), ("focus", false, true), ("focus-off", false, false)] {
            arguments["showNotHumanFace"] = face
            UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
            DoNotDisturbManager.shared.isDoNotDisturbActive = focus
            DoNotDisturbManager.shared.currentFocusModeName = focus ? "Focus" : ""
            await capture(ContentView().environmentObject(model).background(Color.gray),
                          size: CGSize(width: 600, height: 180), scheme: .dark,
                          to: directory.appendingPathComponent("external-pill-\(name).png"))
        }
    }

    /// Focused fixture renders use a separate to-do directory and launch-argument
    /// preference overrides, so visual verification cannot edit the real list.
    @MainActor
    private static func captureTodoReview(into directory: URL, viewModel: AnchorViewModel,
                                          highlight: SettingsHighlightCoordinator) async {
        let originalArguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        var arguments = originalArguments
        arguments["enableTodoFeature"] = true
        arguments["enableMenuBarShrink"] = true
        arguments["menuBarAlwaysHiddenSection"] = true
        arguments["todoShowCompleted"] = true
        arguments["todoSortOrder"] = TodoSortOrder.bridge.serialize(.priority)
        arguments["todoSecondarySortOrder"] = TodoSecondarySortOrder.bridge.serialize(.dueDate)
        arguments["todoSortInverted"] = false
        arguments["todoSecondarySortInverted"] = true
        UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        defer { UserDefaults.standard.setVolatileDomain(originalArguments, forName: UserDefaults.argumentDomain) }
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date())!
        try? TodoManager.shared.applySyncedItems([
            TodoItem(title: "Book the dentist", dueDate: tomorrow, priority: 3),
            TodoItem(title: "Plan the weekend", priority: 2),
            TodoItem(title: "A finished task", isDone: true, completedAt: Date())
        ])
        await capture(NotchTodoView().environmentObject(viewModel).background(Color.black),
                      size: CGSize(width: 480, height: 300), scheme: .dark,
                      to: directory.appendingPathComponent("todo-list.png"))
        await capture(TodoCalendarPopover(dueDate: .constant(tomorrow), itemTitle: "Book the dentist", onDismiss: {})
                        .background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, .dark),
                      size: CGSize(width: 294, height: 390), scheme: .dark,
                      to: directory.appendingPathComponent("todo-calendar.png"))
        await capture(TodoSettings().formStyle(AnchorFormStyle()).environmentObject(highlight),
                      size: CGSize(width: 490, height: 2000), scheme: .dark,
                      to: directory.appendingPathComponent("todo-settings.png"))
        await capture(MenuBarSettings().formStyle(AnchorFormStyle()).environmentObject(highlight),
                      size: CGSize(width: 490, height: 1300), scheme: .dark,
                      to: directory.appendingPathComponent("menu-bar-settings.png"))
        for size in [CGSize(width: 1440, height: 900), CGSize(width: 860, height: 560)] {
            await capture(LauncherView(onLaunch: { _ in }, onDismiss: {}), size: size, scheme: .dark,
                          to: directory.appendingPathComponent("launcher-\(Int(size.width)).png"))
        }
    }
    #endif

    @MainActor
    private static func captureResearchReview(into directory: URL, highlight: SettingsHighlightCoordinator) async {
        let hardware = DashboardHardwareState()
        hardware.start()
        let priorSize = Defaults[.circularHUDSize]
        let priorStroke = Defaults[.circularHUDStrokeWidth]
        let priorPercentage = Defaults[.circularHUDShowValue]
        let timerWasEnabled = Defaults[.enableTimerFeature]
        Defaults[.enableTimerFeature] = true
        let oldStyles = (Defaults[.enableSystemHUD], Defaults[.enableCustomOSD], Defaults[.enableVerticalHUD], Defaults[.enableCircularHUD])
        Defaults[.enableSystemHUD] = false; Defaults[.enableCustomOSD] = false
        Defaults[.enableVerticalHUD] = false; Defaults[.enableCircularHUD] = true
        defer {
            hardware.stop()
            Defaults[.circularHUDSize] = priorSize
            Defaults[.circularHUDStrokeWidth] = priorStroke
            Defaults[.circularHUDShowValue] = priorPercentage
            Defaults[.enableTimerFeature] = timerWasEnabled
            Defaults[.enableSystemHUD] = oldStyles.0; Defaults[.enableCustomOSD] = oldStyles.1
            Defaults[.enableVerticalHUD] = oldStyles.2; Defaults[.enableCircularHUD] = oldStyles.3
        }
        for scheme in [ColorScheme.dark, .light] {
            let suffix = scheme == .dark ? "dark" : "light"
            await capture(DashboardView(hardware: hardware), size: CGSize(width: 940, height: 780), scheme: scheme,
                to: directory.appendingPathComponent("dashboard-\(suffix).png"))
            await capture(HUDAndOSDSettingsView().environmentObject(highlight), size: CGSize(width: 520, height: 760), scheme: scheme,
                to: directory.appendingPathComponent("controls-settings-\(suffix).png"))
            await capture(DashboardView(hardware: hardware), size: CGSize(width: 620, height: 720), scheme: scheme,
                to: directory.appendingPathComponent("dashboard-narrow-\(suffix).png"))
            await capture(FocusSessionView(), size: CGSize(width: 420, height: 150), scheme: scheme,
                to: directory.appendingPathComponent("focus-ready-\(suffix).png"))
            let lockAnimator = LockScreenPanelAnimator()
            lockAnimator.isPresented = true
            lockAnimator.contentSize = LockScreenMusicPanel.collapsedSize
            await capture(LockScreenMusicPanel(animator: lockAnimator), size: LockScreenMusicPanel.collapsedSize, scheme: scheme,
                to: directory.appendingPathComponent("lock-player-\(suffix).png"))
            await capture(ClipboardPanelView(onClose: {}), size: CGSize(width: 340, height: 420), scheme: scheme,
                to: directory.appendingPathComponent("clipboard-\(suffix).png"))
        }
        Defaults[.circularHUDShowValue] = true
        for diameter in [CGFloat(40), 65, 90, 200] {
            Defaults[.circularHUDSize] = diameter
            Defaults[.circularHUDStrokeWidth] = min(4, diameter * 0.12)
            let layout = CircularHUDLayout(diameter: diameter)
            for value in [CGFloat(0), 0.06, 0.65, 1] {
                for type in [SneakContentType.volume, .brightness] {
                    let name = type == .volume ? "volume" : "brightness"
                    await capture(CircularHUDView(type: .constant(type), value: .constant(value), icon: .constant(""), isPreview: true),
                        size: CGSize(width: layout.canvasSize, height: layout.canvasSize), scheme: .dark,
                        to: directory.appendingPathComponent("circular-\(name)-\(Int(diameter))-\(Int(value * 100)).png"))
                }
            }
        }
    }

    #if DEBUG
    @MainActor
    private static func captureDesignReview(into directory: URL, highlight: SettingsHighlightCoordinator,
                                            viewModel: AnchorViewModel) async {
        let hardware = DashboardHardwareState()
        hardware.start()
        defer { hardware.stop() }
        await capture(DashboardView(hardware: hardware), size: CGSize(width: 1040, height: 900), scheme: .dark,
                      to: directory.appendingPathComponent("dashboard.png"))
        await capture(DashboardView(hardware: hardware), size: CGSize(width: 620, height: 800), scheme: .dark,
                      to: directory.appendingPathComponent("dashboard-narrow.png"))
        await capture(SettingsWindowController.shared.makeSettingsView(), size: CGSize(width: 980, height: 760), scheme: .dark,
                      to: directory.appendingPathComponent("settings-window.png"))
        for pane in settingsPanes(highlight: highlight, viewModel: viewModel) {
            await capture(pane.view.formStyle(AnchorFormStyle()).anchorTheme().background(AnchorCanvas()),
                          size: CGSize(width: 700, height: 950), scheme: .dark,
                          to: directory.appendingPathComponent("settings-\(pane.name).png"))
        }
        await capture(LauncherView(onLaunch: { _ in }, onDismiss: {}), size: CGSize(width: 1200, height: 850), scheme: .dark,
                      to: directory.appendingPathComponent("launcher.png"))
        await capture(ClipboardPanelView(onClose: {}), size: CGSize(width: 380, height: 480), scheme: .dark,
                      to: directory.appendingPathComponent("clipboard.png"))
        await capture(CircularHUDView(type: .constant(.volume), value: .constant(0.65), icon: .constant(""), isPreview: true),
                      size: CGSize(width: 240, height: 240), scheme: .dark,
                      to: directory.appendingPathComponent("hud.png"))
        await capture(OnboardingView(onFinish: {}, onOpenSettings: {}), size: CGSize(width: 800, height: 620), scheme: .dark,
                      to: directory.appendingPathComponent("onboarding.png"))
        MusicManager.shared.songTitle = "Evening session"
        MusicManager.shared.artistName = "Anchor"
        MusicManager.shared.songDuration = 240
        MusicManager.shared.elapsedTime = 75
        MusicManager.shared.isPlaying = true
        let animator = LockScreenPanelAnimator()
        animator.isPresented = true
        animator.contentSize = LockScreenMusicPanel.collapsedSize
        await capture(LockScreenMusicPanel(animator: animator), size: LockScreenMusicPanel.collapsedSize, scheme: .dark,
                      to: directory.appendingPathComponent("lock-player.png"))
        await capture(FocusSessionView().padding(24).anchorTheme().background(AnchorCanvas()), size: CGSize(width: 450, height: 240), scheme: .dark,
                      to: directory.appendingPathComponent("focus.png"))
        await capture(ContentView().environmentObject(viewModel), size: CGSize(width: 650, height: 340), scheme: .dark,
                      to: directory.appendingPathComponent("notch.png"))

    }
    #endif

    @MainActor
    static func capture<V: View>(
        _ view: V, size: CGSize, scheme: ColorScheme, to url: URL
    ) async {
        let hosting = NSHostingView(rootView: AnyView(view))
        hosting.frame = NSRect(origin: .zero, size: size)

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false)
        window.contentView = hosting
        window.backgroundColor = .clear
        window.isOpaque = false
        // Appearance has to be set on the window — .environment(\.colorScheme)
        // alone does not reach AppKit-backed controls inside NSHostingView.
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        // Must be ordered in for AppKit to build a backing store, but keep it
        // off the visible desktop so this does not flash over the user's screen.
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderFrontRegardless()

        hosting.layoutSubtreeIfNeeded()
        // Async content — icons, index results — needs a beat to arrive.
        try? await Task.sleep(for: .milliseconds(1200))
        hosting.layoutSubtreeIfNeeded()

        defer { window.orderOut(nil) }

        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
            NSLog("UISnapshotHarness: no bitmap rep for \(url.lastPathComponent)")
            return
        }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)

        guard let png = rep.representation(using: .png, properties: [:]) else {
            NSLog("UISnapshotHarness: PNG encode failed for \(url.lastPathComponent)")
            return
        }
        try? png.write(to: url)
    }
}
