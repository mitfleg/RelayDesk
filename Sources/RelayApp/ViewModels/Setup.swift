import SwiftUI
import RelayCore
import Network

@MainActor
final class Setup: ObservableObject {
    enum Field: Hashable { case name, host, port, user, services, password, key, sudo, egress, countryCode, timezone, language, posixLocale }
    enum Method: String, CaseIterable, Identifiable {
        case password = "Пароль", key = "SSH-ключ"
        var id: Self { self }
    }
    @Published var name: String
    @Published var host: String
    @Published var port: String
    @Published var user: String
    @Published var egress: String
    @Published var countryCode: String
    @Published var timezone: String
    @Published var language: String
    @Published var posixLocale: String
    @Published var services: Set<ProxyService>
    @Published var method: Method = .password
    @Published var password = ""
    @Published var sudo = ""
    @Published var key = ""
    @Published var fieldErrors: [Field: String] = [:]
    @Published var failure: String?
    @Published var stage: SetupStage?
    @Published var waiting = false
    @Published var hostKey: HostKey?
    @Published var existing: Inspection?
    @Published var pendingEgress: Profile?
    @Published var complete = false
    @Published var reprovision = false

    let original: Profile?
    let session: Session
    private var candidate: Profile?
    private var auth: Authentication?
    private var sudoPassword: String?
    var editable: Bool { !waiting && hostKey == nil && existing == nil && pendingEgress == nil && !complete }

    init(session: Session, profile: Profile? = nil) {
        self.session = session; original = profile
        name = profile?.name ?? ""; host = profile?.host ?? ""; port = profile.map { String($0.sshPort) } ?? "22"
        user = profile?.username ?? "root"; egress = profile?.egressIP ?? ""
        countryCode = profile?.locale?.countryCode ?? ""
        timezone = profile?.locale?.timezone ?? ""
        language = profile?.locale?.language ?? ""
        posixLocale = profile?.locale?.posixLocale ?? ""
        services = profile?.services ?? [.claude]
    }

