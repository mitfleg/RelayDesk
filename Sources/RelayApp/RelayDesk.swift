import AppKit
import SwiftUI
import RelayCore

@main
enum RelayDesk {
    @MainActor static func main() {
        if let status = Askpass.handleInvocation() { exit(status) }
        let args = CommandLine.arguments
        if let flag = args.dropFirst().first, ["--check-plus", "--check-private", "--check-saved-ssh"].contains(flag) {
            // Never put credentials in the process list, error output or JSON result.
            let useBrowser = args.count == 3 && args[2] == "--browser"
            guard args.count == 2 || useBrowser, let line = readLine(), line.utf8.count <= 8192 else { exit(2) }
            var browser: PlusProbe.BrowserCheck?
            if useBrowser {
                guard #available(macOS 14, *) else { exit(2) }
                browser = { port, ip in
                    MainActor.assumeIsolated { ClaudeWindow.check(port: port, expectedIP: ip) }
                }
            }
            let report = flag == "--check-saved-ssh"
                ? PlusProbe.checkSavedSSH(id: line, browser: browser)
                : PlusProbe.check(line, requireServerIP: flag == "--check-private", browser: browser)
            guard let data = try? JSONEncoder().encode(report) else { exit(2) }
            FileHandle.standardOutput.write(data)
            exit(0)
        }
        if args.dropFirst().first == PauseWorker.flag { PauseWorker.run() }
        if args.dropFirst().first == ProtectedCommandRunner.runFlag {
            exit(ProtectedCommandRunner.run(Array(args.dropFirst(2)), appExecutable: Bundle.main.executablePath ?? args[0]))
        }
        if args.dropFirst().first == ProtectedCommandRunner.statusFlag {
            exit(ProtectedCommandRunner.status(Array(args.dropFirst(2))))
        }
        if args.dropFirst().first == ProtectedClaude.cliFlag ||
            args.dropFirst().first == ProtectedClaude.isolatedFlag ||
            args.dropFirst().first == ProtectedClaude.isolatedAgentFlag {
            do {
                if args[1] == ProtectedClaude.isolatedFlag || args[1] == ProtectedClaude.isolatedAgentFlag {
                    try ProtectedClaude.isolated(Array(args.dropFirst(2)), appExecutable: Bundle.main.executablePath ?? args[0])
                }
                try ProtectedClaude.runCLI(Array(args.dropFirst(2)), appExecutable: Bundle.main.executablePath ?? args[0])
            } catch {
                FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                exit(1)
            }
        }
        if args.dropFirst().first == ProtectedGemini.acpFlag {
            do { try ProtectedGemini.runACP(Array(args.dropFirst(2))) }
            catch {
                FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                exit(1)
            }
        }
        if args.dropFirst().first == ProtectedGemini.desktopFlag {
            launchDesktopWrapper(title: "Antigravity через RelayDesk") {
                try await ProtectedGemini.openDesktop()
            }
        }
        if args.dropFirst().first == ProtectedGemini.bbDesktopFlag {
            launchDesktopWrapper(title: "BB через RelayDesk") {
                try await ProtectedGemini.openBB()
            }
        }
        if args.dropFirst().first == ProtectedGemini.claudeDesktopFlag {
            launchDesktopWrapper(title: "Claude через RelayDesk") {
                try await ProtectedGemini.openClaude()
            }
        }
        let app = NSApplication.shared
        if let i = args.firstIndex(of: "--render-previews"), args.indices.contains(i + 1) {
            do { try Previews.render(to: URL(fileURLWithPath: args[i + 1])); exit(0) }
            catch { FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8)); exit(1) }
        }
        #if DEBUG
        if args.count == 4, args[1] == "--check-password-fixture", let port = Int(args[2]) {
            do {
                let secret = readLine() ?? ""
                try PasswordFixture.check(port: port, pin: args[3], password: secret)
                print("SSH_ASKPASS_OK")
                exit(0)
            } catch { print(error.localizedDescription); exit(1) }
        }
        #endif
        if args.contains("--check-migration") {
            do {
                let store = ProfileStore()
                let db = try store.load(persistMigration: false)
                if args.contains("--profiles-only") {
                    print("profiles=\(db.servers.count) imported_tunnel=\(db.legacyTunnel == true)")
                    exit(0)
                }
                let snap = Monitor.measure(db, store.paths)
                print("profiles=\(db.servers.count) imported_tunnel=\(db.legacyTunnel == true) health=\(snap.health.rawValue) egress_verified=\(snap.probe.ip != nil) pac_running=\(snap.routes.pacService) pac_effective=\(snap.routes.pacEffective) code_configured=\(snap.routes.codeConfigured)")
                exit(snap.health == .connected ? 0 : 1)
            } catch { print("Migration check failed: \(error.localizedDescription)"); exit(1) }
        }
        let fixture = Bundle.main.object(forInfoDictionaryKey: "RelayDeskLocalPreview") as? Bool == true
        let demo = fixture || args.contains("--demo")
        let lock: InstanceLock?
        do { lock = demo ? nil : try InstanceLock(paths: Paths()) }
        catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(1)
        }
        let delegate = Delegate(demo: demo, startWithSetup: fixture || (demo && args.contains("--setup")))
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime((delegate, lock)) { app.run() }
    }

    private static func launchDesktopWrapper(title: String, open: @escaping @MainActor () async throws -> Void) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        Task { @MainActor in
            do { try await open(); exit(0) }
            catch {
                let alert = NSAlert()
                alert.messageText = title
                alert.informativeText = error.localizedDescription
                alert.runModal()
                exit(1)
            }
        }
        app.run()
        exit(0)
    }
}

