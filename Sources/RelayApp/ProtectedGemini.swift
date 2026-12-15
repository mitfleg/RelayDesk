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
    }

    static func verifiedContext(for service: ProxyService = .antigravity) throws -> (proxy: String, profiles: Profiles) {
        let db = try ProfileStore().load()
        guard let active = db.active(for: service), let expected = active.egressIP, InputRules.ip(expected) else {
            throw RelayError("Для \(service.title) выберите VPS с подтверждённым исходящим IP.")
        }
        let snap: Snapshot
        switch service {
        case .antigravity: snap = Monitor.measureGemini(db)
        case .bb: snap = Monitor.measureBB(db)
        case .claude: snap = Monitor.measure(db, Paths())
        }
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
        let (proxy, profiles) = try verifiedContext(for: .antigravity)
        guard FileManager.default.isExecutableFile(atPath: sandbox), let agy = findCLI() else {
            throw RelayError("Не найден Antigravity CLI или sandbox-exec. Проверьте установку agy.")
        }
        let policy = "(version 1)(allow default)(deny network-outbound)" +
            "(allow network-outbound (remote tcp \"localhost:\(Ports.gemini)\"))"
        let env = ClientLaunchConfig.environment(for: .antigravity, proxyURL: proxy,
                                                 profiles: profiles, includeLocalhostBypass: true)
        for (key, value) in env { setenv(key, value, 1) }
        let args = [sandbox, "-p", policy, agy] + (arguments.isEmpty ? ["acp"] : arguments)
        var pointers = args.map { strdup($0) }
        pointers.append(nil)
        let failed = pointers.withUnsafeMutableBufferPointer { execv(sandbox, $0.baseAddress!) }
        pointers.forEach { free($0) }
        throw RelayError("macOS не запустила защищённый agy (\(failed)).")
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
        let (verifiedProxy, profiles) = try verifiedContext(for: service)
        let proxy = proxyOverride ?? verifiedProxy
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            throw RelayError("\(appName) не установлен.")
        }
        let marker = Paths().root.appendingPathComponent(markerFile)
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        if !running.isEmpty {
            let record = try? JSONDecoder().decode(DesktopMarker.self, from: Data(contentsOf: marker))
            if let protected = running.first(where: {
                $0.processIdentifier == record?.pid && $0.launchDate == record?.launchedAt
            }) {
                protected.activate(options: [.activateAllWindows])
                return
            }
            throw RelayError("Закройте уже запущенный \(appName) и откройте его через RelayDesk.")
        }
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.environment = ClientLaunchConfig.environment(for: service, proxyURL: proxy,
                                                            profiles: profiles, includeLocalhostBypass: true)
        config.arguments = ClientLaunchConfig.electronArguments(for: service, proxyURL: proxy, profiles: profiles)
        let launched = try await NSWorkspace.shared.openApplication(at: appURL, configuration: config)
        if let launchedAt = launched.launchDate {
            try Run.atomic(JSONEncoder().encode(DesktopMarker(pid: launched.processIdentifier, launchedAt: launchedAt)),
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
