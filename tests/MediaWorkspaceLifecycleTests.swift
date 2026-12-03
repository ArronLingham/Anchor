import Foundation
import UniformTypeIdentifiers

final class NSItemProvider {
    private var completion: ((Any?, Error?) -> Void)?

    func hasItemConformingToTypeIdentifier(_ identifier: String) -> Bool { true }

    func loadItem(forTypeIdentifier: String, options: [String: Any]?, completionHandler: @escaping (Any?, Error?) -> Void) {
        completion = completionHandler
    }

    func deliver(_ url: URL) { completion?(url, nil) }
}

enum NSApplication {
    enum ModalResponse { case OK, cancel }
}

final class TestApplication {
    let currentEvent: TestEvent? = nil
    var keyWindow: TestIsland?
    func activate(ignoringOtherApps: Bool) {}
}

struct TestEvent { let window: TestIsland? }
final class TestIsland {
    let isVisible = true
    let level = TestLevel(rawValue: 1)
    func makeKey() {}
}
struct TestLevel { let rawValue: Int }
enum NSWindow { typealias Level = TestLevel }
let NSApp = TestApplication()

final class NSSavePanel {
    var level = TestLevel(rawValue: 0)
    var hidesOnDeactivate = true
    private(set) var presentations = 0
    private(set) var cancellations = 0
    private var completion: ((NSApplication.ModalResponse) -> Void)?
    func begin(_ completion: @escaping (NSApplication.ModalResponse) -> Void) {
        presentations += 1
        self.completion = completion
    }
    func runModal() -> NSApplication.ModalResponse { presentations += 1; return .OK }
    func cancel(_ sender: Any?) { cancellations += 1 }
    func makeKeyAndOrderFront(_ sender: Any?) {}
    func deliverSelection() { completion?(.OK) }
}

final class NotchService {
    static let shared = NotchService()
    var presentationWindow: TestIsland?
    let expanded = false
}

final class QuickLauncherService {
    static let shared = QuickLauncherService()
    func refocusAfterModal() {}
}

enum MediaSupport {
    static var validations = 0
    static func urlsInProviderOrder(_ indexedURLs: [(offset: Int, url: URL)]) -> [URL] {
        indexedURLs.sorted { $0.offset < $1.offset }.map(\.url)
    }
    static func inputMatchesTool(contentType: Any?, inputTypes: [UTType]) -> Bool {
        validations += 1
        return true
    }
}

final class MediaWorkspaceFixture {
    static var activePanel: (panel: NSSavePanel, isCurrent: () -> Bool)?
    enum Tool { case imageCompressor }
    struct Runtime { let systemActions = SystemActionExitGate() }

    let featureRuntime = Runtime()
    var presentationID: UUID? = UUID()
    var generation = UUID()
    var isPresentationFeatureCurrent: (() -> Bool)?
    let selectedTool = Tool.imageCompressor
    let inputTypes = [UTType.fileURL]
    var accepted: [URL] = []
    let media = TestMedia()

    init() { startFeatureSession() }

    func setInputs(_ urls: [URL]) { accepted = urls }

    func startFeatureSession() {
        generation = UUID()
        let expected = generation
        isPresentationFeatureCurrent = { [weak self] in self?.generation == expected }
    }

    final class TestMedia {
        func rejectUnsupportedInput() { fatalError("Expected a supported test input") }
    }
}

@main
enum MediaWorkspaceLifecycleTests {
    static func main() {
        let workspace = MediaWorkspaceFixture()
        let file = URL(fileURLWithPath: "/tmp/media-workspace-disposable-source.png")
        let retiredDrop = NSItemProvider()
        precondition(workspace.acceptDrop([retiredDrop]))
        let retiredPanel = NSSavePanel()
        var completions = 0
        workspace.runPanelModal(retiredPanel) { _ in completions += 1 }

        workspace.startFeatureSession()
        MediaWorkspaceFixture.closeRetiredPanel()
        retiredDrop.deliver(file)
        let currentDrop = NSItemProvider()
        precondition(workspace.acceptDrop([currentDrop]))
        currentDrop.deliver(file)
        let currentPanel = NSSavePanel()
        workspace.runPanelModal(currentPanel) { _ in completions += 1 }
        drainMainQueue()
        precondition(MediaSupport.validations == 1 && workspace.accepted == [file],
                     "A retired drop must not inspect files or replace the current selection")
        precondition(retiredPanel.presentations == 0 && retiredPanel.cancellations == 1,
                     "A queued retired picker must never present")
        precondition(currentPanel.presentations == 1 && completions == 1,
                     "A retired picker must not clear or complete a replacement")

        let island = TestIsland()
        NSApp.keyWindow = island
        NotchService.shared.presentationWindow = island
        let openPanel = NSSavePanel()
        workspace.runPanelModal(openPanel) { _ in completions += 1 }
        precondition(openPanel.presentations == 1)
        workspace.startFeatureSession()
        MediaWorkspaceFixture.closeRetiredPanel()
        openPanel.deliverSelection()
        precondition(openPanel.cancellations == 1 && completions == 1,
                     "An open picker must close and reject its late selection")

        let closingDrop = NSItemProvider()
        precondition(workspace.acceptDrop([closingDrop]))
        workspace.presentationID = nil
        closingDrop.deliver(file)
        drainMainQueue()
        precondition(MediaSupport.validations == 1, "Ordinary dismissal must retire queued reads")

        workspace.presentationID = UUID()
        let activeButton = workspace.buttonAdmission()
        precondition(activeButton())
        let exitDrop = NSItemProvider()
        precondition(workspace.acceptDrop([exitDrop]))
        precondition(workspace.featureRuntime.systemActions.reserveExit())
        precondition(!activeButton())
        workspace.featureRuntime.systemActions.cancelExit()
        precondition(activeButton(), "Visible controls must recover when exit is cancelled")
        exitDrop.deliver(file)
        let postExit = NSItemProvider()
        precondition(workspace.acceptDrop([postExit]))
        postExit.deliver(file)
        drainMainQueue()
        precondition(MediaSupport.validations == 2, "A cancelled exit must retire only older work")
        workspace.presentationID = UUID()
        precondition(!activeButton(), "A delayed action cannot target a replacement workspace")
        print("Media workspace lifecycle checks passed")
    }

    private static func drainMainQueue() {
        var finished = false
        DispatchQueue.main.async { finished = true }
        while !finished {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.001))
        }
    }
}
