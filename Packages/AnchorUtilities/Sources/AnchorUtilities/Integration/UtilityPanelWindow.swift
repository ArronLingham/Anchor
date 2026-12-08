import AppKit

/// The Control Centre is a floating control surface. Anchor's notch lives above
/// ordinary windows, including the transparent space around its visible pill.
/// Keep this panel above that surface so its title bar always receives clicks.
final class UtilityPanelWindow: NSPanel {
    private static let preferredSize = CGSize(width: 332, height: 420)

    init(contentViewController controller: NSViewController) {
        super.init(contentRect: NSRect(origin: .zero, size: Self.preferredSize),
                   styleMask: [.titled, .closable, .miniaturizable],
                   backing: .buffered, defer: false)
        title = "Anchor · Control Centre"
        isReleasedWhenClosed = false
        isRestorable = false
        isFloatingPanel = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 4)
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        contentViewController = controller
    }

    func setAnchored(_ anchored: Bool) {
        titleVisibility = anchored ? .hidden : .visible
        titlebarAppearsTransparent = anchored
        if anchored { styleMask.insert(.fullSizeContentView) }
        else { styleMask.remove(.fullSizeContentView) }
        for control: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
            standardWindowButton(control)?.isHidden = anchored
        }
        isMovable = !anchored
    }

    /// Use the panel's current display, including its title bar and a margin.
    /// A panel moved from a tall display must scroll instead of falling below
    /// the smaller display when a larger section becomes visible.
    static func visibleFrame(on screen: NSScreen) -> NSRect {
        screen.visibleFrame.insetBy(dx: 16, dy: 16)
    }

    /// One viewport per display avoids a measurement loop between AppKit and
    /// the changing SwiftUI detail. Long sections scroll within this viewport.
    func sizeToFit(on screen: NSScreen) {
        let available = contentRect(forFrameRect: Self.visibleFrame(on: screen)).size
        let target = CGSize(width: min(Self.preferredSize.width, available.width),
                            height: min(Self.preferredSize.height, available.height))
        let current = contentRect(forFrameRect: frame).size
        if current != target { setContentSize(target) }
    }

    func constrainToScreen(_ screen: NSScreen) {
        let available = Self.visibleFrame(on: screen)
        var constrained = frame
        constrained.size.width = min(constrained.width, available.width)
        constrained.size.height = min(constrained.height, available.height)
        constrained.origin.x = min(max(constrained.minX, available.minX), available.maxX - constrained.width)
        constrained.origin.y = min(max(constrained.minY, available.minY), available.maxY - constrained.height)
        if constrained != frame { setFrame(constrained, display: true) }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        // Text composition and child dialogs handle Escape before the window.
        guard attachedSheet == nil, NSApp.modalWindow == nil,
              !PanelInteractionState.shared.preventsPopoverDismissal else { return }
        performClose(sender)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown,
           event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "w",
           attachedSheet == nil, NSApp.modalWindow == nil,
           !PanelInteractionState.shared.preventsPopoverDismissal {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
