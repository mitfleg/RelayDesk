import Darwin
import Foundation
import RelayCore

enum ProtectedCommandRunner {
    static let runFlag = "--run"
    static let statusFlag = "--status"
    static let exitUnavailable: Int32 = 69
    static let exitTempFail: Int32 = 75
    private static let sandbox = "/usr/bin/sandbox-exec"

    struct RunOptions: Equatable {
        var service: ProxyService = .claude
        var ruleID: String?
        var sandboxed = true
        var quiet = ProcessInfo.processInfo.environment["RELAYDESK_QUIET"] == "1"
        var command: [String] = []
    }

    static func parseRunOptions(_ arguments: [String]) throws -> RunOptions {
        var options = RunOptions()
        var i = 0
        while i < arguments.count {
            let arg = arguments[i]
            if arg == "--" {
                options.command = Array(arguments[(i + 1)...])
                break
            }
            switch arg {
            case "--service":
                i += 1
                guard i < arguments.count, let parsed = parseService(arguments[i]) else {
                    throw RelayError("Укажите корректный сервис: claude, antigravity или bb.")
                }
                options.service = parsed
            case "--rule":
                i += 1
                guard i < arguments.count, !arguments[i].isEmpty else {
                    throw RelayError("Укажите идентификатор правила после --rule.")
                }
                options.ruleID = arguments[i]
            case "--no-sandbox":
                options.sandboxed = false
            case "--quiet", "-q":
                options.quiet = true
            default:
                if arg.hasPrefix("-") {
                    throw RelayError("Неизвестный параметр: \(arg)")
                }
                options.command = Array(arguments[i...])
                i = arguments.count
                continue
            }
            i += 1
        }
        guard !options.command.isEmpty else {
            throw RelayError("Укажите команду после --, например: relaydesk run -- claude")
        }
        return options
    }

    static func parseService(_ raw: String) -> ProxyService? {
        switch raw.lowercased() {
        case "claude": return .claude
        case "antigravity", "gemini": return .antigravity
        case "bb": return .bb
        default: return nil
        }
    }

