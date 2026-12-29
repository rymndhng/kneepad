import AppKit
import IOKit.hid
import TouchDriver
import TouchEvents
import os

/// What the pad is doing, in terms a person can act on.
enum PadState: Equatable {
    case starting
    case live
    case paused
    case mouseMode
    case disconnected
    case notFound
    case needsAccessibility
    case needsInputMonitoring
    case anotherDriver
    case failed(String)

    var text: String {
        switch self {
        case .starting: return "Starting…"
        case .live: return "Trackpad live"
        case .paused: return "Paused — trackpad in mouse mode"
        case .mouseMode: return "Trackpad reset to mouse mode — retrying"
        case .disconnected: return "Trackpad disconnected — waiting for it"
        case .notFound: return "Trackpad not found — is the board plugged in?"
        case .needsAccessibility: return "Needs Accessibility permission"
        case .needsInputMonitoring: return "Needs Input Monitoring permission"
        case .anotherDriver: return "Another copy is driving the pad — tuning that one"
        case .failed(let reason): return "Could not open the trackpad: \(reason)"
        }
    }

    var color: NSColor {
        switch self {
        case .live: return .systemGreen
        case .mouseMode, .anotherDriver: return .systemOrange
        case .needsAccessibility, .needsInputMonitoring, .failed: return .systemRed
        case .starting, .paused, .disconnected, .notFound: return .secondaryLabelColor
        }
    }

    var needsPermission: Bool {
        self == .needsAccessibility || self == .needsInputMonitoring
    }
}

/// The two grants the driver needs, and how to ask for them.
enum Permission: CaseIterable {
    case inputMonitoring, accessibility

    var isGranted: Bool {
        switch self {
        case .inputMonitoring:
            return IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
        case .accessibility:
            return ScrollSynthesizer.hasAccessibilityPermission()
        }
    }

    /// Ask macOS to prompt. This is also what adds the app to the list in
    /// System Settings, so it has to happen before sending anyone there.
    func request() {
        switch self {
        case .inputMonitoring:
            // Not on the main thread: it is a round trip to the privacy daemon.
            DispatchQueue.global(qos: .userInitiated).async {
                _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
            }
        case .accessibility:
            _ = ScrollSynthesizer.hasAccessibilityPermission(prompt: true)
        }
    }

    func openSettings() {
        let pane = self == .inputMonitoring ? "Privacy_ListenEvent" : "Privacy_Accessibility"
        let address = "x-apple.systempreferences:com.apple.preference.security?\(pane)"
        if let url = URL(string: address) { NSWorkspace.shared.open(url) }
    }
}

/// Runs the driver for as long as the app is open, whatever windows are.
///
/// Main thread only. The driver itself is on its own thread; see
/// `ThreadedDriver`.
final class PadController {
    /// The driver's own transcript.
    ///
    ///     log stream --predicate 'subsystem == "dev.rymndhng.teach-touch"'
    static let log = Logger(subsystem: "dev.rymndhng.teach-touch", category: "driver")

    private let driver = ThreadedDriver()
    private(set) var tuning = Tuning.load() ?? Tuning()

    private(set) var state = PadState.starting {
        didSet {
            guard state != oldValue else { return }
            if state != .live { healthNote = nil }
            notify()
        }
    }

    /// Frame rate and lateness, while live. See `reportHealth`.
    private var healthNote: (text: String, color: NSColor)?

    var statusText: String { healthNote?.text ?? state.text }
    var statusColor: NSColor { healthNote?.color ?? state.color }

    private var observers: [() -> Void] = []

    init() {
        // Logger, not NSLog, whose arguments are redacted as private in the
        // unified log. None of this is user content.
        driver.onLog = { PadController.log.notice("\($0, privacy: .public)") }
        driver.onLinkChange = { [weak self] link in
            guard let self, state != .paused else { return }
            switch link {
            case .live: state = .live
            case .mouseMode: state = .mouseMode
            case .lost: state = .disconnected
            }
        }
    }

    func observe(_ body: @escaping () -> Void) { observers.append(body) }
    private func notify() { observers.forEach { $0() } }

    // MARK: Starting and stopping

