import Foundation

/// A thread with a run loop, for work that must not wait behind the UI.
///
/// IOKit delivers reports, event taps deliver presses, and timers fire on
/// whichever run loop they were scheduled on. Everything the driver schedules
/// goes on the *current* run loop, so running the driver here is all it takes
/// to move the whole pipeline off the main thread together.
public final class DriverThread {

    /// Shared with the thread's block, so the block need not retain `self`.
    private final class Loop {
        var ref: CFRunLoop?
        var finished = false
    }

    private let loop = Loop()
    private let thread: Thread

    public init(name: String) {
        let loop = self.loop
        let ready = DispatchSemaphore(value: 0)
        thread = Thread {
            // A run loop with no sources returns immediately instead of waiting.
            var context = CFRunLoopSourceContext()
            let keepAlive = CFRunLoopSourceCreate(kCFAllocatorDefault, 0, &context)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), keepAlive, .commonModes)
            loop.ref = CFRunLoopGetCurrent()
            ready.signal()

            // Nothing drains autoreleased objects on a secondary thread the way
            // AppKit does on the main one. Returning after each source, and at
            // least every ten seconds, keeps them from piling up for the life
            // of the app.
            while !loop.finished {
                autoreleasepool { _ = CFRunLoopRunInMode(.defaultMode, 10, true) }
            }
        }
        thread.name = name
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
    }

    deinit {
        let loop = self.loop
        async { loop.finished = true }
    }

    public var isCurrent: Bool { Thread.current === thread }

    /// Run `body` on the thread, in the order submitted.
    public func async(_ body: @escaping () -> Void) {
        CFRunLoopPerformBlock(loop.ref, CFRunLoopMode.commonModes.rawValue, body)
        CFRunLoopWakeUp(loop.ref)
    }

    /// Run `body` on the thread and wait for it.
    ///
    /// Work on the thread must never wait on the caller's thread in turn, or
    /// both stop.
    public func sync<T>(_ body: @escaping () -> T) -> T {
        if isCurrent { return body() }
        var result: T?
        let done = DispatchSemaphore(value: 0)
        async {
            result = body()
            done.signal()
        }
        done.wait()
        return result!
    }
}
