import AppKit
import Darwin
import Foundation
import RelayCore

enum ProtectedGemini {
    static let acpFlag = "--protected-gemini-acp"
    static let desktopFlag = "--open-antigravity"
    private static let sandbox = "/usr/bin/sandbox-exec"
    private struct DesktopMarker: Codable {
        let pid: Int32
        let launchedAt: Date
    }

    static func verifiedProxy() throws -> String {
        let db = try ProfileStore().load()
        guard let expected = db.gemini?.egressIP, InputRules.ip(expected) else {
            throw RelayError("Для Gemini выберите VPS с подтверждённым исходящим IP.")
        }
        let snap = Monitor.measureGemini(db)
        guard snap.health == .connected, GuardVerdict.check(snap, expectedIP: expected) == .allowed else {
            throw RelayError("Маршрут Gemini не подтвердил IP выбранного VPS. Запуск остановлен.")
        }
        return Ports.geminiProxy
    }

    static func runACP(_ arguments: [String]) throws -> Never {
        guard arguments.isEmpty || arguments.first == "acp" else {
            throw RelayError("Защищённый запуск предназначен для agy acp.")
        }
        let proxy = try verifiedProxy()
        guard FileManager.default.isExecutableFile(atPath: sandbox), let agy = findCLI() else {
            throw RelayError("Не найден Antigravity CLI или sandbox-exec. Проверьте установку agy.")
        }
        let policy = "(version 1)(allow default)(deny network-outbound)" +
            "(allow network-outbound (remote tcp \"localhost:\(Ports.gemini)\"))"
        for (key, value) in variables(proxy) { setenv(key, value, 1) }
        let args = [sandbox, "-p", policy, agy] + (arguments.isEmpty ? ["acp"] : arguments)
        var pointers = args.map { strdup($0) }
        pointers.append(nil)
        let failed = pointers.withUnsafeMutableBufferPointer { execv(sandbox, $0.baseAddress!) }
        pointers.forEach { free($0) }
        throw RelayError("macOS не запустила защищённый agy (\(failed)).")
    }

    @MainActor static func openDesktop() async throws {
        let proxy = try verifiedProxy()
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.antigravity") else {
            throw RelayError("Antigravity не установлен.")
        }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.antigravity")
        if !running.isEmpty {
            let marker = Paths().root.appendingPathComponent("antigravity-launch.pid")
            let record = try? JSONDecoder().decode(DesktopMarker.self, from: Data(contentsOf: marker))
            if let protected = running.first(where: {
                $0.processIdentifier == record?.pid && $0.launchDate == record?.launchedAt
            }) {
                protected.activate(options: [.activateAllWindows])
                return
            }
            throw RelayError("Закройте уже запущенный Antigravity и откройте его через значок RelayDesk.")
        }
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.environment = variables(proxy)
        config.arguments = ["--proxy-server=\(proxy)", "--disable-quic"]
        let launched = try await NSWorkspace.shared.openApplication(at: appURL, configuration: config)
        let marker = Paths().root.appendingPathComponent("antigravity-launch.pid")
        if let launchedAt = launched.launchDate {
            try Run.atomic(JSONEncoder().encode(DesktopMarker(pid: launched.processIdentifier, launchedAt: launchedAt)),
                           at: marker)
        }
    }

    private static func variables(_ proxy: String) -> [String: String] {
        var values: [String: String] = [:]
        for key in ["HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "http_proxy", "https_proxy", "all_proxy"] {
            values[key] = proxy
        }
        values["NO_PROXY"] = ""
        values["no_proxy"] = ""
        return values
    }

    private static func findCLI() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let preferred = home.appendingPathComponent(".local/bin/agy").path
        if FileManager.default.isExecutableFile(atPath: preferred) { return preferred }
        for folder in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
            let candidate = URL(fileURLWithPath: String(folder)).appendingPathComponent("agy").path
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }
}
