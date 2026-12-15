import AppKit

@MainActor
final class StatusPanel: NSPanel {
    static let didDismiss = Notification.Name("RelayDesk.StatusPanel.didDismiss")
    private weak var statusButton: NSStatusBarButton?
    private var localEvents: Any?
    private var globalClicks: Any?
    private var spaceChange: NSObjectProtocol?

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        title = "Панель RelayDesk"
        level = .floating
        isFloatingPanel = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]
        animationBehavior = .none
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    static func placement(anchor: NSRect, visible: NSRect, preferred: NSSize) -> NSRect {
        let bounds = visible.insetBy(dx: 4, dy: 4)
        let width = min(preferred.width, bounds.width)
        let top = anchor.minY > bounds.minY + 4 ? min(anchor.minY - 4, bounds.maxY) : bounds.maxY
        let height = min(preferred.height, top - bounds.minY)
        let x = min(max(anchor.midX - width / 2, bounds.minX), bounds.maxX - width)
        return NSRect(x: x.rounded(.down), y: (top - height).rounded(.down), width: width, height: height)
    }

    private func buttonRect() -> NSRect? {
        guard let button = statusButton, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    func show(below button: NSStatusBarButton, pointer: NSPoint? = nil) {
        statusButton = button
        var anchor = buttonRect() ?? .zero
        // The status item window can refer to the primary display when the click
        // came from a copy of the menu bar on another display.
        let clickedScreen = pointer.flatMap { point in NSScreen.screens.first {
            $0.frame.contains(point) && point.y >= $0.frame.maxY - max(NSStatusBar.system.thickness, $0.safeAreaInsets.top) - 2
        } }
        guard let screen = clickedScreen ?? button.window?.screen ?? NSScreen.main else { return }
        if let clickedScreen, let pointer, !anchor.contains(pointer) {
            anchor = NSRect(x: pointer.x, y: clickedScreen.frame.maxY - NSStatusBar.system.thickness, width: 0, height: 0)
        } else if !screen.frame.intersects(anchor) {
            anchor = NSRect(x: screen.visibleFrame.maxX, y: screen.visibleFrame.maxY, width: 0, height: 0)
        }
        let preferred = NSSize(width: 452, height: 576)
        setFrame(Self.placement(anchor: anchor, visible: screen.visibleFrame, preferred: preferred), display: true)
        makeKeyAndOrderFront(nil)
        guard localEvents == nil else { return }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        localEvents = NSEvent.addLocalMonitorForEvents(matching: clicks.union(.keyDown)) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown {
                let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
                let commandW = modifiers == .command &&
                    (event.keyCode == 13 || event.charactersIgnoringModifiers?.lowercased() == "w")
                if (event.keyCode == 53 || commandW) && (self.isKeyWindow || NSApp.keyWindow == nil || event.window === self) {
                    self.dismiss()
                    return nil
                }
            } else if event.window !== self, event.window !== self.statusButton?.window {
                self.dismiss()
            }
            return event
        }
        globalClicks = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
            guard let self else { return }
            let point = NSEvent.mouseLocation
            if !(self.buttonRect()?.contains(point) ?? false) { self.dismiss() }
        }
        spaceChange = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.dismiss() } }
    }

    func dismiss() {
        if let localEvents { NSEvent.removeMonitor(localEvents); self.localEvents = nil }
        if let globalClicks { NSEvent.removeMonitor(globalClicks); self.globalClicks = nil }
        if let spaceChange { NSWorkspace.shared.notificationCenter.removeObserver(spaceChange); self.spaceChange = nil }
        if isVisible { NotificationCenter.default.post(name: Self.didDismiss, object: self) }
        orderOut(nil)
    }

    override func cancelOperation(_ sender: Any?) { dismiss() }
    override func performClose(_ sender: Any?) { dismiss() }

}
