import Foundation

/// What work done elsewhere leaves for the main thread, in the order it was left. It is done at the main
/// thread's next turn, or sooner by whoever waits for it: an app that quits has no next turn.
enum Handback {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var left: [@MainActor () -> Void] = []

    static func leave(_ work: @escaping @MainActor () -> Void) {
        lock.withLock { left.append(work) }
        DispatchQueue.main.async { MainActor.assumeIsolated { _ = take() } }
    }

    /// Does what has been left so far, and says whether there was anything.
    @MainActor
    static func take() -> Bool {
        let work = lock.withLock { () -> [@MainActor () -> Void] in
            defer { left = [] }
            return left
        }
        // A picture's bytes are large: they go now, and not at the next event, which may be long in coming.
        for one in work { autoreleasepool { one() } }
        return !work.isEmpty
    }
}
