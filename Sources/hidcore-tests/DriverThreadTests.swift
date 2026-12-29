import Foundation
import HIDCore
import TouchDriver
import TouchEvents

func runDriverThreadTests() {
    TestRunner.suite("Driver thread") {

        TestRunner.test("work runs off the main thread, in order") {
            let thread = DriverThread(name: "test")
            var seen: [Int] = []
            for i in 0..<100 { thread.async { seen.append(i) } }
            let onMain = thread.sync { Thread.isMainThread }
            check(!onMain, "sync ran on the main thread")
            expectEqual(seen, Array(0..<100))
        }

        TestRunner.test("sync from the thread itself does not deadlock") {
            let thread = DriverThread(name: "test")
            expectEqual(thread.sync { thread.sync { 7 } }, 7)
        }

        // The point of the thread: a repaint or an open menu must not hold up
        // a glide. This test blocks the main thread for the whole of one.
        TestRunner.test("a glide runs to its end while the main thread is blocked") {
            let thread = DriverThread(name: "test")
            let ended = DispatchSemaphore(value: 0)
            var offThread = 0, steps = 0
            let scroll = ScrollSynthesizer()
            scroll.postsEvents = false
            scroll.configuration.momentumDecayTime = 0.05
            scroll.onPost = { _, _, momentum in
                if !thread.isCurrent { offThread += 1 }
                if momentum == .continue { steps += 1 }
                if momentum == .end { ended.signal() }
            }
            thread.async {
                scroll.handle(ScrollUpdate(phase: .ended, delta: Point(x: 0, y: 0),
                                           velocity: Point(x: 0, y: 200)))
            }
            check(ended.wait(timeout: .now() + 5) == .success, "the glide never ended")
            thread.sync {
                check(steps > 5, "expected a run of momentum steps, got \(steps)")
                expectEqual(offThread, 0, "events posted off the driver thread")
            }
        }
    }
}
