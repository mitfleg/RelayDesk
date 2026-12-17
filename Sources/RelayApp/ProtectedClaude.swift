import Darwin
import Foundation
import RelayCore

enum ProtectedClaude {
    static let cliFlag = "--protected-claude-code"
    static let isolatedFlag = "--isolated-claude"
    static let isolatedAgentFlag = "--isolated-agent"
    static let sandbox = "/usr/bin/sandbox-exec"

    static func command(executable: String) -> String { "\(Run.quote(executable)) \(cliFlag)" }

    static func isolated(_ arguments: [String], appExecutable: String) throws -> Never {
        var gatewayOverride: UInt16?
        var offline = false
        var workspacePath: String?
        var forwarded: [String] = []
        for arg in arguments {
            if arg == "--offline" {
                offline = true
                forwarded.append(arg)
            } else if arg.hasPrefix("--gateway="), let port = UInt16(arg.dropFirst(10)), port > 0 {
                gatewayOverride = port
            } else if arg.hasPrefix("--workspace=") {
                workspacePath = String(arg.dropFirst(12))
                forwarded.append(arg)
            } else {
                forwarded.append(arg)
            }
        }
        if let workspacePath {
            _ = try IsolationManager.validateWorkspace(URL(fileURLWithPath: workspacePath))
        }
        let paths = Paths()
        let portArgument: String
        let ownerPID: String
        if offline {
            portArgument = "0"
            ownerPID = String(getpid())
        } else {
            let endpoint: GuardEndpoint
            if let gatewayOverride {
                let isolationFile = IsolationManager.endpointFile(in: paths)
                if let data = try? Data(contentsOf: isolationFile),
                   let saved = try? JSONDecoder().decode(GuardEndpoint.self, from: data),
                   saved.port == gatewayOverride {
                    try saved.verifyOwner(executable: appExecutable)
                    endpoint = saved
                } else {
                    let loaded = try AppBinding.resolve("com.anthropic.claude-code", executable: appExecutable)?.endpoint ??
                        GuardEndpoint.load(paths, executable: appExecutable)
                    guard loaded.port == gatewayOverride else {
                        throw RelayError("Запрошенный порт шлюза \(gatewayOverride) не принадлежит активному RelayDesk.")
                    }
                    endpoint = loaded
                }
            } else {
                endpoint = try AppBinding.resolve("com.anthropic.claude-code", executable: appExecutable)?.endpoint ??
                    GuardEndpoint.load(paths, executable: appExecutable)
            }
            guard endpoint.verifyRoute() else {
                throw RelayError("Проверьте установку приложения и разрешённый IP шлюза (или отключённый рубильник сети).")
            }
            portArgument = String(endpoint.port)
            ownerPID = String(endpoint.pid)
        }
        guard let script = Bundle.main.url(forResource: "launch", withExtension: "mjs", subdirectory: "isolation") else {
            throw RelayError("Встроенный модуль изоляции не найден в RelayDesk.app.")
        }
        let tools = ProcessInfo.processInfo.environment["PATH"]?.split(separator: ":") ?? []
        func binary(_ name: String) -> String? {
            tools.map { String($0) + "/" + name }.first { $0.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: $0) }
        }
        guard let node = binary("node"), binary("docker") != nil else {
            throw RelayError("Для изоляции нужны Node.js 22+ и Docker Desktop.")
        }
        let args = [node, script.path, portArgument, ownerPID] + forwarded
        var argv = args.map { strdup($0) }
        argv.append(nil)
        _ = argv.withUnsafeMutableBufferPointer { execv(node, $0.baseAddress!) }
        argv.forEach { free($0) }
        throw RelayError("Не удалось запустить изоляцию агента.")
    }

    static func runCLI(_ arguments: [String], appExecutable: String) throws -> Never {
        let binding = try AppBinding.resolve("com.anthropic.claude-code", executable: appExecutable)
        let endpoint = try binding?.endpoint ?? GuardEndpoint.load(Paths(), executable: appExecutable)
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
        let variables = proxyVariables(endpoint, profiles: profiles, service: binding?.service ?? .claude)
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

    static func proxyVariables(_ endpoint: GuardEndpoint, profiles: Profiles = Profiles(), service: ProxyService = .claude) -> [String: String] {
        ClientLaunchConfig.environment(for: service, proxyURL: endpoint.proxyURL,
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
