import AppKit
import RelayCore

@MainActor
final class ClientProtection: ObservableObject {
    enum RoutingState { case checking, needsProfile, conflictingPolicy, ready, unavailable }
    static let profileSettingsURL = URL(string: "x-apple.systempreferences:com.apple.Profiles-Settings.extension")!
    static var profilePaneName: String {
        if #available(macOS 15, *) { return "Управление устройством" }
        return "Профили"
    }
    static var profileSettingsPath: String {
        if #available(macOS 15, *) { return "Системные настройки → Основные → Управление устройством" }
        return "Системные настройки → Конфиденциальность и безопасность → Профили"
    }

    @Published private(set) var requested: Bool
    @Published private(set) var routingState: RoutingState = .checking
    var installed: Bool { routingState == .ready }
    struct Confirmations: Codable {
        let scope: String
        var dates: [String: Date] = [:]
    }
    private struct BrowserCheck {
        let nonce: String
        var pid: pid_t?
        let started: Date
        let serviceToken: String
    }
    static let browsers = [("chrome", ClientRouting.chrome), ("safari", ClientRouting.safari)]
    @Published private(set) var confirmations: Confirmations?
    enum Attempt: Equatable {
        case opening, waiting, failed(String)
    }
    @Published private(set) var attempts: [String: Attempt] = [:]
    @Published private(set) var checkingBrowsers = false
    @Published private(set) var checkSummary: String?
    @Published private(set) var message = ""
    @Published private(set) var removing = false
    @Published private(set) var installerError: String?
    @Published private(set) var localCodeState: ClientRouting.LocalCodeState
    private let openURL: (URL) -> Bool
    private let paths: Paths
    private var monitor: Task<Void, Never>?
    private var offerInstallation = false
    private var includeLocalCode: Bool
    private var checks: [String: BrowserCheck] = [:]
    private let historyKey = "clientRouteConfirmations.v1"
    private let defaults: UserDefaults
    private let name = "clientProtectionRequested"
    private let localCodePreference = "clientProtectionIncludeLocalCode"
    var router: (() async throws -> any BrowserRouteService)?
    var domainsProvider: () -> [String] = { ClientRouting.domains }
    var browserWorkspace = BrowserWorkspace.system
    private var customProfileApplied: ((Data) -> Bool)?
    var profileApplied: (Data) -> Bool {
        get {
            if let customProfileApplied { return customProfileApplied }
            let domains = domainsProvider()
            return { key in ClientRouting.applied(publicKey: key, domains: domains) }
        }
        set { customProfileApplied = newValue }
    }
    var requirementsChanged: (() -> Void)?

