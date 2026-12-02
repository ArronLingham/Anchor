// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// Keeps synchronous window-server calls off Swift's cooperative executor.
/// Cancellation releases the caller, but an in-flight system call keeps its
/// place until it actually returns. A cancelled queued request never captures.
final class WindowServerCaptureQueue: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.vorssaint.window-capture", qos: .userInitiated)
    private let lock = NSLock()
    private var pendingCount = 0

    func capture<Value>(waitingForOtherCaptures: Bool = true,
                        _ operation: @escaping () -> Value?) async -> Value? {
        guard !Task.isCancelled else { return nil }
        let request = CaptureRequest<Value>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard request.install(continuation) else { return }
                let accepted = lock.withLock {
                    guard waitingForOtherCaptures || pendingCount == 0 else { return false }
                    pendingCount += 1
                    return true
                }
                guard accepted else {
                    request.finish(nil)
                    return
                }
                queue.async {
                    let value = request.isFinished ? nil : autoreleasepool(invoking: operation)
                    self.lock.withLock { self.pendingCount -= 1 }
                    request.finish(value)
                }
            }
        } onCancel: {
            request.finish(nil)
        }
    }
}

/// Serializes callback-based capture requests. Cancellation releases the caller
/// immediately, while an issued native request owns the slot until completion.
final class ScreenCaptureRequestQueue: @unchecked Sendable {
    private struct Job {
        let id: UUID
        let start: () -> Bool
    }

    private let queue = DispatchQueue(label: "com.vorssaint.screen-capture-requests", qos: .userInitiated)
    private var waiting: [Job] = []
    private var running: UUID?

    func capture<Value>(_ operation: @escaping (@escaping (Value?) -> Void) -> Void) async -> Value? {
        guard !Task.isCancelled else { return nil }
        let request = CaptureRequest<Value>()
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard request.install(continuation) else { return }
                queue.async {
                    guard !request.isFinished else { return }
                    self.waiting.append(Job(id: id) {
                        guard !request.isFinished else { return false }
                        operation { value in
                            request.finish(value)
                            self.queue.async {
                                guard self.running == id else { return }
                                self.running = nil
                                self.startNext()
                            }
                        }
                        return true
                    })
                    self.startNext()
                }
            }
        } onCancel: {
            request.finish(nil)
            self.queue.async {
                self.waiting.removeAll { $0.id == id }
            }
        }
    }

    private func startNext() {
        guard running == nil else { return }
        while !waiting.isEmpty {
            let job = waiting.removeFirst()
            running = job.id
            if job.start() { return }
            running = nil
        }
    }
}

private final class CaptureRequest<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value?, Never>?
    private var finished = false

    var isFinished: Bool { lock.withLock { finished } }

    func install(_ continuation: CheckedContinuation<Value?, Never>) -> Bool {
        let installed = lock.withLock {
            guard !finished else { return false }
            self.continuation = continuation
            return true
        }
        if !installed { continuation.resume(returning: nil) }
        return installed
    }

    func finish(_ value: Value?) {
        let continuation = lock.withLock {
            finished = true
            defer { self.continuation = nil }
            return self.continuation
        }
        continuation?.resume(returning: value)
    }
}
