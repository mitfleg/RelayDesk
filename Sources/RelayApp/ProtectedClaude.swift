import Darwin
import Foundation
import RelayCore

enum ProtectedClaude {
    static let cliFlag = "--protected-claude-code"
    static let sandbox = "/usr/bin/sandbox-exec"

    static func command(executable: String) -> String { "\(Run.quote(executable)) \(cliFlag)" }

    static func runCLI(_ arguments: [String], appExecutable: String) throws -> Never {
        let endpoint = try GuardEndpoint.load(Paths(), executable: appExecutable)
        guard FileManager.default.isExecutableFile(atPath: sandbox) else {
            throw RelayError("В этой версии macOS защищённый запуск недоступен.")
        }
        guard let claude = findCLI() else {
            throw RelayError("Не найден Claude Code. Установите его для терминала или откройте вкладку Code в Claude Desktop, чтобы загрузить встроенную версию.")
        }
        guard !arguments.contains(where: { $0 == "--settings" || $0.hasPrefix("--settings=") }) else {
            throw RelayError("Запустите без --settings. RelayDesk передаёт настройки прокси для защищённой сессии.")
        }
        guard endpoint.verifyRoute() else {
            throw RelayError("Claude Code заблокирован. RelayDesk не подтвердил разрешённый исходящий IP.")
        }

        let profiles = (try? ProfileStore().load()) ?? Profiles()
        let variables = proxyVariables(endpoint, profiles: profiles)
        let data = try JSONSerialization.data(withJSONObject: ["env": variables], options: [.sortedKeys])
        let settings = String(decoding: data, as: UTF8.self)
        for (name, value) in variables { setenv(name, value, 1) }
        let args = [sandbox, "-p", endpoint.sandboxProfile, claude, "--settings", settings] + arguments
        var pointers = args.map { strdup($0) }
        pointers.append(nil)
        let failed = pointers.withUnsafeMutableBufferPointer { execv(sandbox, $0.baseAddress!) }
        pointers.forEach { free($0) }
        throw RelayError("macOS не запустила защищённый Claude Code (\(failed)).")
    }

    static func proxyVariables(_ endpoint: GuardEndpoint, profiles: Profiles = Profiles()) -> [String: String] {
        ClientLaunchConfig.environment(for: .claude, proxyURL: endpoint.proxyURL,
                                       profiles: profiles, includeLocalhostBypass: false)
    }

    private static func findCLI() -> String? {
        let paths = ProcessInfo.processInfo.environment["PATH"]?.split(separator: ":") ?? []
        if let executable = paths.lazy.map({ URL(fileURLWithPath: String($0)).appendingPathComponent("claude").path })
            .first(where: { FileManager.default.isExecutableFile(atPath: $0) }) { return executable }
        let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Claude/claude-code")
        let versions = directories(in: base).filter { $0.lastPathComponent.first?.isNumber == true }
            .sorted { $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedDescending }
        for version in versions {
            for install in directories(in: version) {
                let app = install.appendingPathComponent("claude.app")
                let binary = app.appendingPathComponent("Contents/MacOS/claude").path
                if FileManager.default.isExecutableFile(atPath: binary), ClaudeSignature.isCode(at: app) { return binary }
            }
        }
        return nil
    }

    private static func directories(in folder: URL) -> [URL] {
        let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                                                options: [.skipsHiddenFiles])
        return (files ?? []).filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    }
}
