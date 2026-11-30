import AppKit
import Combine
import Foundation

enum Defaults {
    struct Key<Value> {
        let name: String
        let initial: Value
    }
    private static var values: [String: Any] = [:]
    static subscript<Value>(key: Key<Value>) -> Value {
        get { values[key.name] as? Value ?? key.initial }
        set { values[key.name] = newValue }
    }
}

extension Defaults.Key where Value == Bool {
    static let enableClipboardManager = Self(name: "history", initial: false)
    static let clipboardSkipSensitive = Self(name: "sensitive", initial: true)
}

extension Defaults.Key where Value == Int {
    static let clipboardHistorySize = Self(name: "limit", initial: 50)
    static let clipboardRetentionDays = Self(name: "days", initial: 2)
}

extension Defaults.Key where Value == [String] {
    static let clipboardIgnoredApps = Self(name: "ignored", initial: [])
}

enum AppSupportDirectory {
    static func subdirectory(_ name: String) -> URL {
        let root = ProcessInfo.processInfo.environment["ANCHOR_TEST_SUPPORT_DIRECTORY"]!
        let directory = URL(fileURLWithPath: root).appendingPathComponent(name)
        try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}

final class HistoryPasteboard {
    private(set) var changeCount = 0
    private var text: String?
    var types: [NSPasteboard.PasteboardType]? { [.string] }
    func externalCopy(_ text: String) { self.text = text; changeCount += 1 }
    func clearContents() { text = nil; changeCount += 1 }
    func setString(_ string: String, forType: NSPasteboard.PasteboardType) { externalCopy(string) }
    func setData(_ data: Data, forType: NSPasteboard.PasteboardType) {}
    func writeObjects(_ objects: [NSPasteboardWriting]) {}
    func canReadObject(forClasses classes: [AnyClass], options: [NSPasteboard.ReadingOptionKey: Any]?) -> Bool { false }
    func readObjects(forClasses classes: [AnyClass], options: [NSPasteboard.ReadingOptionKey: Any]?) -> [NSPasteboardReading]? { nil }
    func data(forType: NSPasteboard.PasteboardType) -> Data? { nil }
    func string(forType type: NSPasteboard.PasteboardType) -> String? { type == .string ? text : nil }
}

enum HistoryFixture {
    static let suite = "anchor-native-clipboard-tests-" + UUID().uuidString
    static let defaults = UserDefaults(suiteName: suite)!
    static let frontmost: NSRunningApplication? = nil
    static let pasteboard = HistoryPasteboard()
}

final class SystemActivityGate {
    static let shared = SystemActivityGate()
    @Published var shouldSuspendBackgroundWork = false
}

@MainActor final class ClipboardToolsManager {
    static let shared = ClipboardToolsManager()
    private(set) var changes = 0
    func cleanURLIfNeeded(_ text: String) -> Bool { false }
    func noteClipboardChanged() { changes += 1 }
}

@main
struct NativeClipboardHistoryLifecycleTests {
    @MainActor
    static func main() throws {
        let store = HistoryFixture.defaults
        defer { store.removePersistentDomain(forName: HistoryFixture.suite) }
        let fm = FileManager.default
        let directory = ClipboardManager.clipboardDataDirectory
        let expiredImage = directory.appendingPathComponent("clipboard_image_\(UUID().uuidString).png")
        let pinnedImage = directory.appendingPathComponent("clipboard_image_\(UUID().uuidString).png")
        let unrelated = directory.appendingPathComponent("keep.txt")
        for file in [expiredImage, pinnedImage, unrelated] { try Data([1]).write(to: file) }
        var copied = ClipboardItem(stringData: "Saved", type: .image)
        copied.imageFileName = expiredImage.lastPathComponent
        var pin = ClipboardItem(stringData: "Pinned", type: .image)
        pin.imageFileName = pinnedImage.lastPathComponent
        pin.isPinned = true
        var history = try JSONSerialization.jsonObject(with: JSONEncoder().encode([copied])) as! [[String: Any]]
        history[0]["timestamp"] = Date().timeIntervalSinceReferenceDate - 1.5 * 86_400
        let historyData = try JSONSerialization.data(withJSONObject: history)
        let pinData = try JSONEncoder().encode([pin])
        store.set(historyData, forKey: "ClipboardHistory")
        store.set(pinData, forKey: "ClipboardPinnedItems")

        let clipboard = ClipboardManager.shared
        clipboard.ignoreChangeCount(0)
        clipboard.syncHistoryDemand(enabled: false)
        clipboard.startMonitoring(whileHistoryPaused: true)
        precondition(clipboard.clipboardHistory.isEmpty && clipboard.expiryForTest == nil)
        precondition(store.data(forKey: "ClipboardHistory") == historyData)
        precondition(fm.fileExists(atPath: expiredImage.path))

        Defaults[.enableClipboardManager] = true
        ClipboardManager.noteHistoryPreferenceChange()
        clipboard.syncHistoryDemand(enabled: true)
        let oldExpiry = clipboard.expiryForTest!
        precondition(clipboard.pinnedItems.map(\.id) == [pin.id])
        Defaults[.enableClipboardManager] = false
        ClipboardManager.noteHistoryPreferenceChange()
        Defaults[.enableClipboardManager] = true
        ClipboardManager.noteHistoryPreferenceChange()
        Defaults[.clipboardRetentionDays] = 1
        oldExpiry.perform()
        precondition(store.data(forKey: "ClipboardHistory") == historyData)
        precondition(fm.fileExists(atPath: expiredImage.path))
        clipboard.syncHistoryDemand(enabled: true)
        precondition(oldExpiry.isCancelled && clipboard.clipboardHistory.isEmpty)
        precondition(!fm.fileExists(atPath: expiredImage.path))
        precondition(fm.fileExists(atPath: pinnedImage.path) && fm.fileExists(atPath: unrelated.path))

        clipboard.setCapturePaused(true)
        precondition(clipboard.pollTimerForTest != nil, "Clipboard tools still need the shared poll")
        HistoryFixture.pasteboard.externalCopy("Copied while paused")
        clipboard.setCapturePaused(false)
        clipboard.pollForTest()
        precondition(clipboard.clipboardHistory.isEmpty && ClipboardToolsManager.shared.changes == 1)
        HistoryFixture.pasteboard.externalCopy("Fresh")
        clipboard.pollForTest()
        precondition(clipboard.clipboardHistory.first?.stringData == "Fresh")

        Defaults[.enableClipboardManager] = false
        ClipboardManager.noteHistoryPreferenceChange()
        clipboard.syncHistoryDemand(enabled: false)
        precondition(clipboard.clipboardHistory.isEmpty && clipboard.pinnedItems.isEmpty)
        precondition(clipboard.expiryForTest == nil && clipboard.pollTimerForTest != nil)

        let corrupt = Data("unreadable".utf8)
        for (historyBytes, pinBytes) in [(historyData, corrupt), (corrupt, pinData)] {
            store.set(historyBytes, forKey: "ClipboardHistory")
            store.set(pinBytes, forKey: "ClipboardPinnedItems")
            Defaults[.enableClipboardManager] = true
            ClipboardManager.noteHistoryPreferenceChange()
            clipboard.syncHistoryDemand(enabled: true)
            clipboard.clearHistory()
            clipboard.clearPinnedItems()
            clipboard.refreshRetention()
            precondition(clipboard.historyTicket() == nil && clipboard.workflowMessage != nil)
            precondition(store.data(forKey: "ClipboardHistory") == historyBytes)
            precondition(store.data(forKey: "ClipboardPinnedItems") == pinBytes)
            precondition(fm.fileExists(atPath: pinnedImage.path) && clipboard.expiryForTest == nil)
            Defaults[.enableClipboardManager] = false
            ClipboardManager.noteHistoryPreferenceChange()
            clipboard.syncHistoryDemand(enabled: false)
        }
        clipboard.stopMonitoring()
        print("Native Clipboard cold start, expiry retirement, shared polling, and corrupt archive preservation passed.")
    }
}
