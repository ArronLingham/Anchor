import SwiftUI
import XCTest
@testable import AnchorUtilities

final class SettingsIntegrationTests: XCTestCase {
    func testCommandBarAndSidebarResolveThroughOneSettingsRouter() throws {
        let workspace = UtilityWorkspace.shared
        let router = SettingsRouter.shared
        let previousOpen = workspace.onOpenSettings
        let previousDestination = router.destination
        let defaults = UtilityPreferences.standard
        let colorKey = AppFeature.colorPicker.availabilityKey
        let previousAvailability = defaults.object(forKey: colorKey)
        defer {
            workspace.onOpenSettings = previousOpen
            router.request(previousDestination, replacingVisit: true)
            if let previousAvailability {
                defaults.set(previousAvailability, forKey: colorKey)
            } else {
                defaults.removeObject(forKey: colorKey)
            }
        }
        defaults.set(true, forKey: colorKey)
        var presentations: [FeatureSettingsDestination] = []
        workspace.onOpenSettings = { presentations.append(router.destination) }

        router.request(FeatureSettingsDestination(.general))
        let action = try XCTUnwrap(CommandBarCatalog.settingsEntries(L10n.shared.s, language: L10n.shared.language)
            .first { $0.id == "settings.feature.colorPicker" })
        action.run(nil)
        XCTAssertEqual(presentations, [AppFeature.colorPicker.settingsDestination])

        let sidebar = SettingsDirectory.sidebarItems(L10n.shared.s, language: L10n.shared.language,
                                                    isAvailable: { $0 == .colorPicker || $0 == .spacesOrder })
        XCTAssertEqual(SettingsSidebarSupport.selection(for: router.destination, in: sidebar),
                       .feature(.colorPicker))
        let utilities = HostSettingsPane.Category.utilities.rawValue
        let collapsedBefore = router.collapsedSections
        if collapsedBefore.contains(utilities) { router.toggleSection(utilities) }
        router.toggleSection(utilities)
        defer {
            if !collapsedBefore.contains(utilities) { router.toggleSection(utilities) }
        }
        let general = try XCTUnwrap(sidebar.first { $0.id == .page(.general) })
        router.request(general.destination)
        let spaces = try XCTUnwrap(sidebar.first { $0.id == .feature(.spacesOrder) })
        router.request(spaces.destination, sidebarFeature: .spacesOrder)
        XCTAssertEqual(router.destination, AppFeature.spacesOrder.settingsDestination)
        XCTAssertEqual(SettingsSidebarSupport.selection(for: router.destination, in: sidebar),
                       .feature(.spacesOrder))
        XCTAssertEqual(presentations.count, 1, "Sidebar selections only change the destination")
        XCTAssertEqual(router.collapsedSections, collapsedBefore.union([utilities]))

        router.goBack()
        XCTAssertEqual(router.destination, general.destination)
        router.goBack()
        XCTAssertEqual(router.destination, AppFeature.colorPicker.settingsDestination)
        XCTAssertTrue(router.collapsedSections.contains(utilities), "History preserves the selected tool's collapsed category")
        router.goForward()
        XCTAssertEqual(router.destination, general.destination)
    }

    func testHostPanesShareSidebarSearchAndVisibility() throws {
        let router = SettingsRouter.shared
        let previous = router.hostPanes
        defer { router.registerHostPanes(previous) }
        let page = SettingsPage.host("workspaceModes")
        let hiddenPage = SettingsPage.host("hidden")
        router.registerHostPanes([
            HostSettingsPane(page: .general, category: .essentials, title: "General", icon: "gear") { _, _ in
                AnyView(EmptyView())
            },
            HostSettingsPane(page: page, category: .windowsDock, title: "Workspace Modes", icon: "rectangle.3.group",
                             searchEntries: { [.init(title: "Add mode", keywords: ["layout"], highlightID: "mode-add")] }) { _, _ in
                AnyView(EmptyView())
            },
            HostSettingsPane(page: hiddenPage, category: .files, title: "Hidden", icon: "eye.slash",
                             isVisible: { false }) { _, _ in AnyView(EmptyView()) },
        ])
        let strings = L10n.shared.s
        let language = L10n.shared.language
        let sections = SettingsDirectory.sidebarSections(strings, language: language, isAvailable: { _ in false })
        XCTAssertEqual(sections.flatMap(\.items).filter { $0.id == .page(.general) }.count, 1)
        XCTAssertTrue(sections.flatMap(\.items).contains { $0.id == .page(.utilityPreferences) })
        XCTAssertTrue(sections.first { $0.id == HostSettingsPane.Category.windowsDock.rawValue }?
            .items.contains { $0.id == .page(page) } ?? false)
        XCTAssertFalse(sections.flatMap(\.items).contains { $0.id == .page(hiddenPage) })

        let items = SettingsDirectory.searchItems(strings, language: language)
        let groups = SettingsSearchSupport.groupedMatchingItems(query: "Add mode", items: items,
                                                               isAvailable: { _ in false })
        let result = try XCTUnwrap(groups.first { $0.id == page }?.suggestions.first)
        XCTAssertEqual(SettingsSearchSupport.route(for: result).destination,
                       FeatureSettingsDestination(page, highlightID: "mode-add"))
    }

    func testImportedRendererCannotStartAnotherIsland() {
        let name = "AnchorSettingsTest-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: AppFeature.notch.availabilityKey)
        defaults.set(true, forKey: DefaultsKey.notchEnabled)
        XCTAssertFalse(NotchSupport.isEnabled(in: defaults))
        XCTAssertFalse(UtilityWorkspace.shared.features.contains { $0.id.hasPrefix("notch") })
    }

    func testLoginStartupPolicyRespectsUserChoiceAndApproval() {
        XCTAssertEqual(LaunchAtLoginSupport.startupAction(wanted: true, registration: .off, locationIsUnstable: false), .register)
        XCTAssertEqual(LaunchAtLoginSupport.startupAction(wanted: false, registration: .off, locationIsUnstable: false), .none)
        XCTAssertEqual(LaunchAtLoginSupport.startupAction(wanted: true, registration: .needsApproval, locationIsUnstable: false), .none)
        XCTAssertEqual(LaunchAtLoginSupport.startupAction(wanted: false, registration: .enabled, locationIsUnstable: false), .adoptEnabled)
        XCTAssertEqual(LaunchAtLoginSupport.startupAction(wanted: true, registration: .off, locationIsUnstable: true), .none)
    }
}
