import AppKit
import ServiceManagement

/// The menu bar item: how the pad is doing, and everything the app can do
/// without a window open.
final class StatusMenu: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let pad: PadController
    private let showTuning: () -> Void
    private let showSetup: () -> Void

    private let statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let pauseItem = NSMenuItem(title: "", action: #selector(togglePause), keyEquivalent: "")
    private let loginItem = NSMenuItem(title: "Open at Login",
                                       action: #selector(toggleLogin), keyEquivalent: "")

    init(pad: PadController, showTuning: @escaping () -> Void,
         showSetup: @escaping () -> Void) {
        self.pad = pad
        self.showTuning = showTuning
        self.showSetup = showSetup
        super.init()

        let tuning = NSMenuItem(title: "Tuning…", action: #selector(tuningClicked),
                                keyEquivalent: ",")
        let setup = NSMenuItem(title: "Permissions…", action: #selector(setupClicked),
                               keyEquivalent: "")
        let quit = NSMenuItem(title: "Quit Kneepad",
                              action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let menu = NSMenu()
        menu.delegate = self
        for entry in [statusLine, pauseItem, .separator(), tuning, setup, loginItem,
                      .separator(), quit] {
            if entry !== quit, entry.action != nil { entry.target = self }
            menu.addItem(entry)
        }
        // A login item is registered by its bundle, which `swift run` has not got.
        loginItem.isHidden = !AppDelegate.isBundled
        item.menu = menu
        pad.observe { [weak self] in self?.refresh() }
        refresh()
    }

    private func refresh() {
        statusLine.title = pad.statusText
        pauseItem.title = pad.isPaused ? "Resume" : "Pause"

        let symbol: String
        switch pad.state {
        case .needsAccessibility, .needsInputMonitoring, .failed:
            symbol = "exclamationmark.triangle"
        default:
            symbol = "hand.point.up.left"
        }
        let image = NSImage(systemSymbolName: symbol,
                            accessibilityDescription: "Kneepad: \(pad.state.text)")
        image?.isTemplate = true
        item.button?.image = image
        item.button?.toolTip = "Kneepad — \(pad.statusText)"
        // Dimmed whenever this app is not the one driving the pad.
        item.button?.appearsDisabled = pad.state != .live && !pad.state.needsPermission
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        refresh()
        // Read each time: it can also be changed in System Settings.
        switch SMAppService.mainApp.status {
        case .enabled: loginItem.state = .on
        case .requiresApproval: loginItem.state = .mixed
        default: loginItem.state = .off
        }
    }

    @objc private func togglePause() { pad.isPaused ? pad.start() : pad.pause() }
    @objc private func tuningClicked() { showTuning() }
    @objc private func setupClicked() { showSetup() }

    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            switch service.status {
            case .enabled:
                try service.unregister()
            case .requiresApproval:
                SMAppService.openSystemSettingsLoginItems()
            default:
                try service.register()
                if service.status == .requiresApproval {
                    SMAppService.openSystemSettingsLoginItems()
                }
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Could not change Open at Login"
            alert.informativeText = error.localizedDescription
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }
}
