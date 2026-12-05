// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// A host-owned detail pane in the shared Settings directory.
public struct HostSettingsPane {
    // Stable identifiers from the consolidated sidebar.
    public enum Category: Int {
        case essentials = 0, windowsDock = 1, files = 2, appManagement = 3
        case utilities = 4, app = 5, sound = 6, energyDisplay = 7, mouseKeyboard = 8
    }

    public struct SearchEntry {
        let title: String
        let keywords: [String]
        let highlightID: String?

        public init(title: String, keywords: [String], highlightID: String?) {
            self.title = title
            self.keywords = keywords
            self.highlightID = highlightID
        }
    }

    let page: SettingsPage
    let category: Category
    let title: String
    let icon: String
    let searchEntries: () -> [SearchEntry]
    let isVisible: () -> Bool
    let content: @MainActor (String?, UUID) -> AnyView

    public init(page: SettingsPage, category: Category, title: String, icon: String,
                searchEntries: @escaping () -> [SearchEntry] = { [] }, isVisible: @escaping () -> Bool = { true },
                content: @escaping @MainActor (String?, UUID) -> AnyView) {
        self.page = page
        self.category = category
        self.title = title
        self.icon = icon
        self.searchEntries = searchEntries
        self.isVisible = isVisible
        self.content = content
    }
}