    static func run(_ arguments: [String], appExecutable: String,
                    paths: Paths = Paths(),
                    measure: ((ProxyService, Profiles, Paths) -> Snapshot)? = nil) -> Int32 {
        let options: RunOptions
        do {
            options = try parseRunOptions(arguments)
        } catch {
            writeErr(error.localizedDescription)
            return exitUnavailable
        }

        let db: Profiles
        do {
            db = try ProfileStore(paths).load()
        } catch {
            writeErr("Не удалось прочитать профили RelayDesk: \(error.localizedDescription)")
            return exitUnavailable
        }

        guard let initialActive = db.active(for: options.service),
              let initialExpectedIP = initialActive.egressIP, InputRules.ip(initialExpectedIP) else {
            writeErr("Маршрут \(options.service.title) не настроен или не имеет подтверждённого IP.")
            return exitUnavailable
        }

        if let ruleID = options.ruleID {
            do {
                if let binding = try AppBinding.resolve(ruleID, executable: appExecutable) {
                    if binding.service != options.service || !binding.endpoint.verifyRoute() {
                        writeErr("Шлюз правила \(ruleID) заблокирован. Запуск остановлен.")
                        return exitUnavailable
                    }
                }
            } catch {
                writeErr(error.localizedDescription)
                return exitUnavailable
            }
        }

        var reusableEndpoint: GuardEndpoint?
        if let ruleID = options.ruleID,
           let binding = try? AppBinding.resolve(ruleID, executable: appExecutable),
           binding.service == options.service {
            reusableEndpoint = binding.endpoint
        } else if options.service == .claude,
                  let endpoint = try? GuardEndpoint.load(paths, executable: appExecutable) {
            guard endpoint.verifyRoute() else {
                writeErr("Шлюз защиты Claude в RelayDesk сейчас закрыт. Запуск остановлен.")
                return exitUnavailable
            }
            reusableEndpoint = endpoint
        }

        let checkRoute = measure ?? { service, profiles, paths in
            Monitor.measure(service, profiles: profiles, paths: paths)
        }
        let initialSnap = checkRoute(options.service, db, paths)
        guard GuardVerdict.check(initialSnap, expectedIP: initialExpectedIP) == .allowed else {
            writeErr("Запуск остановлен: маршрут \(options.service.title) не подтвердил ожидаемый IP.")
            return exitUnavailable
        }

        if let rule = loadRule(id: options.ruleID) {
            let proof = RouteProof(options.service, snapshot: initialSnap, expected: initialExpectedIP,
                                   online: true, since: .now, countryCode: initialActive.locale?.countryCode)
            let state = rule.evaluate(proof)
            guard state == .allowed else {
                writeErr("Запуск остановлен по правилу «\(rule.target.name)»: \(state.rawValue)")
                return exitUnavailable
            }
        }

        if options.sandboxed && !FileManager.default.isExecutableFile(atPath: sandbox) {
            writeErr("Системная песочница sandbox-exec недоступна.")
            return exitUnavailable
        }

        guard let resolvedExec = resolveExecutable(options.command[0]) else {
            writeErr("Команда не найдена: \(options.command[0])")
            return exitUnavailable
        }

        var ownedGateway: GuardGateway?
        let gatewayPort: UInt16
        if let reusableEndpoint {
            gatewayPort = reusableEndpoint.port
        } else {
            do {
                let (gw, port) = try startOwnedGateway(upstreamPort: UInt16(options.service.port))
                ownedGateway = gw
                gatewayPort = port
            } catch {
                writeErr(error.localizedDescription)
                return exitUnavailable
            }
        }
        defer { ownedGateway?.stop() }

        ownedGateway?.allow(until: .now.advanced(by: .seconds(32)))

        let proxyURL = "http://127.0.0.1:\(gatewayPort)"
        let env = ProcessInfo.processInfo.environment.merging(
            ClientLaunchConfig.environment(for: options.service, proxyURL: proxyURL,
                                           profiles: db, includeLocalhostBypass: false)
        ) { _, new in new }

        if !options.quiet {
            let country = initialActive.locale?.countryCode ?? "??"
            writeErr("RelayDesk · маршрут \(options.service.title) (\(initialActive.name), \(country)) · шлюз 127.0.0.1:\(gatewayPort)\(options.sandboxed ? " · sandbox" : "")")
        }

        let process = Process()
        if options.sandboxed {
            let policy = GuardEndpoint.sandboxProfile(port: gatewayPort)
            process.executableURL = URL(fileURLWithPath: sandbox)
            process.arguments = ["-p", policy, resolvedExec] + Array(options.command.dropFirst())
        } else {
            process.executableURL = URL(fileURLWithPath: resolvedExec)
            process.arguments = Array(options.command.dropFirst())
        }
        process.environment = env
        process.standardInput = FileHandle.standardInput
        process.standardOutput = FileHandle.standardOutput
        process.standardError = FileHandle.standardError

        do {
            try process.run()
        } catch {
            writeErr("Не удалось запустить команду: \(error.localizedDescription)")
            return exitUnavailable
        }

        var lastAllowed = ContinuousClock.now
        var killedForDrop = false
        while process.isRunning {
            Thread.sleep(forTimeInterval: 2.0)
            guard process.isRunning else { break }

            let currentDB = (try? ProfileStore(paths).load()) ?? db
            guard let active = currentDB.active(for: options.service),
                  let expectedIP = active.egressIP, InputRules.ip(expectedIP) else {
                ownedGateway?.revoke()
                killedForDrop = true
                if !options.quiet {
                    writeErr("RelayDesk: маршрут \(options.service.title) удалён или потерял IP. Немедленная остановка.")
                }
                terminateProcessTree(process, immediate: true)
                break
            }

            let snap = checkRoute(options.service, currentDB, paths)
            let verdict = GuardVerdict.check(snap, expectedIP: expectedIP)

            if verdict == .unknownIP {
                ownedGateway?.revoke()
                killedForDrop = true
                if !options.quiet {
                    writeErr("RelayDesk: зафиксирован неверный исходящий IP для \(options.service.title). Немедленная остановка.")
                }
                terminateProcessTree(process, immediate: true)
                break
            }

            if let rule = loadRule(id: options.ruleID) {
                let proof = RouteProof(options.service, snapshot: snap, expected: expectedIP,
                                       online: true, since: lastAllowed, countryCode: active.locale?.countryCode)
                let state = rule.evaluate(proof)
                if state == .rejected || state == .unlisted || state == .wrongCountry {
                    ownedGateway?.revoke()
                    killedForDrop = true
                    if !options.quiet {
                        writeErr("RelayDesk: правило «\(rule.target.name)» заблокировано (\(state.rawValue)). Немедленная остановка.")
                    }
                    terminateProcessTree(process, immediate: true)
                    break
                }
            }

            if verdict == .allowed {
                lastAllowed = .now
                ownedGateway?.allow(until: .now.advanced(by: .seconds(32)))
            } else {
                ownedGateway?.revoke()
                if lastAllowed.duration(to: .now) >= .seconds(28) {
                    killedForDrop = true
                    if !options.quiet {
                        writeErr("RelayDesk: маршрут \(options.service.title) потерян более 28 с. Останавливаем процесс.")
                    }
                    terminateProcessTree(process, immediate: false)
                    break
                }
            }
        }
        process.waitUntilExit()
        return killedForDrop ? exitTempFail : process.terminationStatus
    }

    private static func loadRule(id: String?) -> ProtectionRule? {
        guard let id,
              let data = UserDefaults.standard.data(forKey: ProtectionRule.storageKey),
              let rules = try? JSONDecoder().decode([ProtectionRule].self, from: data) else {
            return nil
        }
        return rules.first(where: { $0.id == id && $0.enabled })
    }

