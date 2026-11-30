import Foundation

@main
struct MediaAdapterPipeLifecycleTests {
    static func main() async throws {
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            fatalError("Media adapter pipe did not shut down")
        }
        defer { timeout.cancel() }

        let handler = JSONLinesPipeHandler()
        let pipe = await handler.getPipe()
        let (lines, received) = AsyncStream<Int>.makeStream()
        let reader = Task {
            await handler.readJSONLines(as: Int.self) { value in
                received.yield(value)
            }
            received.finish()
        }
        try pipe.fileHandleForWriting.write(contentsOf: Data("12\n".utf8))
        var iterator = lines.makeAsyncIterator()
        let first = await iterator.next()
        precondition(first == 12)

        while pipe.fileHandleForReading.readabilityHandler == nil {
            await Task.yield()
        }
        reader.cancel()
        await handler.close()
        let end = await iterator.next()
        precondition(end == nil)
        await reader.value
        await handler.close()

        let closedHandler = JSONLinesPipeHandler()
        await closedHandler.close()
        await closedHandler.readJSONLines(as: Int.self) { _ in
            preconditionFailure("Closed media adapter emitted a value")
        }
        let retired = MediaAdapterLifetime()
        retired.stop()
        let forbidden = Process()
        forbidden.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        let launchedRetired = try retired.start(process: forbidden, pipe: JSONLinesPipeHandler()) {
            preconditionFailure("Retired adapter started a reader")
        }
        precondition(!launchedRetired && !retired.isRunning && !retired.acceptsUpdates)

        let replacement = MediaAdapterLifetime()
        let liveChild = Process()
        liveChild.executableURL = URL(fileURLWithPath: "/bin/sleep")
        liveChild.arguments = ["30"]
        let livePipe = JSONLinesPipeHandler()
        liveChild.standardOutput = await livePipe.getPipe()
        let (ended, readerEnded) = AsyncStream<Void>.makeStream()
        let launchedReplacement = try replacement.start(process: liveChild, pipe: livePipe) {
            await livePipe.readJSONLines(as: Int.self) { _ in }
            readerEnded.finish()
        }
        precondition(launchedReplacement && replacement.isRunning)
        replacement.stop()
        replacement.stop()
        var endIterator = ended.makeAsyncIterator()
        let closed: Void? = await endIterator.next()
        precondition(closed == nil && !replacement.acceptsUpdates)
        liveChild.waitUntilExit()
        precondition(!liveChild.isRunning)
        let retiredWork = MediaControllerWorkLifetime()
        precondition(retiredWork.isActive)
        precondition(retiredWork.retire() && !retiredWork.retire())
        do {
            try await AppleScriptHelper.executeVoid("return 7", whileAllowed: { retiredWork.isActive })
            preconditionFailure("Retired controller started AppleScript")
        } catch is CancellationError {
            precondition(!retiredWork.isActive)
        }
        let freshController = MediaControllerWorkLifetime()
        let freshResult = try await AppleScriptHelper.execute("return 7", whileAllowed: { freshController.isActive })
        precondition(freshResult?.int32Value == 7)
        print("Media adapter launch, pipe shutdown, and retired AppleScript admission checks passed")
    }
}
