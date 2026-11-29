import Foundation

/// Retains side-button presses that Anchor swallowed so their matching
/// releases remain Anchor's even if the feature is disabled mid-click.
struct PointerButtonPresses {
    private var buttons = Set<Int64>()

    var isEmpty: Bool { buttons.isEmpty }

    func contains(_ button: Int64) -> Bool { buttons.contains(button) }
    mutating func capture(_ button: Int64) { buttons.insert(button) }
    mutating func release(_ button: Int64) -> Bool { buttons.remove(button) != nil }

    mutating func discardReleased(isHeld: (Int64) -> Bool) {
        buttons = Set(buttons.filter(isHeld))
    }
}