    private var retryTimer: Timer?
    private var healthTimer: Timer?
    private var attempting = false

    var isPaused: Bool { state == .paused }

    func start() {
        state = .starting
        attempt()
    }

    /// Hand the pad back to mouse mode without quitting.
    func pause() {
        stop()
        state = .paused
    }

    /// Put the pad back in mouse mode and wait until it is. Skipping this
    /// leaves it in multitouch with nothing decoding it: no cursor at all.
    func stop() {
        retryTimer?.invalidate()
        retryTimer = nil
        healthTimer?.invalidate()
        healthTimer = nil
        attempting = false
        driver.stop()
    }

    /// Only the part of `stop` that matters to a dying process. Any thread.
    func stopAfterCrash() { driver.stop() }

    private func attempt() {
        guard !attempting else { return }
        attempting = true
        driver.start(tuning: tuning) { [weak self] error in
            guard let self else { return }
            attempting = false
            guard let error else {
                retryTimer?.invalidate()
                retryTimer = nil
                state = .live
                startHealthReporting()
                return
            }
            switch error {
            case DriverError.accessibilityDenied: state = .needsAccessibility
            case DriverError.inputMonitoringDenied: state = .needsInputMonitoring
            case DriverError.deviceNotFound: state = .notFound
            case DriverError.alreadyRunning: state = .anotherDriver
            default:
                let reason = "\(error)"
                if state != .failed(reason) {
                    PadController.log.error("driver failed to start: \(reason, privacy: .public)")
                }
                state = .failed(reason)
            }
            scheduleRetry()
        }
    }

    /// Every failure is something the user can fix — plug the board in, grant a
    /// permission, quit the other copy — so keep trying rather than making them
    /// relaunch.
    private func scheduleRetry() {
        guard retryTimer == nil else { return }
        let timer = Timer(timeInterval: 3, repeats: true) { [weak self] _ in self?.attempt() }
        // Common modes, or an open menu holds up the retry.
        RunLoop.main.add(timer, forMode: .common)
        retryTimer = timer
    }

    // MARK: Tuning

    /// Takes effect immediately, before anything is written to disk.
    func apply(_ tuning: Tuning) {
        self.tuning = tuning
        driver.apply(tuning)
    }

    var motion: TouchDriver.Motion { driver.motion }

    // MARK: Health

    private var worstGap = 0.0
    private var worstGapAt = Date.distantPast
    private var worstHandler = 0.0
    private var worstHandlerAt = Date.distantPast

    /// Report the frame rate the driver is actually seeing, once a second.
    ///
    /// "Scrolling lags" has two different causes — frames not arriving, or us
    /// not keeping up with them — and they are indistinguishable by hand.
    private func startHealthReporting() {
        guard healthTimer == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            self?.driver.health { health in
                // Checked on arrival: `health` keeps a couple of seconds of
                // frames, so just after a disconnect it still reads fine.
                guard let self, let health, self.state == .live else { return }
                self.reportHealth(health)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        healthTimer = timer
    }

    private func reportHealth(_ health: TouchDriver.Health) {
        // Hold the worst reading for half a minute. The lag being chased
        // happens while the panel is behind something else, so a value that
        // only survives 1.5 seconds is gone before it can be read.
        let now = Date()
        if health.worstGapMs > worstGap || now.timeIntervalSince(worstGapAt) > 30 {
            worstGap = health.worstGapMs
            worstGapAt = now
        }
        if health.worstHandlerMs > worstHandler || now.timeIntervalSince(worstHandlerAt) > 30 {
            worstHandler = health.worstHandlerMs
            worstHandlerAt = now
        }

        let rate = String(format: "%.0f Hz", health.reportRateHz)
        let budget = 1000 / max(health.reportRateHz, 1)
        if worstGap > 3 * budget {
            healthNote = (String(format: "Trackpad live · %@ · frames late by %.0f ms",
                                 rate, worstGap), .systemOrange)
        } else if worstHandler > budget / 2 {
            healthNote = (String(format: "Trackpad live · %@ · handler %.1f ms",
                                 rate, worstHandler), .systemOrange)
        } else {
            healthNote = ("Trackpad live · \(rate)", .systemGreen)
        }
        notify()
    }
}
