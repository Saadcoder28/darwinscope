import Dispatch
import Darwin

/// Calls the action on Ctrl-C, a request to quit or the closing of the terminal, for as long as the
/// result is kept. A second Ctrl-C quits at once.
func onInterrupt(_ action: @escaping @Sendable () -> Void) -> [any DispatchSourceSignal] {
    [SIGINT, SIGTERM, SIGHUP].compactMap { number in
        let previous = signal(number, SIG_IGN)
        // `nohup` asks to go on when the terminal closes.
        if number == SIGHUP, unsafeBitCast(previous, to: Int.self) == unsafeBitCast(SIG_IGN, to: Int.self) { return nil }
        let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
        source.setEventHandler {
            signal(number, SIG_DFL)
            action()
        }
        source.resume()
        return source
    }
}

/// Ends the stream on Ctrl-C or a request to quit, so that what follows the loop still runs.
func interruptible<Element: Sendable>(_ input: AsyncStream<Element>) -> (AsyncStream<Element>, Task<Void, Never>) {
    let (output, continuation) = AsyncStream.makeStream(of: Element.self, bufferingPolicy: .bufferingNewest(8))
    let task = Task {
        for await element in input { continuation.yield(element) }
        continuation.finish()
    }
    let sources = onInterrupt { task.cancel() }
    continuation.onTermination = { _ in
        task.cancel()
        withExtendedLifetime(sources) {}
    }
    return (output, task)
}
