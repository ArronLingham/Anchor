import AppKit

struct SwitcherItem: Equatable {
    let pid: pid_t
    let windowID: CGWindowID?
}

enum DefaultsKey {
    static let dockPreviewQuitAppOnClose = "dockPreviewQuitAppOnClose"
}

enum UtilityPreferences {
    static let standard = UserDefaults.standard
}

enum DockPreviewSupport {
    static func performCloseAction(quitAppOnClose: Bool, requestQuit: () -> Bool, closeWindow: () -> Void) {
        precondition(!quitAppOnClose)
        closeWindow()
    }
}

func requestDockPreviewApplicationQuit(_ item: SwitcherItem) -> Bool {
    preconditionFailure("The close-window fixture uses no application quits")
}

enum WindowActivator {
    static var completion: ((Bool) -> Void)?

    static func closeWindowIncludingHiddenState(_ item: SwitcherItem, completion: @escaping (Bool) -> Void) {
        precondition(Self.completion == nil)
        Self.completion = completion
    }

    static func completeClose() {
        let callback = completion!
        completion = nil
        callback(true)
    }
}

enum WindowEnumerator {
    static var windows: [SwitcherItem] = []

    static func listWindows(for pid: pid_t, maximumCount: Int) -> [SwitcherItem] {
        windows
    }
}

enum DispatchQueue {
    static let main = MainQueue()

    final class MainQueue {
        private(set) var work: [() -> Void] = []

        func async(execute: @escaping () -> Void) {
            work.append(execute)
        }

        func asyncAfter(deadline: DispatchTime, execute: @escaping () -> Void) {
            async(execute: execute)
        }

        func runNext() {
            work.removeFirst()()
        }
    }
}

struct DockPreviewDragGhost {
    static let shared = Self()
    func end() {}
}

enum WindowPreviewProvider {
    case dockHover
    static let existing: Self? = nil
    func close(_ owner: Self) {}
}

final class DockPreviewFixture {
    var hoverSessionGeneration = 0
    var isVisible: Bool { isRunning && currentSessionPID != nil }
    var isRunning = false
    var pointerEventGeneration = 0
    var handledPointerEvents: [CGEventType] = []
    var tap: CFMachPort?
    var runLoopSource: CFRunLoopSource?
    var isDraggingWindow = false
    var isPinned = false
    var blockedReason: String?
    var panel: NSPanel?
    var windows: [SwitcherItem] = []
    var previews: [CGWindowID: CGImage] = [:]
    var selectedWindowID: CGWindowID?
    var currentAppName: String?
    var currentSessionPID: pid_t?
    var activePanelFrame: CGRect?
    var activeCorridor: CGRect?
    var activeIconFrame: CGRect?
    var activeDockPreferences: String?

    func stopSettingsTimer() {}
    func stopSpaceObservation() {}
    func closeAllPinnedPanels() {}
    func cancelPendingHover() {}
    func cancelPendingHide() {}
    func cancelPendingMove() {}
    func releaseDockAutohideHold() {}
    func cancelPendingMinimizeConfirmations() {}

    func discardFarMouseMove(axPoint: CGPoint) -> Bool { false }
    func admitMouseMove(axPoint: CGPoint) -> Bool { true }
    func handleOnMain(type: CGEventType, axPoint: CGPoint) {
        if isRunning { handledPointerEvents.append(type) }
    }

    func open(_ item: SwitcherItem) {
        isRunning = true
        currentSessionPID = item.pid
        windows = [item]
        selectedWindowID = item.windowID
    }

    func applyClosedWindowRemoval(_ windowID: CGWindowID) {
        windows.removeAll { $0.windowID == windowID }
    }
}

@main
enum DockPreviewDisableLifecycleTests {
    static func main() {
        let item = SwitcherItem(pid: 42, windowID: 7)
        let fixture = DockPreviewFixture()
        let queue = DispatchQueue.main

        fixture.open(item)
        fixture.closeWindow(item)
        fixture.stop()
        fixture.open(item)
        WindowActivator.completeClose()
        precondition(fixture.selectedWindowID == item.windowID && queue.work.isEmpty)

        fixture.closeWindow(item)
        WindowActivator.completeClose()
        precondition(fixture.selectedWindowID == nil)
        fixture.stop()
        fixture.open(item)
        queue.runNext()
        precondition(fixture.windows == [item] && fixture.selectedWindowID == item.windowID)

        fixture.closeWindow(item)
        WindowActivator.completeClose()
        WindowEnumerator.windows = [item]
        queue.runNext()
        fixture.stop()
        fixture.open(item)
        WindowEnumerator.windows = []
        queue.runNext()
        precondition(fixture.windows == [item] && fixture.selectedWindowID == item.windowID)

        fixture.closeWindow(item)
        WindowActivator.completeClose()
        queue.runNext()
        precondition(fixture.windows.isEmpty && fixture.selectedWindowID == nil && queue.work.isEmpty)

        for type: CGEventType in [.mouseMoved, .leftMouseDown] {
            let event = CGEvent(mouseEventSource: nil, mouseType: type,
                                mouseCursorPosition: .zero, mouseButton: .left)!
            precondition(fixture.handle(type: type, event: event) != nil)
            fixture.stop()
            fixture.open(item)
            precondition(fixture.handle(type: type, event: event) != nil)
            fixture.handledPointerEvents = []
            queue.runNext()
            precondition(fixture.handledPointerEvents.isEmpty)
            queue.runNext()
            precondition(fixture.handledPointerEvents == [type] && queue.work.isEmpty)
        }
        print("Dock Preview close and pointer callbacks retire across restart")
    }
}
