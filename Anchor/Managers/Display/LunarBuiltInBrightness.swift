@preconcurrency import Foundation
import AppKit
import Network

/// An on-demand Lunar CLI request independent of the optional HUD connection.
@MainActor
final class LunarBuiltInBrightness {
    private let connection = NWConnection(host: "127.0.0.1", port: 23803, using: .tcp)
    private var continuation: CheckedContinuation<Int?, Never>?
    private var timeout: Task<Void, Never>?
    private var reply = Data()

    private init() {}

    static var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: LunarManager.bundleID).isEmpty
    }

    static func read() async -> Int? {
        await request()
    }

    @discardableResult
    static func set(_ level: Int) async -> Bool {
        guard (0...100).contains(level) else { return false }
        if await request(level) == level { return true }
        return await read() == level
    }

    private static func request(_ level: Int? = nil) async -> Int? {
        guard isRunning, let key = LunarManager.retrieveAPIKey(), !key.isEmpty else { return nil }
        var args = [key, "displays", "builtin", "brightness"]
        if let level { args.append(String(level)) }
        let client = LunarBuiltInBrightness()
        return await client.send(Data(args.joined(separator: "\u{01}").utf8))
    }

    private func send(_ command: Data) async -> Int? {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            timeout = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(1250))
                guard !Task.isCancelled else { return }
                self?.finish(nil)
            }
            connection.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    guard let self, self.continuation != nil else { return }
                    switch state {
                    case .ready:
                        self.connection.send(content: command, completion: .contentProcessed { [weak self] error in
                            guard error != nil else { return }
                            Task { @MainActor in self?.finish(nil) }
                        })
                        self.receive()
                    case .failed, .cancelled:
                        self.finish(nil)
                    default:
                        break
                    }
                }
            }
            connection.start(queue: .global(qos: .utility))
        }
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, complete, error in
            Task { @MainActor in
                guard let self, self.continuation != nil else { return }
                if let data { self.reply.append(data) }
                guard error == nil, self.reply.count <= 4096 else {
                    self.finish(nil)
                    return
                }
                let response = String(decoding: self.reply, as: UTF8.self)
                let lines = response.split(separator: "\n", omittingEmptySubsequences: false)
                if lines.count >= 3 || complete {
                    self.finish(Self.parseBrightness(lines))
                } else if lines.count >= 2, lines.first?.hasPrefix("0: ") != true {
                    self.finish(nil)
                } else {
                    self.receive()
                }
            }
        }
    }

    private static func parseBrightness(_ lines: [Substring]) -> Int? {
        guard lines.count >= 2, lines[0].hasPrefix("0: ") else { return nil }
        let fields = lines[1].split(separator: ":", maxSplits: 1)
        guard fields.count == 2,
              fields[0].trimmingCharacters(in: .whitespaces).lowercased() == "brightness",
              let level = Int(fields[1].trimmingCharacters(in: .whitespacesAndNewlines)),
              (0...100).contains(level) else { return nil }
        return level
    }

    private func finish(_ level: Int?) {
        guard let continuation else { return }
        self.continuation = nil
        timeout?.cancel()
        timeout = nil
        connection.stateUpdateHandler = nil
        connection.cancel()
        continuation.resume(returning: level)
    }
}
