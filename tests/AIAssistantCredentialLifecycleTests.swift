import Combine
import Defaults
import Foundation

extension Defaults.Key where Value == Bool {
    static var enableAIAssistant: Self { .init("enabled", default: false) }
    static var aiRememberConversation: Self { .init("remember", default: false) }
}
extension Defaults.Key where Value == AIProvider {
    static var aiProvider: Self { .init("provider", default: .gemini) }
}
extension Defaults.Key where Value == String {
    static var aiModel: Self { .init("model", default: "fixture") }
    static var aiHistory: Self { .init("history", default: "") }
    static var aiSystemInstruction: Self { .init("instruction", default: "") }
}
extension Defaults.Key where Value == Int {
    static var aiHistoryTurns: Self { .init("historyTurns", default: 10) }
}

enum AIAssistantCredential {
    struct ReadResult: Sendable {
        let keys: [String]
        let requiresAuthorization: Bool
    }

    final class Read {
        let interactive: Bool
        let finished = DispatchSemaphore(value: 0)
        var key = ""
        init(interactive: Bool) { self.interactive = interactive }
        func finish(_ key: String) {
            self.key = key
            finished.signal()
        }
    }

    private static let lock = NSLock()
    private static var reads: [Read] = []
    private(set) static var writes = 0
    static var requests: [Read] { lock.withLock { reads } }

    static func readResult(provider: AIProvider, allowAuthentication: Bool = false) -> ReadResult {
        let request = Read(interactive: allowAuthentication)
        lock.withLock { reads.append(request) }
        precondition(request.finished.wait(timeout: .now() + 5) == .success)
        return ReadResult(keys: [request.key], requiresAuthorization: false)
    }

    static func write(_ keys: [String], provider: AIProvider) -> Bool { writes += 1; return true }
    static func delete(provider: AIProvider) -> Bool { writes += 1; return true }
}

@main
enum AIAssistantCredentialLifecycleTests {
    @MainActor
    static func main() async {
        let manager = AIAssistantManager.shared
        manager.start()
        precondition(!manager.isCheckingKeys && AIAssistantCredential.requests.isEmpty)
        Defaults[.enableAIAssistant] = true
        await wait { AIAssistantCredential.requests.count == 1 }

        Defaults[.enableAIAssistant] = false
        precondition(!manager.isCheckingKeys, "Off retires the waiting UI")
        precondition(!manager.setKeys(["disabled write"], for: .gemini))
        manager.clearKeys(for: .gemini)
        manager.loadSavedKeys()
        precondition(AIAssistantCredential.writes == 0)

        Defaults[.enableAIAssistant] = true
        await wait { AIAssistantCredential.requests.count == 2 }
        let requests = AIAssistantCredential.requests
        precondition(requests.allSatisfy { !$0.interactive })
        requests[0].finish("retired")
        try? await Task.sleep(for: .milliseconds(60))
        precondition(manager.isCheckingKeys && manager.keys(for: .gemini).isEmpty)
        Defaults[.aiProvider] = .gemini
        try? await Task.sleep(for: .milliseconds(60))
        precondition(AIAssistantCredential.requests.count == 2, "Retired completion must not clear the fresh request")
        requests[1].finish("fresh")
        await wait { !manager.isCheckingKeys }
        precondition(manager.keys(for: .gemini) == ["fresh"])

        manager.loadSavedKeys()
        await wait { AIAssistantCredential.requests.count == 3 }
        let explicitRead = AIAssistantCredential.requests[2]
        precondition(explicitRead.interactive)
        Defaults[.enableAIAssistant] = false
        Defaults[.enableAIAssistant] = true
        precondition(!manager.isLoadingSavedKeys)
        explicitRead.finish("retired explicit read")
        try? await Task.sleep(for: .milliseconds(60))
        precondition(manager.keys(for: .gemini) == ["fresh"])
        print("AI assistant credential reads and writes respect enable sessions")
    }

    @MainActor
    static func wait(_ condition: () -> Bool) async {
        for _ in 0..<150 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        preconditionFailure("AI credential lifecycle fixture timed out")
    }
}
