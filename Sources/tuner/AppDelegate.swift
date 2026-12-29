import AppKit

/// Owns the app's lifetime, which is the menu bar item's rather than any
/// window's: closing the panel leaves the pad working.
final class AppDelegate: NSObject, NSApplicationDelegate {
    static let isBundled = Bundle.main.bundleURL.pathExtension == "app"

    private let pad = PadController()
    private lazy var panel = TunerController(pad: pad)
    private lazy var setup = SetupWindow(pad: pad) { [weak self] in self?.relaunch() }
    private var menu: StatusMenu?
    private var signalSources: [DispatchSourceSignal] = []
    private var offeredSetup = false
    /// A C function pointer captures nothing, so the crash handler finds the
    /// pad here.
    private static var padToRestore: PadController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // AppKit exits on SIGTERM without running applicationWillTerminate,
        // which would leave the pad in multitouch mode with nothing decoding
        // it. SIGINT is for `swift run tuner`.
        for number in [SIGTERM, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { [weak self] in
                self?.pad.stop()
                exit(0)
            }
            source.resume()
            signalSources.append(source)
        }

        restorePadOnCrash()

        menu = StatusMenu(pad: pad,
                          showTuning: { [weak self] in self?.showTuning() },
                          showSetup: { [weak self] in self?.showSetup() })
        panel.onClose = { [weak self] in self?.windowClosed() }
        setup.onClose = { [weak self] in self?.windowClosed() }

        pad.observe { [weak self] in
            guard let self, pad.state.needsPermission else { return }
            offerSetup()
        }
        pad.start()

        // With the pad unplugged nothing fails for want of Input Monitoring, so
        // a first run has to be recognised by asking.
        if !Permission.allCases.allSatisfy(\.isGranted) {
            offerSetup()
        } else if !launchedAtLogin {
            showTuning()
        }
    }

    func applicationWillTerminate(_ notification: Notification) { pad.stop() }

    /// Opening the app again is how to reach the panel if the menu bar item is
    /// hidden, for example behind the notch.
    func applicationShouldHandleReopen(_ sender: NSApplication,
                                       hasVisibleWindows: Bool) -> Bool {
        showTuning()
        return false
    }

    /// A bug anywhere in the app must not cost the user their pointer.
    ///
    /// Signals rather than an exception handler: AppKit turns some exceptions
    /// straight into a trap, and Swift runtime failures never were exceptions.
    ///
    /// Best effort. This is not async-signal-safe, but the process is lost
    /// either way: the alarm ends it if the restore hangs. Returning lets the
    /// crash carry on under the default handler, so it is still reported.
    /// Nothing here can help with `kill -9`.
    private func restorePadOnCrash() {
        AppDelegate.padToRestore = pad
        for number in [SIGABRT, SIGTRAP, SIGILL, SIGSEGV, SIGBUS, SIGFPE] {
            signal(number) { _ in
                for number in [SIGABRT, SIGTRAP, SIGILL, SIGSEGV, SIGBUS, SIGFPE] {
                    signal(number, SIG_DFL)
                }
                alarm(2)
                AppDelegate.padToRestore?.stopAfterCrash()
            }
        }
    }

    /// Whether macOS opened this as a login item, when a window would only be
    /// in the way.
    private var launchedAtLogin: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventID == kAEOpenApplication else { return false }
        return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue
            == keyAELaunchedAsLogInItem
    }

    // MARK: Windows

    /// A Dock icon and menus while a window is open, so it can be found with
    /// ⌘Tab; only the menu bar item otherwise.
    private func bringForward() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func showTuning() {
        bringForward()
        panel.show()
    }

    private func showSetup() {
        bringForward()
        setup.show()
    }

    /// Once per launch, so a permission that stays off does not reopen the
    /// window every time it is closed.
    private func offerSetup() {
        guard !offeredSetup else { return }
        offeredSetup = true
        showSetup()
    }

    private func windowClosed() {
        // The window is still visible inside windowWillClose.
        DispatchQueue.main.async { [self] in
            guard !panel.window.isVisible, !panel.window.isMiniaturized,
                  !setup.window.isVisible, !setup.window.isMiniaturized else { return }
            NSApp.setActivationPolicy(.accessory)
        }
    }

    // MARK: Relaunch

    /// Input Monitoring only takes effect in a new process.
    ///
    /// The shell waits for this process to go first: opening the bundle while
    /// it is running would only bring this copy forward.
    private func relaunch() {
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.1; done; open \"$2\"",
                           "sh", "\(ProcessInfo.processInfo.processIdentifier)",
                           Bundle.main.bundlePath]
        do {
            try shell.run()
            NSApp.terminate(nil)
        } catch {
            PadController.log.error("relaunch failed: \(error, privacy: .public)")
        }
    }
}
