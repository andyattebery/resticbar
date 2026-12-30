import Foundation

/// The signals that a program handles itself, on a queue of their own, for as long as it runs.
///
/// A dispatch source handles a signal only while something holds it. Held in a local, it is let go after its last use by an
/// optimised build, though not by a debug build: the signal, which is ignored for the source's sake, then does nothing at
/// all. So the sources are kept here, where they live as long as the process.
public enum Signals {
    private static let lock = NSLock()
    private static var sources: [DispatchSourceSignal] = []

    /// From now on each of these signals calls `handler` on `queue`, and no longer ends or interrupts the process.
    public static func handle(_ numbers: [Int32], on queue: DispatchQueue = DispatchQueue(label: "signals"), _ handler: @escaping (Int32) -> Void) {
        for number in numbers {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
            source.setEventHandler { handler(number) }
            source.resume()
            lock.lock()
            sources.append(source)
            lock.unlock()
        }
    }
}