@MainActor
final class Delegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let session: Session
    private let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let panel = StatusPanel()
    private var workspace: NSWindow?
    private var setupWindow: NSWindow?
    private var setup: Setup?
    private var launchPanel: DispatchWorkItem?
    private let startWithSetup: Bool
    private var accountRequested = false

    init(demo: Bool, startWithSetup: Bool) {
        self.startWithSetup = startWithSetup
        session = Session(demo: demo)
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        Updates.shared.start(session)
        makeMenu()
        let dashboard = NSHostingController(rootView: Dashboard(model: session,
            show: { [weak self] in self?.show($0) },
            addServer: { [weak self] in self?.showSetup(nil, service: $0) },
            dismiss: { [weak self] in self?.panel.dismiss() }))
        dashboard.sizingOptions = []
        panel.contentViewController = dashboard
        status.button?.target = self
        status.button?.action = #selector(toggle)
        status.button?.setAccessibilityLabel("Статус RelayDesk")
        if session.demo {
            status.length = NSStatusItem.variableLength
            status.button?.imagePosition = .imageLeading
            status.button?.title = " Демо"
        }
        session.styleChanged = { [weak self] in self?.applyTheme() }
        session.statusChanged = { [weak self] in self?.updateIcon() }
        applyTheme()
        if !session.demo { Askpass.cleanup() }
        session.start()
        if session.demo && Bundle.main.object(forInfoDictionaryKey: "RelayDeskPreviewOverview") as? Bool == true {
            show(.overview)
        }
        else if startWithSetup { showSetup(nil) }
        else if accountRequested || CommandLine.arguments.contains("--account") { show(.account) }
        else {
            let launch = NSAppleEventManager.shared().currentAppleEvent
            let source = launch?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
            if source != AEKeyword(keyAELaunchedAsLogInItem) && source != AEKeyword(keyAELaunchedAsServiceItem) {
                // AppKit publishes the status item's screen coordinates after launch.
                let open = DispatchWorkItem { [weak self] in self?.showDashboard() }
                launchPanel = open
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: open)
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard !session.demo, urls.count == 1, urls.first?.absoluteString == "relaydesk://account" else { return }
        accountRequested = true
        launchPanel?.cancel()
        if panel.contentViewController != nil { show(.account) }
    }

    private func makeMenu() {
        let menu = NSMenu()
        let app = NSMenuItem(title: "RelayDesk", action: nil, keyEquivalent: "")
        let entries = NSMenu(title: "RelayDesk")
        let about = entries.addItem(withTitle: "О RelayDesk", action: #selector(showAbout), keyEquivalent: "")
        about.target = self
        if Updates.shared.enabled {
            let check = entries.addItem(withTitle: "Проверить обновления…", action: #selector(Updates.check), keyEquivalent: "")
            check.target = Updates.shared
        }
        let prefs = entries.addItem(withTitle: "Настройки…", action: #selector(showSettings), keyEquivalent: ",")
        prefs.target = self
        entries.addItem(.separator())
        let quit = entries.addItem(withTitle: session.demo ? "Закрыть демоверсию" : "Выключить прокси и выйти",
                                   action: #selector(powerOff), keyEquivalent: "q")
        quit.target = self
        app.submenu = entries; menu.addItem(app)

        let editRoot = NSMenuItem(title: "Правка", action: nil, keyEquivalent: "")
        let edit = NSMenu(title: "Правка")
        for (name, selector, key) in [
            ("Отменить", "undo:", "z"), ("Повторить", "redo:", "Z"), ("Вырезать", "cut:", "x"),
            ("Скопировать", "copy:", "c"), ("Вставить", "paste:", "v"), ("Выделить всё", "selectAll:", "a")
        ] {
            edit.addItem(withTitle: name, action: NSSelectorFromString(selector), keyEquivalent: key)
        }
        editRoot.submenu = edit; menu.addItem(editRoot)
        let windowRoot = NSMenuItem(title: "Окно", action: nil, keyEquivalent: "")
        let windows = NSMenu(title: "Окно")
        windows.addItem(withTitle: "Закрыть окно", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowRoot.submenu = windows; menu.addItem(windowRoot)
        NSApp.mainMenu = menu
    }

    private func applyTheme() {
        NSApp.appearance = session.theme.appearance
        workspace?.appearance = session.theme.appearance
        setupWindow?.appearance = session.theme.appearance
        panel.appearance = session.theme.appearance
        updateIcon()
    }

    private func updateIcon() {
        let s = session.overallHealth
        let notice = session.protectionNotice
        let title = notice?.title ?? s.title
        let colors: [Health: NSColor] = [
            .connected: NSColor(srgbRed: 0.24, green: 0.73, blue: 0.46, alpha: 1),
            .degraded: NSColor(srgbRed: 0.92, green: 0.59, blue: 0.21, alpha: 1),
            .reconnecting: NSColor(srgbRed: 0.92, green: 0.59, blue: 0.21, alpha: 1),
            .disconnected: NSColor(srgbRed: 0.91, green: 0.36, blue: 0.31, alpha: 1),
            .checking: .systemGray, .idle: .systemGray, .paused: .systemGray
        ]
        let color: NSColor
        if let notice {
            color = notice == .checking ? .systemOrange : .systemRed
        } else {
            color = colors[s] ?? .systemGray
        }
        let symbol = NSImage(systemSymbolName: notice == nil ? s.icon : "exclamationmark.shield.fill", accessibilityDescription: title)?
            .withSymbolConfiguration(.init(pointSize: 16, weight: .medium))
        let image = NSImage(size: NSSize(width: 19, height: 19), flipped: false) { _ in
            let rect = NSRect(x: 1, y: 1, width: 17, height: 17)
            symbol?.draw(in: rect)
            color.setFill()
            rect.fill(using: .sourceAtop)
            return true
        }
        image.isTemplate = false
        status.button?.image = image
        status.button?.toolTip = "RelayDesk — \(title)"
        status.button?.setAccessibilityValue(title)
    }

    @objc private func toggle() {
        launchPanel?.cancel()
        if panel.isVisible { panel.dismiss(); return }
        showDashboard(pointer: NSEvent.mouseLocation)
    }
    private func showDashboard(pointer: NSPoint? = nil) {
        launchPanel?.cancel()
        launchPanel = nil
        guard let button = status.button else { return }
        panel.show(below: button, pointer: pointer)
        session.refresh()
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let setupWindow { present(setupWindow) }
        else if let workspace { present(workspace) }
        else { showDashboard() }
        return false
    }
    @objc private func showSettings() { show(.settings) }
    @objc private func showAbout() { show(.about) }
    @objc private func powerOff() {
        guard session.activity == nil else { return }
        if !session.demo && !session.suspended && !session.assigned.isEmpty {
            panel.dismiss()
            let alert = NSAlert()
            alert.messageText = RelayPrompt.quit.title
            alert.informativeText = "Все SSH-туннели остановятся. Текущие запросы могут прерваться."
            alert.addButton(withTitle: "Отмена")
            alert.addButton(withTitle: RelayPrompt.quit.action)
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        session.powerOffAndQuit()
    }
    func applicationDidBecomeActive(_ notification: Notification) { session.refreshNotificationAccess() }

    private func show(_ selected: Page) {
        launchPanel?.cancel()
        panel.dismiss()
        if let workspace {
            // Replace the root so a menu command changes the visible screen immediately.
            workspace.contentViewController = workspaceController(selected)
            present(workspace)
            return
        }
        let window = makeWindow(title: "RelayDesk", width: 1060, height: 720, controller: workspaceController(selected))
        window.contentMinSize = NSSize(width: 860, height: 550)
        window.center()
        workspace = window
        present(window)
    }

    private func workspaceController(_ page: Page) -> NSHostingController<Workspace> {
        NSHostingController(rootView: Workspace(model: session, page: page, setup: { [weak self] in
            self?.showSetup($0, service: $1)
        }))
    }

    private func showSetup(_ profile: Profile?, service: ProxyService? = nil) {
        launchPanel?.cancel()
        panel.dismiss()
        if let setupWindow {
            if self.setup?.waiting == true {
                present(setupWindow)
                return
            }
            if self.setup?.original?.id == profile?.id {
                present(setupWindow)
                return
            }
            let updated = Setup(session: session, profile: profile, service: service)
            self.setup = updated
            setupWindow.title = profile == nil ? "Добавление сервера — RelayDesk" : "Редактирование сервера — RelayDesk"
            setupWindow.contentViewController = NSHostingController(rootView: SetupView(model: updated, close: { [weak self] in
                self?.setupWindow?.performClose(nil)
            }))
            present(setupWindow)
            return
        }
        let setup = Setup(session: session, profile: profile, service: service)
        self.setup = setup
        let controller = NSHostingController(rootView: SetupView(model: setup, close: { [weak self] in self?.setupWindow?.performClose(nil) }))
        let window = makeWindow(title: profile == nil ? "Добавление сервера — RelayDesk" : "Редактирование сервера — RelayDesk",
                                width: 630, height: 720, controller: controller)
        window.contentMinSize = NSSize(width: 575, height: 560)
        setupWindow = window
        present(window)
    }

    private func makeWindow(title: String, width: CGFloat, height: CGFloat, controller: NSViewController) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.title = title
        window.contentViewController = controller
        window.setContentSize(NSSize(width: width, height: height))
        window.contentMinSize = NSSize(width: width - 30, height: height - 35)
        window.appearance = session.theme.appearance
        window.delegate = self
        window.center()
        return window
    }

    private func present(_ window: NSWindow) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool { sender !== setupWindow || setup?.waiting != true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        session.activity == nil || session.demo ? .terminateNow : .terminateCancel
    }
    func applicationWillTerminate(_ notification: Notification) {
        session.stop()
    }
    func windowWillClose(_ notification: Notification) {
        guard let w = notification.object as? NSWindow else { return }
        if w === workspace { workspace = nil }
        if w === setupWindow { setup?.goBack(); setup = nil; setupWindow = nil }
        if workspace == nil && setupWindow == nil { NSApp.setActivationPolicy(.accessory) }
    }
}
