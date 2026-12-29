import Foundation
import TouchEvents

/// A `TouchDriver` on its own thread, for an app with a UI.
///
/// `TouchDriver` is confined to the thread that starts it. On the main thread
/// that means every repaint, menu and window drag sits in the same queue as
/// the trackpad's frames. This owns the thread and is the only way across.
///
/// Call it from the main thread. Callbacks arrive on the main thread too,
/// except `onLog`.
public final class ThreadedDriver {

    private let thread = DriverThread(name: "dev.rymndhng.kneepad.driver")
    private let driver = TouchDriver()

    /// Bumped by `start` and `stop`, so news from a run that has since been
    /// stopped is dropped instead of overwriting the current state.
    private var generation = 0

    /// Called on the driver thread.
    public var onLog: ((String) -> Void)? {
        didSet {
            let handler = onLog
            thread.sync { [driver] in driver.onLog = handler }
        }
    }
    public var onLinkChange: ((TouchDriver.Link) -> Void)?

    public init() {}

    /// Start driving, reporting nil or the error on the main thread.
    ///
    /// Asynchronous because finding and opening the pad is a series of USB
    /// round trips. Safe to call again after a failure or a `stop`.
    public func start(tuning: Tuning, completion: @escaping (Error?) -> Void) {
        generation += 1
        let run = generation
        thread.async { [weak self, driver] in
            driver.onLinkChange = { link in
                DispatchQueue.main.async {
                    guard let self, self.generation == run else { return }
                    self.onLinkChange?(link)
                }
            }
            driver.apply(tuning)
            var failure: Error?
            do { try driver.start() } catch { failure = error }
            DispatchQueue.main.async {
                guard let self, self.generation == run else { return }
                completion(failure)
            }
        }
    }

    /// Put the pad back in mouse mode. Returns only once that is done, because
    /// the caller may be about to exit.
    public func stop() {
        generation += 1
        thread.sync { [driver] in driver.stop() }
    }

    public func apply(_ tuning: Tuning) {
        thread.async { [driver] in driver.apply(tuning) }
    }

    /// The latest motion sample. Never waits for the driver thread.
    public var motion: TouchDriver.Motion { driver.motion }

    public func health(completion: @escaping (TouchDriver.Health?) -> Void) {
        thread.async { [driver] in
            let health = driver.health()
            DispatchQueue.main.async { completion(health) }
        }
    }
}