    init(paths: Paths, demo: Bool, defaults: UserDefaults = .standard, openURL: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) }) {
        self.openURL = openURL
        self.paths = paths
        self.defaults = defaults
        let codeState: ClientRouting.LocalCodeState = demo ? .available : ClientRouting.localCodeState()
        localCodeState = codeState
        includeLocalCode = !demo && (defaults.object(forKey: localCodePreference) as? Bool ?? (codeState == .included))
        requested = !demo && (defaults.bool(forKey: name) ||
                              ClientRouting.managed(ClientRouting.marker, ClientRouting.appDomain) != nil)
    }

    func setRequested(_ value: Bool, includeLocalCode: Bool = false) {
        guard !removing, requested != value else { return }
        guard value || ClientRouting.localCodeState() != .legacyProfile else {
            installerError = "Сначала удалите профиль «\(ClientRouting.legacyLocalCodeProfileName)»."
            return
        }
        if value {
            guard #available(macOS 14, *) else { message = "Для защиты Safari нужна macOS 14 или новее."; return }
            installerError = nil
            requested = true
            defaults.set(true, forKey: name)
            requirementsChanged?()
            install(includeLocalCode: includeLocalCode)
        } else {
            removing = true
            stopMonitoring()
            Task {
                // Query by the exact identifier even if preference propagation is delayed.
                let id = ClientRouting.identifier
                let removed = await Task.detached(priority: .utility) {
                    func present() -> Bool? {
                        let list = Run.call("/usr/bin/profiles", ["list", "-type", "configuration"])
                        guard list.ok else { return nil }
                        return list.output.split(whereSeparator: \.isNewline).contains {
                            $0.split(whereSeparator: \.isWhitespace).last == Substring(id)
                        }
                    }
                    if present() == false { return true }
                    _ = Run.call("/usr/bin/profiles", ["remove", "-type", "configuration", "-identifier", id], timeout: 30)
                    return present() == false
                }.value
                removing = false
                guard removed else {
                    message = "macOS сохранила профиль. Удалите «RelayDesk — защита Claude» в разделе «\(Self.profilePaneName)»."
                    start(); return
                }
                requested = false; offerInstallation = false
                clearConfirmations()
                defaults.set(false, forKey: name)
                defaults.removeObject(forKey: localCodePreference)
                try? FileManager.default.removeItem(at: profileURL)
                message = "Перезапустите открытые Claude Desktop и Chrome, чтобы они перечитали обычные настройки."
                requirementsChanged?()
            }
        }
    }

    private var profileURL: URL { paths.root.appendingPathComponent("RelayDesk-Claude.mobileconfig") }

    func openProfileSettings() {
        installerError = openURL(Self.profileSettingsURL) ? nil : "Откройте раздел вручную: \(Self.profileSettingsPath)."
    }

    func presentProfile(_ data: Data) throws {
        try Run.atomic(data, at: profileURL)
        // Leave the installer pane underneath macOS's “Profile Downloaded” alert.
        openProfileSettings()
        if !openURL(profileURL) {
            installerError = "Не удалось загрузить профиль. Нажмите «Загрузить профиль» ещё раз."
        }
    }

    func install(includeLocalCode: Bool? = nil) {
        guard requested, !removing else { return }
        if let includeLocalCode {
            self.includeLocalCode = includeLocalCode
            defaults.set(includeLocalCode, forKey: localCodePreference)
        }
        installerError = nil
        offerInstallation = true
        if monitor == nil { start() }
    }

    private func offerProfile(publicKey: Data) {
        guard offerInstallation else { return }
        offerInstallation = false
        do {
            var shell: URL?
            if includeLocalCode {
                let state = ClientRouting.localCodeState()
                guard state == .available || state == .included else {
                    throw RelayError("Настройки Claude Code уже заданы другим профилем или администратором.")
                }
                guard let executable = Bundle.main.url(forResource: "claude-code-shell", withExtension: nil),
                      FileManager.default.isExecutableFile(atPath: executable.path) else {
                    throw RelayError("В этой сборке RelayDesk отсутствует запуск локальных команд. Установите полный пакет приложения.")
                }
                shell = executable
            }
            let domains = domainsProvider()
            let previous = try? Data(contentsOf: profileURL)
            try presentProfile(ClientRouting.profile(publicKey: publicKey, shellExecutable: shell, replacing: previous, domains: domains))
        } catch {
            installerError = error.localizedDescription
        }
    }

    func start() {
        guard requested, !removing, monitor == nil else { return }
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func stopMonitoring() {
        monitor?.cancel(); monitor = nil
        routingState = .checking
        checks.removeAll(); attempts.removeAll(); checkSummary = nil
    }

    func loadConfirmations(for scope: String) {
        guard confirmations?.scope != scope else { return }
        checks.removeAll(); attempts.removeAll(); checkSummary = nil
        let previous = defaults.data(forKey: historyKey).flatMap { try? JSONDecoder().decode(Confirmations.self, from: $0) }
        if let previous, previous.scope == scope {
            confirmations = previous
        } else {
            defaults.removeObject(forKey: historyKey)
            confirmations = Confirmations(scope: scope)
        }
    }

    func recordConfirmation(_ client: String, for scope: String, at date: Date = Date()) {
        guard var record = confirmations, record.scope == scope else { return }
        record.dates[client] = date
        confirmations = record
        if let data = try? JSONEncoder().encode(record) { defaults.set(data, forKey: historyKey) }
        checks.removeValue(forKey: client)
        attempts.removeValue(forKey: client)
    }

    func clearConfirmations() {
        confirmations = nil
        defaults.removeObject(forKey: historyKey)
        checks.removeAll(); attempts.removeAll(); checkSummary = nil
    }

    private func refresh() async {
        let localCode = ClientRouting.localCodeState()
        if localCodeState != localCode {
            localCodeState = localCode
        }
        do {
            guard let service = try await router?(), !Task.isCancelled, requested else { return }
            let applied = profileApplied(service.publicKey)
            if !applied {
                if confirmations != nil || defaults.object(forKey: historyKey) != nil { clearConfirmations() }
                let own = ClientRouting.managed(ClientRouting.marker, ClientRouting.appDomain)
                if own == nil && (ClientRouting.managed("ProxySettings", ClientRouting.chrome) != nil ||
                                  ClientRouting.managed("egressProxyUrl", ClientRouting.desktop) != nil ||
                                  ClientRouting.managed("egressProxyPacUrl", ClientRouting.desktop) != nil) {
                    routingState = .conflictingPolicy; offerInstallation = false
                    message = "Прокси уже задан другой политикой. Проверьте профили в настройках macOS."
                    return
                }
                routingState = .needsProfile
                message = own == nil ? "" : "Загрузите и установите обновлённый профиль, чтобы применить новые правила маршрутизации."
                offerProfile(publicKey: service.publicKey)
                return
            }
            routingState = .ready
            offerProfile(publicKey: service.publicKey)
            let scope = ClientRouting.verificationScope(publicKey: service.publicKey, domains: domainsProvider())
            loadConfirmations(for: scope)
            collectChecks(service: service, scope: scope)
            if confirmations?.dates["desktop"] == nil {
                let desktop = await Task.detached(priority: .utility) { Self.desktopUsesGateway() }.value
                guard !Task.isCancelled, requested, service.isRunning else { return }
                if desktop { recordConfirmation("desktop", for: scope) }
            }
            await checkBrowsers(service: service, force: false)
            guard !Task.isCancelled, requested, installed else { return }
            message = confirmations?.dates.count == 3 ? "Проверки сохранены для этого профиля. Приложения можно закрывать." :
                "RelayDesk сохранит результат для каждого приложения. После первой установки уже открытые Chrome и Claude Desktop могут потребовать перезапуска."
        } catch {
            if !Task.isCancelled {
                routingState = .unavailable
                message = error.localizedDescription
            }
        }
    }

    func verifyBrowsers() async {
        guard !checkingBrowsers else { return }
        checkingBrowsers = true
        checkSummary = "Открываем проверочные вкладки в Chrome и Safari…"
        defer { checkingBrowsers = false }
        do {
            guard requested, installed, let service = try await router?(), requested, installed else {
                throw RelayError("Для проверки установите профиль защиты и дождитесь запуска шлюза.")
            }
            let scope = ClientRouting.verificationScope(publicKey: service.publicKey, domains: domainsProvider())
            let start = Date()
            await checkBrowsers(service: service, force: true)
            while true {
                guard !Task.isCancelled, requested, installed, service.isRunning, confirmations?.scope == scope else {
                    throw RelayError("Проверка прервана. Проверьте профиль и состояние шлюза.")
                }
                collectChecks(service: service, scope: scope)
                if !attempts.values.contains(.waiting) && !attempts.values.contains(.opening) { break }
                try await Task.sleep(for: .milliseconds(250))
            }
            let count = Self.browsers.filter { (confirmations?.dates[$0.0] ?? .distantPast) >= start }.count
            checkSummary = count == 2 ? "Chrome и Safari проверены. Результаты сохранены." :
                "Проверка завершена. Успешно: \(count) из 2. Подробности указаны рядом с браузерами."
        } catch { checkSummary = error.localizedDescription }
    }

    private func collectChecks(service: any BrowserRouteService, scope: String) {
        for (client, _) in Self.browsers {
            guard let check = checks[client], check.serviceToken == service.token else { continue }
            if service.checked[client] == check.nonce {
                recordConfirmation(client, for: scope)
            } else if Date().timeIntervalSince(check.started) > 20, attempts[client] == .waiting || attempts[client] == .opening {
                attempts[client] = .failed("нет ответа от шлюза. Проверьте профиль и повторите проверку.")
            }
        }
    }

    private func checkBrowsers(service: any BrowserRouteService, force: Bool) async {
        for (client, bundle) in Self.browsers {
            guard !Task.isCancelled, requested, installed, service.isRunning else { return }
            if checkingBrowsers && !force { return }
            if !force && confirmations?.dates[client] != nil { continue }
            guard let target = browserWorkspace.target(bundle, force) else {
                if force {
                    checks.removeValue(forKey: client)
                    attempts[client] = .failed("браузер не установлен.")
                }
                continue
            }
            if !force, let last = checks[client], last.pid == target.pid, last.serviceToken == service.token { continue }
            let nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            checks[client] = BrowserCheck(nonce: nonce, pid: target.pid, started: Date(), serviceToken: service.token)
            attempts[client] = .opening
            let mode = force ? "" : "#auto"
            let url = URL(string: "http://127.0.0.1:\(ClientRouting.checkPort)/\(client)/\(service.token)/\(nonce)\(mode)")!
            do {
                let (recipient, pid) = try await browserWorkspace.open(url, target.url, force)
                guard recipient == bundle else { throw RelayError("Не удалось открыть проверку в нужном браузере.") }
                if checks[client]?.nonce == nonce {
                    checks[client]?.pid = pid
                    attempts[client] = .waiting
                }
            } catch {
                if checks[client]?.nonce == nonce { attempts[client] = .failed(error.localizedDescription) }
            }
        }
    }

    private nonisolated static func desktopUsesGateway() -> Bool {
        let port = ClientRouting.desktopPort
        let sockets = Run.call("/usr/sbin/lsof", ["-nP", "-iTCP:\(port)", "-sTCP:ESTABLISHED", "-Fpn"], timeout: 2)
        var pid: Int32?
        for line in sockets.output.split(whereSeparator: \.isNewline) {
            if line.first == "p" { pid = Int32(line.dropFirst()) }
            if line.first == "n", line.hasSuffix("->127.0.0.1:\(port)"), let pid {
                let path = Run.call("/bin/ps", ["-p", String(pid), "-o", "comm="], timeout: 2)
                    .output.trimmingCharacters(in: .whitespacesAndNewlines)
                if path.hasPrefix("/"), ClaudeSignature.isDesktop(at: URL(fileURLWithPath: path)) { return true }
            }
        }
        return false
    }
}
