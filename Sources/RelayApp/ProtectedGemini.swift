import AppKit
import Darwin
import Foundation
import RelayCore

enum ProtectedGemini {
    static let acpFlag = "--protected-gemini-acp"
    static let desktopFlag = "--open-antigravity"
    static let bbDesktopFlag = "--open-bb"
    static let claudeDesktopFlag = "--open-claude"
    private static let sandbox = "/usr/bin/sandbox-exec"
    private struct DesktopMarker: Codable {
        let pid: Int32
        let launchedAt: Date
        let proxy: String?
    }

    static func verifiedContext(for service: ProxyService = .antigravity) throws -> (proxy: String, profiles: Profiles) {
        let db = try ProfileStore().load()
        guard let active = db.active(for: service), let expected = active.egressIP, InputRules.ip(expected) else {
            throw RelayError("Для \(service.title) выберите VPS с подтверждённым исходящим IP.")
        }
        let snap = Monitor.measure(service, profiles: db, paths: Paths())
        guard snap.health == .connected, GuardVerdict.check(snap, expectedIP: expected) == .allowed else {
            throw RelayError("Маршрут \(service.title) не подтвердил IP выбранного VPS. Запуск остановлен.")
        }
        return (service.proxyURL, db)
    }

    static func verifiedProxy(for service: ProxyService = .antigravity) throws -> String {
        try verifiedContext(for: service).proxy
    }

    static func runACP(_ arguments: [String]) throws -> Never {
        guard arguments.isEmpty || arguments.first == "acp" else {
            throw RelayError("Защищённый запуск предназначен для agy acp.")
        }
        guard let agy = findCLI() else {
            throw RelayError("Не найден Antigravity CLI. Проверьте установку agy.")
        }
        let appExecutable = Bundle.main.executablePath ?? CommandLine.arguments[0]
        let code = ProtectedCommandRunner.run(
            ["--service", ProxyService.antigravity.rawValue, "--quiet", "--", agy] + (arguments.isEmpty ? ["acp"] : arguments),
            appExecutable: appExecutable
        )
        exit(code)
    }

    @MainActor static func openDesktop() async throws {
        try await openDesktopApp(service: .antigravity,
                                 bundleID: "com.google.antigravity",
                                 appName: "Antigravity",
                                 markerFile: "antigravity-launch.pid")
    }

    @MainActor static func openBB() async throws {
        try await openDesktopApp(service: .bb,
                                 bundleID: "dev.bb.desktop",
                                 appName: "BB",
                                 markerFile: "bb-launch.pid")
    }

    @MainActor static func openClaude(proxyOverride: String? = nil) async throws {
        var resolvedOverride = proxyOverride
        if resolvedOverride == nil,
           ClientRouting.managed("egressProxyUrl", ClientRouting.desktop) as? String == ClientRouting.desktopURL,
           let executable = Bundle.main.executablePath,
           (try? GuardEndpoint.load(Paths(), executable: executable)) != nil {
            resolvedOverride = ClientRouting.desktopURL
        }
        try await openDesktopApp(service: .claude,
                                 bundleID: ClientRouting.desktop,
                                 appName: "Claude",
                                 markerFile: "claude-launch.pid",
                                 proxyOverride: resolvedOverride)
    }

    @MainActor private static func openDesktopApp(service: ProxyService, bundleID: String,
                                                  appName: String, markerFile: String,
                                                  proxyOverride: String? = nil) async throws {
        let binding = try AppBinding.resolve(bundleID, executable: Bundle.main.executablePath ?? "")
        let selected = binding?.service ?? service
        if selected != service && ClientRouting.managed("egressProxyUrl", bundleID) as? String == ClientRouting.desktopURL {
            throw RelayError("Прокси закреплён профилем macOS. Проверьте соответствие маршрута в «Защите».")
        }
        let (verifiedProxy, profiles) = try await Task.detached(priority: .userInitiated) {
            try verifiedContext(for: selected)
        }.value
        if let binding, !(await Task.detached(priority: .userInitiated) { binding.endpoint.verifyRoute() }.value) {
            throw RelayError("Шлюз приложения закрыт. Проверьте правило и IP в «Защите».")
        }
        let proxy = binding?.endpoint.proxyURL ?? proxyOverride ?? verifiedProxy
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            throw RelayError("\(appName) не установлен.")
        }
        let marker = Paths().root.appendingPathComponent(markerFile)
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        if !running.isEmpty {
            let record = try? JSONDecoder().decode(DesktopMarker.self, from: Data(contentsOf: marker))
            if let protected = running.first(where: {
                $0.processIdentifier == record?.pid && $0.launchDate == record?.launchedAt &&
                (record?.proxy == proxy || (binding == nil && record?.proxy == nil))
            }) {
                protected.activate(options: [.activateAllWindows])
                return
            }
            throw RelayError("Закройте уже запущенный \(appName) и откройте его через RelayDesk.")
        }
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.environment = ClientLaunchConfig.environment(for: selected, proxyURL: proxy,
                                                            profiles: profiles, includeLocalhostBypass: true)
        config.arguments = ClientLaunchConfig.electronArguments(for: selected, proxyURL: proxy, profiles: profiles)
        let launched = try await NSWorkspace.shared.openApplication(at: appURL, configuration: config)
        if let launchedAt = launched.launchDate {
            try Run.atomic(JSONEncoder().encode(DesktopMarker(pid: launched.processIdentifier, launchedAt: launchedAt, proxy: proxy)),
                           at: marker)
        }
    }

    private static func findCLI() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = [
            home.appendingPathComponent(".local/bin/agy").path,
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
        ]
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate) {
            return candidate
        }
        for folder in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
            let candidate = URL(fileURLWithPath: String(folder)).appendingPathComponent("agy").path
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }
}
