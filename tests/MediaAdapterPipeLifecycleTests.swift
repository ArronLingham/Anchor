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
        print("Media adapter pipe delivered input and retired a pending read on close")
    }
}
