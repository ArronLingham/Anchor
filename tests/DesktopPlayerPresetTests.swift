import CoreGraphics
import Foundation

@main
enum DesktopPlayerPresetTests {
    static func main() {
        for preset in [DesktopPlayerPreset.small, .medium, .large] {
            guard let size = preset.windowSize else { preconditionFailure("Missing window size") }
            precondition(preset.matches(size))
            precondition(DesktopPlayerPreset.responsiveSize(for: size) == preset)
        }
        precondition(DesktopPlayerPreset.fullScreen.windowSize == nil)
        precondition(!DesktopPlayerPreset.medium.matches(CGSize(width: 500, height: 224)))
        precondition(DesktopPlayerPreset.responsiveSize(for: CGSize(width: 900, height: 130)) == .small)
        precondition(DesktopPlayerPreset.responsiveSize(for: CGSize(width: 280, height: 245)) == .medium)
        precondition(DesktopPlayerPreset.responsiveSize(for: CGSize(width: 280, height: 600)) == .large)
        let bounds = CGRect(x: -1920, y: -100, width: 1920, height: 1040)
        let moved = DesktopPlayerPreset.fit(CGRect(x: 100, y: 900, width: 680, height: 530), inside: bounds)
        precondition(moved.size == CGSize(width: 680, height: 530) && bounds.contains(moved))
        let disconnected = DesktopPlayerPreset.fit(CGRect(x: -640, y: -800, width: 5000, height: 0), inside: bounds)
        precondition(disconnected.width == bounds.width && disconnected.height == DesktopPlayerPreset.minimumSize.height)
        precondition(bounds.contains(disconnected))
        print("Desktop player presets, responsive breakpoints, and display bounds passed")
    }
}
