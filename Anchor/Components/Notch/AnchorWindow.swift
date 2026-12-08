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

import Cocoa

class AnchorWindow: NSPanel {
    private weak var interactionSurface: NotchInteractionSurface?
    private var mouseCapture = NotchMouseCapture()
    private var onHover: ((Bool) -> Void)?
    private var proposedPresence = false
    private var reportedPresence = false
    private var presenceUpdatePending = false
    private var managesOwnSize = false

    override init(
        contentRect: NSRect,
        styleMask: NSWindow.StyleMask,
        backing: NSWindow.BackingStoreType,
        defer flag: Bool
    ) {
        super.init(
            contentRect: contentRect,
            styleMask: styleMask,
            backing: backing,
            defer: flag
        )
        
        isFloatingPanel = true
        hidesOnDeactivate = false
        isOpaque = false
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        backgroundColor = .clear
        isMovable = false
        
        collectionBehavior = [
            .fullScreenAuxiliary,
            .canJoinAllSpaces,
            .ignoresCycle,
            .stationary,
        ]
        
        isReleasedWhenClosed = false
        level = .mainMenu + 3
        hasShadow = false
        // Start click-through, including before SwiftUI's first layout. The
        // painted surface opts in; clear animation space never does.
        ignoresMouseEvents = true
        acceptsMouseMovedEvents = true

        ScreenCaptureVisibilityManager.shared.register(self, scope: .entireInterface)
    }
    
    override var canBecomeKey: Bool {
        true
    }
    
    override var canBecomeMain: Bool {
        true
    }

    func setInteractionSurface(_ surface: NotchInteractionSurface) {
        interactionSurface = surface
        updateInteractionSurface(surface)
    }

    func updateInteractionSurface(_ surface: NotchInteractionSurface) {
        guard interactionSurface === surface else { return }
        onHover = surface.onHover
        refreshMouseInteractivity()
    }

    #if DEBUG
    var reviewedClickRegion: NotchClickRegion? { interactionSurface?.clickRegion }
    #endif

    func removeInteractionSurface(_ surface: NotchInteractionSurface) {
        guard interactionSurface === surface else { return }
        interactionSurface = nil
        refreshMouseInteractivity()
    }

    func containsInteractivePoint(_ point: CGPoint) -> Bool {
        isVisible && alphaValue > 0.01 && frame.contains(point)
            && interactionSurface?.clickRegion?.contains(point) == true
    }

    func retainsPointer(at point: CGPoint = NSEvent.mouseLocation,
                        pressedButtons: Int = NSEvent.pressedMouseButtons) -> Bool {
        isVisible && alphaValue > 0.01
            && (containsInteractivePoint(point) || mouseCapture.buttons & pressedButtons != 0)
    }

    func refreshMouseInteractivity(at point: CGPoint = NSEvent.mouseLocation,
                                  pressedButtons: Int = NSEvent.pressedMouseButtons) {
        let region = interactionSurface?.clickRegion
        let presented = isVisible && alphaValue > 0.01 && interactionSurface?.enabled != false
        let inside = presented && frame.contains(point) && region?.contains(point) == true
        let ignored = mouseCapture.shouldIgnore(inside: inside, pressedButtons: pressedButtons,
                                                presented: presented)
        if ignoresMouseEvents != ignored { ignoresMouseEvents = ignored }
        updatePointerPresence(!ignored)
    }

    private func updatePointerPresence(_ inside: Bool) {
        proposedPresence = inside
        guard !presenceUpdatePending, reportedPresence != inside else { return }
        presenceUpdatePending = true
        // SwiftUI can replace or reposition its renderer during one layout.
        // The window keeps hover ownership across that change.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.presenceUpdatePending = false
            guard self.reportedPresence != self.proposedPresence else { return }
            self.reportedPresence = self.proposedPresence
            self.onHover?(self.reportedPresence)
        }
    }

    func beginMouseSequence(button: Int, at point: CGPoint = NSEvent.mouseLocation) {
        guard containsInteractivePoint(point), !ignoresMouseEvents else { return }
        mouseCapture.begin(button: button)
    }

    override func sendEvent(_ event: NSEvent) {
        super.sendEvent(event)
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown,
             .leftMouseUp, .rightMouseUp, .otherMouseUp:
            // AppKit controls may consume mouse-up inside a nested tracking
            // loop. Refresh again when mouseDown returns so no stale drag
            // capture can leave transparent space intercepting clicks.
            refreshMouseInteractivity()
        default: break
        }
    }

    override var alphaValue: CGFloat {
        didSet { refreshMouseInteractivity() }
    }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        // SwiftUI can request an animated window resize from inside AppKit's
        // layout pass even when the hosting view has no sizing options. The
        // island already computes its own size; a second resize there can
        // recursively invalidate constraints and abort AppKit.
        if managesOwnSize && (frameRect.size != frame.size || frameRect == frame) { return }
        super.setFrame(frameRect, display: flag)
        refreshMouseInteractivity()
    }

    func takeOwnershipOfSize() {
        managesOwnSize = true
    }

    func setManagedFrame(_ frameRect: NSRect, display: Bool) {
        guard frameRect != frame else { return }
        super.setFrame(frameRect, display: display)
        refreshMouseInteractivity()
    }

    override func orderFrontRegardless() {
        super.orderFrontRegardless()
        NotchPointerRouter.shared.add(self)
        refreshMouseInteractivity()
    }

    override func orderOut(_ sender: Any?) {
        super.orderOut(sender)
        NotchPointerRouter.shared.remove(self)
        refreshMouseInteractivity()
    }

    override func close() {
        NotchPointerRouter.shared.remove(self)
        super.close()
        refreshMouseInteractivity()
    }

}
