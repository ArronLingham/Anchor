// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

@main
enum ScreenCaptureRequestQueueTests {
    static func main() async {
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
            fatalError("Screen capture request did not finish")
        }

        let queue = ScreenCaptureRequestQueue()

        // Keep the first native operation in flight after cancelling its
        // Swift caller. The queued operation must wait for native completion.
        let (firstCallbacks, signalFirst) = AsyncStream<Completion>.makeStream()
        let first = Task {
            await queue.capture { complete in
                signalFirst.yield(Completion(complete))
            }
        }
        var firstIterator = firstCallbacks.makeAsyncIterator()
        guard let firstCompletion = await firstIterator.next() else {
            fatalError("First operation did not start")
        }
        first.cancel()
        let firstResult = await first.value
        precondition(firstResult == nil)

        let cancelled = Task<Int?, Never> {
            await queue.capture { _ in
                fatalError("Cancelled operation started")
            }
        }
        // Give the task a chance to reach the queue while the first native
        // operation remains blocked. Cancellation must finish it immediately.
        try! await Task.sleep(for: .milliseconds(30))
        cancelled.cancel()
        let cancelledResult = await cancelled.value
        precondition(cancelledResult == nil)

        let (secondCallbacks, signalSecond) = AsyncStream<Completion>.makeStream()
        let state = CompletionState()
        let second = Task {
            await queue.capture { complete in
                precondition(state.firstCompleted, "Second operation started before first completion")
                signalSecond.yield(Completion(complete))
            }
        }
        try! await Task.sleep(for: .milliseconds(30))
        state.markFirstCompleted()
        firstCompletion.finish(1)
        var secondIterator = secondCallbacks.makeAsyncIterator()
        guard let secondCompletion = await secondIterator.next() else {
            fatalError("Second operation did not start")
        }

        // Duplicate late completion for request one must not advance the queue
        // while request two owns the slot.
        let third = Task {
            await queue.capture { complete in
                precondition(state.secondCompleted, "Duplicate completion released the current slot")
                complete(3)
            }
        }
        try! await Task.sleep(for: .milliseconds(30))
        firstCompletion.finish(1)
        try! await Task.sleep(for: .milliseconds(30))
        state.markSecondCompleted()
        secondCompletion.finish(2)
        let secondResult = await second.value
        let thirdResult = await third.value
        precondition(secondResult == 2)
        precondition(thirdResult == 3)
        print("Screen capture request queue tests passed")
    }

    private struct Completion: @unchecked Sendable {
        let finish: (Int?) -> Void

        init(_ finish: @escaping (Int?) -> Void) {
            self.finish = finish
        }
    }

    private final class CompletionState: @unchecked Sendable {
        private let lock = NSLock()
        private var first = false
        private var second = false

        var firstCompleted: Bool { lock.withLock { first } }
        var secondCompleted: Bool { lock.withLock { second } }

        func markFirstCompleted() { lock.withLock { first = true } }
        func markSecondCompleted() { lock.withLock { second = true } }
    }
}