    func submit() {
        guard editable, session.activity == nil else { return }
        fieldErrors = [:]; failure = nil
        let host = InputRules.normalizedHost(host)
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = user.trimmingCharacters(in: .whitespacesAndNewlines)
        let egress = egress.trimmingCharacters(in: .whitespacesAndNewlines)
        let port = Int(port.trimmingCharacters(in: .whitespacesAndNewlines))
        if name.isEmpty || name.count > 70 { fieldErrors[.name] = "Введите имя длиной от 1 до 70 символов." }
        if !InputRules.host(host) { fieldErrors[.host] = "Введите IPv4, IPv6 или имя хоста." }
        if port.map({ (1...65535).contains($0) }) != true { fieldErrors[.port] = "Допустим порт от 1 до 65535." }
        if !InputRules.username(user) { fieldErrors[.user] = "Введите имя пользователя SSH латиницей." }
        if services.isEmpty { fieldErrors[.services] = "Выберите хотя бы один сервис." }
        if !egress.isEmpty && !InputRules.ip(egress) { fieldErrors[.egress] = "Введите корректный IP или оставьте поле пустым." }
        let cc = countryCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let tz = timezone.trimmingCharacters(in: .whitespacesAndNewlines)
        let lang = language.trimmingCharacters(in: .whitespacesAndNewlines)
        let posix = posixLocale.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cc.isEmpty && !InputRules.countryCode(cc) { fieldErrors[.countryCode] = "Введите код страны из 2 букв, например US или DE." }
        if !tz.isEmpty && !InputRules.timezone(tz) { fieldErrors[.timezone] = "Введите часовой пояс IANA, например America/New_York." }
        if !lang.isEmpty && !InputRules.languageTag(lang) { fieldErrors[.language] = "Введите код языка, например en-US." }
        if !posix.isEmpty && !InputRules.posixLocale(posix) { fieldErrors[.posixLocale] = "Введите локаль POSIX, например en_US.UTF-8." }
        let customLocale = ServerLocale.custom(countryCode: cc, timezone: tz, language: lang, posixLocale: posix)
        guard fieldErrors.isEmpty, let port else { return }

        if !reprovision, var original, original.host == host, original.sshPort == port, original.username == user {
            original.name = name
            original.services = services
            original.locale = customLocale
            let expected = egress.isEmpty ? nil : egress
            if original.egressIP != expected {
                original.egressIP = expected
                run("Проверяем исходящий IP") {
                    let provisioner = self.session.provisioner, requested = original
                    let probe = try await Task.detached(priority: .utility) { try provisioner.test(requested) }.value
                    original.egressIP = probe.ip
                    try await self.save(original)
                }
            } else {
                run("Сохраняем профиль") { try await self.save(original) }
            }
            return
        }

        let path = (key.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        if method == .password && !InputRules.secret(password) { fieldErrors[.password] = "Введите пароль SSH." }
        if method == .key {
            var folder = ObjCBool(false)
            if !path.hasPrefix("/") || !FileManager.default.fileExists(atPath: path, isDirectory: &folder) || folder.boolValue || !FileManager.default.isReadableFile(atPath: path) {
                fieldErrors[.key] = "Выберите доступный для чтения файл закрытого ключа."
            }
        }
        if !sudo.isEmpty && !InputRules.secret(sudo) { fieldErrors[.sudo] = "Введите пароль без переносов строк." }
        guard fieldErrors.isEmpty else { return }
        let p = Profile(id: original?.id ?? UUID().uuidString, name: name, host: host, username: user, sshPort: port,
                        egressIP: egress.isEmpty ? nil : egress, services: services, locale: customLocale)
        auth = method == .password ? .password(password) : .key(path)
        sudoPassword = p.username == "root" ? nil : (!sudo.isEmpty ? sudo : method == .password ? password : nil)
        candidate = p
        stage = .connecting
        run("Получаем ключ сервера") {
            guard !self.session.demo else { throw RelayError("Тестовый режим не подключается к серверам.") }
            let found = try await Task.detached(priority: .utility) { try HostKey.scan(p) }.value
            let priorPins = self.session.profiles.servers.filter {
                $0.host.caseInsensitiveCompare(p.host) == .orderedSame && $0.sshPort == p.sshPort
            }.compactMap(\.hostPin)
            guard priorPins.allSatisfy({ $0 == found.blob }) else {
                throw RelayError("Ключ SSH для этого адреса изменился. Сверьте ключ в консоли VPS, прежде чем удалить сохранённый профиль и добавить его заново.")
            }
            self.hostKey = found
        }
    }

    func trust() {
        guard var p = candidate, let key = hostKey, let auth else { return }
        p.hostPin = key.blob; candidate = p
        hostKey = nil
        let target = p, sudo = sudoPassword, provisioner = session.provisioner
        run("Проверяем VPS") {
            let stages = self.updateStage
            let inspected = try await Task.detached(priority: .utility) {
                try provisioner.inspect(target, auth: auth, sudo: sudo, stage: stages)
            }.value
            if inspected.unmanaged { self.existing = inspected }
            else { try await self.install(inspected, replace: false) }
        }
    }

    func continueWithExisting(replace: Bool) {
        guard let inspected = existing else { return }
        existing = nil
        run("Настраиваем Tinyproxy") { try await self.install(inspected, replace: replace) }
    }

    private var updateStage: @Sendable (SetupStage) -> Void {
        { [weak self] stage in Task { @MainActor in self?.stage = stage } }
    }

    private func install(_ inspected: Inspection, replace: Bool) async throws {
        guard let target = candidate, let auth else { throw RelayError("Начните настройку заново.") }
        let sudo = sudoPassword, provisioner = session.provisioner, stages = updateStage
        let (result, probe) = try await Task.detached(priority: .utility) {
            try provisioner.provision(target, auth: auth, sudo: sudo, inspection: inspected, replaceExisting: replace, stage: stages)
        }.value
        clearCredentials()
        if let ip = probe.ip, target.egressIP == nil, !InputRules.sameIP(target.host, ip) {
            pendingEgress = result
        } else {
            try await save(result)
        }
    }

    func detectLocaleFromServer() {
        guard editable, session.activity == nil, let original else { return }
        let provisioner = session.provisioner
        run("Определяем регион сервера") {
            let (_, detected) = try await Task.detached(priority: .utility) {
                try provisioner.detectLocale(original)
            }.value
            guard let detected else {
                self.failure = "Не удалось определить регион сервера по GeoIP."
                return
            }
            self.countryCode = detected.countryCode ?? ""
            self.timezone = detected.timezone ?? ""
            self.language = detected.language ?? ""
            self.posixLocale = detected.posixLocale ?? ""
        }
    }

    func acceptEgress() {
        guard let p = pendingEgress else { return }
        pendingEgress = nil
        run("Сохраняем проверенный прокси") { try await self.save(p) }
    }

    func goBack() {
        candidate = nil; hostKey = nil; existing = nil; pendingEgress = nil; stage = nil
        clearCredentials()
    }

    private func save(_ profile: Profile) async throws {
        var updated = session.profiles
        if let index = updated.servers.firstIndex(where: { $0.id == profile.id }) { updated.servers[index] = profile }
        else { updated.servers.append(profile) }
        for service in ProxyService.allCases {
            if !profile.supports(service) {
                if updated.activeID(for: service) == profile.id { updated.setActiveID(nil, for: service) }
                if updated.backupID(for: service) == profile.id { updated.setBackupID(nil, for: service) }
            }
            if updated.activeID(for: service) == nil && profile.supports(service) {
                updated.setActiveID(profile.id, for: service)
            }
        }
        try await session.change(updated, success: "Профиль «\(profile.name)» сохранён.")
        clearCredentials()
        stage = .ready; complete = true
    }

    private func clearCredentials() {
        auth = nil; sudoPassword = nil; password = ""; sudo = ""
    }

    private func run(_ label: String, _ operation: @escaping @MainActor () async throws -> Void) {
        guard !waiting, session.activity == nil else { return }
        waiting = true; failure = nil; session.activity = label
        Task {
            do { try await operation() } catch {
                failure = error.localizedDescription
                goBack()
            }
            waiting = false; session.activity = nil; session.refresh()
        }
    }
}