    private static func startOwnedGateway(upstreamPort: UInt16) throws -> (GuardGateway, UInt16) {
        let ready = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable {
            var port: UInt16?
            var message: String?
            var signaled = false
        }
        let box = Box()
        let gateway = GuardGateway(upstreamPort: upstreamPort) { event in
            switch event {
            case .ready(let port):
                if !box.signaled {
                    box.port = port
                    box.signaled = true
                    ready.signal()
                }
            case .unavailable(let error):
                if !box.signaled {
                    box.message = error
                    box.signaled = true
                    ready.signal()
                }
            case .blocked, .expired:
                break
            }
        }
        gateway.start()
        if ready.wait(timeout: .now() + .seconds(3)) == .timedOut {
            gateway.stop()
            throw RelayError("Не удалось запустить локальный защитный шлюз (тайм-аут).")
        }
        guard let port = box.port else {
            gateway.stop()
            throw RelayError(box.message ?? "Не удалось запустить локальный защитный шлюз.")
        }
        return (gateway, port)
    }

    private static func terminateProcessTree(_ process: Process, immediate: Bool) {
        let pid = process.processIdentifier
        guard pid > 0 else { return }
        let descendants = collectDescendants(of: pid)
        if immediate {
            for child in descendants { _ = Darwin.kill(child, SIGKILL) }
            _ = Darwin.kill(pid, SIGKILL)
            return
        }
        for child in descendants { _ = Darwin.kill(child, SIGTERM) }
        process.terminate()
        let grace = ProcessInfo.processInfo.systemUptime + 3
        while process.isRunning && ProcessInfo.processInfo.systemUptime < grace {
            Thread.sleep(forTimeInterval: 0.1)
        }
        if process.isRunning {
            for child in collectDescendants(of: pid) { _ = Darwin.kill(child, SIGKILL) }
            _ = Darwin.kill(pid, SIGKILL)
        }
    }

    private static func collectDescendants(of rootPID: Int32) -> [Int32] {
        var result: [Int32] = []
        var queue = [rootPID]
        while let current = queue.first {
            queue.removeFirst()
            let r = Run.call("/usr/bin/pgrep", ["-P", String(current)], timeout: 1)
            guard r.ok else { continue }
            for line in r.output.split(whereSeparator: \.isNewline) {
                if let child = Int32(line.trimmingCharacters(in: .whitespaces)), !result.contains(child) {
                    result.append(child)
                    queue.append(child)
                }
            }
        }
        return result.reversed()
    }

    static func status(_ arguments: [String]) -> Int32 {
        let json = arguments.contains("--json")
        let redact = arguments.contains("--redact") || UserDefaults.standard.bool(forKey: "screenShareMode")
        guard let db = try? ProfileStore().load() else {
            if json { print("{\"ok\":false,\"error\":\"profiles_unavailable\"}") }
            else { print("RelayDesk: профили недоступны") }
            return 1
        }
        var rows: [[String: Any]] = []
        var anyHealthy = false
        for service in ProxyService.displayOrder {
            let active = db.active(for: service)
            let snap = active != nil ? Monitor.measure(service, profiles: db, paths: Paths()) : nil
            let healthy = snap?.health == .connected
            if healthy { anyHealthy = true }
            let ipValue = redact ? "•••.•••.•••.•••" : (snap?.probe.ip ?? active?.egressIP ?? "—")
            if json {
                rows.append([
                    "service": service.rawValue,
                    "title": service.title,
                    "server": active?.name ?? "",
                    "country": active?.locale?.countryCode ?? "",
                    "health": snap?.health.rawValue ?? Health.idle.rawValue,
                    "ip": ipValue,
                    "latencyMs": snap?.probe.milliseconds as Any
                ])
            } else {
                let msText = snap?.probe.milliseconds.map { "\($0) ms" } ?? "—"
                let country = active?.locale?.countryCode ?? "—"
                print("\(service.title): \(snap?.health.rawValue ?? Health.idle.rawValue) · \(active?.name ?? "нет сервера") (\(country)) · \(ipValue) · \(msText)")
            }
        }
        if json {
            let payload: [String: Any] = ["ok": anyHealthy, "redacted": redact, "routes": rows]
            if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]),
               let text = String(data: data, encoding: .utf8) {
                print(text)
            }
        }
        return anyHealthy ? 0 : 1
    }

    private static func resolveExecutable(_ command: String) -> String? {
        if command.contains("/") {
            return FileManager.default.isExecutableFile(atPath: command) ? command : nil
        }
        let dirs = (ProcessInfo.processInfo.environment["PATH"] ?? "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin")
            .split(separator: ":")
        for dir in dirs {
            let candidate = URL(fileURLWithPath: String(dir)).appendingPathComponent(command).path
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    private static func writeErr(_ message: String) {
        let output = screenShareRedact ? PrivacyRedactor.redactFreeText(message, hidden: true) : message
        FileHandle.standardError.write(Data((output + "\n").utf8))
    }

    private static var screenShareRedact: Bool {
        UserDefaults.standard.bool(forKey: "screenShareMode")
    }
}
