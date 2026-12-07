// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation

enum DesktopPlayerPreset: String, CaseIterable {
    case small, medium, large, fullScreen

    static let minimumSize = CGSize(width: 240, height: 128)

    static let defaultWindowSize = CGSize(width: 480, height: 224)

    var windowSize: CGSize? {
        switch self {
        case .small: return CGSize(width: 270, height: 144)
        case .medium: return Self.defaultWindowSize
        case .large: return CGSize(width: 680, height: 530)
        case .fullScreen: return nil
        }
    }

    var label: String {
        switch self {
        case .small: return String(localized: "Small")
        case .medium: return String(localized: "Medium")
        case .large: return String(localized: "Large")
        case .fullScreen: return String(localized: "Full Screen")
        }
    }

    func matches(_ size: CGSize) -> Bool {
        guard let windowSize else { return false }
        return abs(size.width - windowSize.width) < 2 && abs(size.height - windowSize.height) < 2
    }

    static func responsiveSize(for content: CGSize) -> Self {
        let canShowLyrics = (content.width >= 450 && content.height >= 365)
            || (content.width >= 260 && content.height >= 520)
        if canShowLyrics { return .large }
        let canShowControls = (content.width >= 330 && content.height >= 145)
            || (content.width >= 260 && content.height >= 230)
        if canShowControls { return .medium }
        return .small
    }

    static func fit(_ frame: CGRect, inside bounds: CGRect) -> CGRect {
        let width = min(bounds.width, max(minimumSize.width, frame.width))
        let height = min(bounds.height, max(minimumSize.height, frame.height))
        return CGRect(x: min(max(frame.minX, bounds.minX), bounds.maxX - width),
                      y: min(max(frame.minY, bounds.minY), bounds.maxY - height),
                      width: width, height: height)
    }
}
