import Dispatch
import Darwin

/// Ends the stream on Ctrl-C or a request to quit, so that what follows the loop still runs.
/// A second Ctrl-C quits at once.
func interruptible<Element: Sendable>(_ input: AsyncStream<Element>) -> (AsyncStream<Element>, Task<Void, Never>) {
    let (output, continuation) = AsyncStream.makeStream(of: Element.self, bufferingPolicy: .bufferingNewest(8))
    let task = Task {
        for await element in input { continuation.yield(element) }
        continuation.finish()
    }
    let sources = [SIGINT, SIGTERM].map { number in
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
        source.setEventHandler {
            signal(number, SIG_DFL)
            task.cancel()
        }
        source.resume()
        return source
    }
    continuation.onTermination = { _ in
        task.cancel()
        withExtendedLifetime(sources) {}
    }
    return (output, task)
}
