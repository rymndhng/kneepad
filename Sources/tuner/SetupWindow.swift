import AppKit

/// Walks through the two permissions, showing each one's status as it changes.
final class SetupWindow: NSObject, NSWindowDelegate {
    let window: NSWindow
    var onClose: (() -> Void)?

    private let pad: PadController
    private let relaunch: () -> Void
    private var rows: [PermissionRow] = []
    private let summary = NSTextField(wrappingLabelWithString: "")
    private let relaunchButton = NSButton(title: "Relaunch Kneepad", target: nil, action: nil)
    private let doneButton = NSButton(title: "Done", target: nil, action: nil)
    private var timer: Timer?

    init(pad: PadController, relaunch: @escaping () -> Void) {
        self.pad = pad
        self.relaunch = relaunch
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        window.title = "Set up Kneepad"
        window.isReleasedWhenClosed = false
        window.delegate = self

        let intro = NSTextField(wrappingLabelWithString:
            "Kneepad needs two permissions from macOS to run your trackpad.")
        intro.font = .systemFont(ofSize: 13)
        summary.font = .systemFont(ofSize: 12)
        summary.textColor = .secondaryLabelColor

        rows = [
            PermissionRow(.inputMonitoring, title: "Input Monitoring",
                          help: "To read your fingers on the pad. "
                              + "Relaunch Kneepad after you turn it on."),
            PermissionRow(.accessibility, title: "Accessibility",
                          help: "To move the pointer, click and scroll. "
                              + "Takes effect right away."),
        ]

        relaunchButton.target = self
        relaunchButton.action = #selector(relaunchClicked)
        doneButton.target = self
        doneButton.action = #selector(doneClicked)
        doneButton.keyEquivalent = "\r"
        let buttons = NSStackView(views: [NSView(), relaunchButton, doneButton])

        let root = NSStackView(views: [intro] + rows + [summary, buttons])
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 18
        root.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        for view in root.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -40).isActive = true
        }
        root.widthAnchor.constraint(equalToConstant: 500).isActive = true
        window.contentView = root
        pad.observe { [weak self] in self?.refresh() }
        refresh()
    }

    func show() {
        refresh()
        if !window.isVisible {
            window.setContentSize(window.contentView?.fittingSize ?? window.frame.size)
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
        guard timer == nil else { return }
        // Nothing announces a grant, so look for it while the window is open.
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func refresh() {
        // A running driver has proved both, whatever the checks say.
        let proven = pad.state == .live
        for row in rows { row.setGranted(proven || row.permission.isGranted) }

        let ready = rows.allSatisfy(\.isGranted)
        if ready && !pad.state.needsPermission {
            summary.stringValue = "Permissions are set. \(pad.state.text)."
        } else if ready {
            summary.stringValue = "Permissions are on. Relaunch Kneepad to finish."
        } else {
            summary.stringValue = "If a switch is already on in System Settings but not "
                + "shown here, relaunch Kneepad."
        }
        // `swift run` has no bundle to reopen.
        relaunchButton.isHidden = !AppDelegate.isBundled || proven
    }

    @objc private func relaunchClicked() { relaunch() }
    @objc private func doneClicked() { window.close() }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
        onClose?()
    }
}

private final class PermissionRow: NSStackView {
    let permission: Permission
    private(set) var isGranted = false
    private let icon = NSImageView()
    private let button = NSButton(title: "Allow…", target: nil, action: nil)
    private var asked = false

    init(_ permission: Permission, title: String, help: String) {
        self.permission = permission
        super.init(frame: .zero)

        let name = NSTextField(labelWithString: title)
        name.font = .systemFont(ofSize: 13, weight: .semibold)
        let caption = NSTextField(wrappingLabelWithString: help)
        caption.font = .systemFont(ofSize: 11)
        caption.textColor = .secondaryLabelColor
        caption.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let text = NSStackView(views: [name, caption])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        text.setHuggingPriority(.defaultLow, for: .horizontal)

        icon.symbolConfiguration = .init(pointSize: 20, weight: .regular)
        icon.widthAnchor.constraint(equalToConstant: 28).isActive = true
        button.target = self
        button.action = #selector(clicked)
        button.setAccessibilityLabel("Allow \(title)")
        button.setContentHuggingPriority(.required, for: .horizontal)

        orientation = .horizontal
        alignment = .centerY
        spacing = 12
        for view in [icon, text, button] { addArrangedSubview(view) }
        // Lines the buttons up whatever the length of the text beside them.
        button.trailingAnchor.constraint(equalTo: trailingAnchor).isActive = true
        setGranted(false)
    }

    required init?(coder: NSCoder) { fatalError() }

    func setGranted(_ granted: Bool) {
        isGranted = granted
        icon.image = NSImage(systemSymbolName: granted ? "checkmark.circle.fill" : "circle.dashed",
                             accessibilityDescription: granted ? "Allowed" : "Not allowed yet")
        icon.contentTintColor = granted ? .systemGreen : .secondaryLabelColor
        button.isHidden = granted
    }

    /// The first click asks macOS to prompt, which has its own button to System
    /// Settings. macOS may not prompt twice, so later clicks go there directly.
    @objc private func clicked() {
        if asked { permission.openSettings() } else { permission.request() }
        asked = true
        button.title = "Open Settings…"
    }
}
