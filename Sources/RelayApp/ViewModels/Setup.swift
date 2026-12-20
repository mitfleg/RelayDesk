import CryptoKit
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
    enum Mode: String, CaseIterable, Identifiable {
        case ssh = "Свой VPS по SSH", external = "Готовый прокси / VLESS"
        var id: Self { self }
    }
    @Published var mode: Mode = .ssh
    @Published var upstreamURI = ""
    @Published var upstreamProto: UpstreamProtocol = .vless
    @Published var upstreamSecret = ""
    @Published var upstreamTLS = true
    @Published var upstreamSNI = ""
    @Published var upstreamNetwork = "tcp"
    @Published var upstreamWSPath = ""
    @Published var upstreamWSHost = ""
    @Published var upstreamXHTTPMode = "auto"
    @Published var upstreamGRPCServiceName = ""
    @Published var upstreamPublicKey = ""
    @Published var upstreamShortID = ""
    @Published var upstreamFingerprint = "chrome"
    private(set) var certificateSHA256: String?
    @Published var upstreamFlow = ""
    @Published var directInterface: String?
    @Published var upstreamCipher = "aes-256-gcm"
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
    // Switching between the two forms must not reuse the other endpoint or login.
    private var otherEndpoint = (host: "", port: "443", user: "")
    private var candidate: Profile?
    private var auth: Authentication?
    private var sudoPassword: String?
    var editable: Bool { !waiting && hostKey == nil && existing == nil && pendingEgress == nil && !complete }

    init(session: Session, profile: Profile? = nil, service: ProxyService? = nil) {
        self.session = session; original = profile
        name = profile?.name ?? ""; host = profile?.host ?? ""; port = profile.map { String($0.sshPort) } ?? "22"
        user = profile?.username ?? "root"; egress = profile?.egressIP ?? ""
        countryCode = profile?.locale?.countryCode ?? ""
        timezone = profile?.locale?.timezone ?? ""
        language = profile?.locale?.language ?? ""
        posixLocale = profile?.locale?.posixLocale ?? ""
        services = profile?.services ?? [service ?? .claude]
        if let upstream = profile?.upstream {
            mode = .external
            directInterface = upstream.directInterface
            upstreamProto = upstream.proto
            upstreamTLS = upstream.tls
            upstreamSNI = upstream.sni ?? ""
            upstreamNetwork = upstream.network ?? "tcp"
            upstreamWSPath = upstream.wsPath ?? ""
            upstreamWSHost = upstream.wsHost ?? ""
            upstreamXHTTPMode = upstream.xhttpMode ?? "auto"
            upstreamGRPCServiceName = upstream.grpcServiceName ?? ""
            upstreamPublicKey = upstream.realityPublicKey ?? ""
            upstreamShortID = upstream.realityShortID ?? ""
            upstreamFingerprint = upstream.clientFingerprint ?? "chrome"
            certificateSHA256 = upstream.certificateSHA256
            upstreamFlow = upstream.flow ?? ""
            upstreamCipher = upstream.cipher ?? "aes-256-gcm"
            user = upstream.username ?? ""
            upstreamSecret = profile.flatMap { UpstreamSecretStore.load(for: $0.secretID, paths: session.paths) } ?? ""
        }
    }

    func selectMode(_ next: Mode) {
        guard editable, original == nil, next != mode else { return }
        let previous = (host, port, user)
        (host, port, user) = otherEndpoint
        otherEndpoint = previous
        mode = next
        failure = nil
        fieldErrors = [:]
    }

    func applyUpstreamURI(silentOnIncomplete: Bool = false) {
        if !silentOnIncomplete { failure = nil }
        do {
            let parsed = try UpstreamURIParser.parse(upstreamURI)
            failure = nil
            selectMode(.external)
            if parsed.config.server != host || String(parsed.config.port) != port || parsed.config.proto != .vless {
                directInterface = nil
            }
            upstreamProto = parsed.config.proto
            host = parsed.config.server
            port = String(parsed.config.port)
            user = parsed.config.username ?? ""
            upstreamSecret = parsed.secret ?? ""
            upstreamTLS = parsed.config.tls
            upstreamSNI = parsed.config.sni ?? ""
            upstreamNetwork = parsed.config.network ?? "tcp"
            upstreamWSPath = parsed.config.wsPath ?? ""
            upstreamWSHost = parsed.config.wsHost ?? ""
            upstreamXHTTPMode = parsed.config.xhttpMode ?? "auto"
            upstreamGRPCServiceName = parsed.config.grpcServiceName ?? ""
            upstreamPublicKey = parsed.config.realityPublicKey ?? ""
            upstreamShortID = parsed.config.realityShortID ?? ""
            upstreamFingerprint = parsed.config.clientFingerprint ?? "chrome"
            certificateSHA256 = parsed.config.certificateSHA256
            upstreamFlow = parsed.config.flow ?? ""
            upstreamCipher = parsed.config.cipher ?? "aes-256-gcm"
            if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let suggested = parsed.suggestedName {
                name = suggested
            }
        } catch {
            if !silentOnIncomplete {
                failure = error.localizedDescription
            }
        }
    }

    func submit() {
        guard original?.account == nil else { return }
        guard editable, session.activity == nil else { return }
        fieldErrors = [:]; failure = nil
        // An invalid paste must not silently submit the previous valid profile.
        if mode == .external && !upstreamURI.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            do { _ = try UpstreamURIParser.parse(upstreamURI) }
            catch { failure = error.localizedDescription; return }
        }
        let host = InputRules.normalizedHost(host)
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = user.trimmingCharacters(in: .whitespacesAndNewlines)
        let egress = egress.trimmingCharacters(in: .whitespacesAndNewlines)
        let port = Int(port.trimmingCharacters(in: .whitespacesAndNewlines))
        if name.isEmpty || name.count > 70 { fieldErrors[.name] = "Введите имя длиной от 1 до 70 символов." }
        if !InputRules.host(host) { fieldErrors[.host] = "Введите IPv4, IPv6 или имя хоста." }
        if port.map({ (1...65535).contains($0) }) != true { fieldErrors[.port] = "Допустим порт от 1 до 65535." }
        if mode == .ssh && !InputRules.username(user) { fieldErrors[.user] = "Введите имя пользователя SSH латиницей." }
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
        if mode == .external {
            submitExternal(name: name, host: host, port: port, egress: egress,
                           services: services, customLocale: customLocale)
            return
        }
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
        let paths = session.paths
        run("Определяем регион сервера") {
            let detected: ServerLocale?
            if original.isExternalProxy {
                detected = try await Task.detached(priority: .utility) {
                    try UpstreamRunner.test(original, paths: paths).locale
                }.value
            } else {
                detected = try await Task.detached(priority: .utility) {
                    try provisioner.detectLocale(original).1
                }.value
            }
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
        try await session.change(updated, success: "Профиль «\(profile.name)» сохранён.", allowWhileSuspended: true)
        clearCredentials()
        stage = .ready; complete = true
    }

    private func clearCredentials() {
        auth = nil; sudoPassword = nil; password = ""; sudo = ""
    }

    private func submitExternal(name: String, host: String, port: Int?, egress: String,
                                services: Set<ProxyService>, customLocale: ServerLocale?) {
        if !fieldErrors.isEmpty { return }
        guard let port else { return }
        let sni = upstreamSNI.trimmingCharacters(in: .whitespacesAndNewlines)
        let wsPath = upstreamWSPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let wsHost = upstreamWSHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let pbk = upstreamPublicKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let sid = upstreamShortID.trimmingCharacters(in: .whitespacesAndNewlines)
        let fp = upstreamFingerprint.trimmingCharacters(in: .whitespacesAndNewlines)
        let flow = upstreamFlow.trimmingCharacters(in: .whitespacesAndNewlines)
        let cipher = upstreamCipher.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanUser = user.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSecret = upstreamSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        let networkLower = UpstreamConfig.canonicalNetwork(upstreamNetwork) ?? "tcp"
        let usesPathAndHost = ["ws", "httpupgrade", "xhttp", "h2"].contains(networkLower)
        let cleanMode = upstreamXHTTPMode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cleanGRPC = upstreamGRPCServiceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let computedSecretHash: String? = cleanSecret.isEmpty ? original?.upstream?.secretHash : Self.sha256Hex(cleanSecret)

        let upstream = UpstreamConfig(
            proto: upstreamProto,
            server: host,
            port: port,
            username: cleanUser.isEmpty ? nil : cleanUser,
            tls: upstreamTLS || !pbk.isEmpty || upstreamProto == .trojan,
            sni: sni.isEmpty ? nil : sni,
            network: networkLower,
            wsPath: usesPathAndHost && !wsPath.isEmpty ? wsPath : nil,
            wsHost: usesPathAndHost && !wsHost.isEmpty ? wsHost : nil,
            xhttpMode: networkLower == "xhttp" && !cleanMode.isEmpty ? cleanMode : nil,
            grpcServiceName: networkLower == "grpc" && !cleanGRPC.isEmpty ? cleanGRPC : nil,
            realityPublicKey: pbk.isEmpty ? nil : pbk,
            realityShortID: sid.isEmpty ? nil : sid,
            clientFingerprint: fp.isEmpty ? nil : fp,
            cipher: upstreamProto == .shadowsocks ? (cipher.isEmpty ? "aes-256-gcm" : cipher) : nil,
            flow: flow.isEmpty ? nil : flow,
            secretHash: computedSecretHash,
            directInterface: upstreamProto == .vless ? directInterface : nil,
            certificateSHA256: upstreamProto == .vless ? certificateSHA256 : nil
        )
        guard upstream.valid else {
            failure = "Проверьте параметры внешнего прокси (адрес, SNI, параметры TLS/Reality)."
            return
        }
        let profileID = original?.id ?? UUID().uuidString
        var profile = Profile(
            id: profileID,
            name: name,
            host: host,
            username: "proxy",
            sshPort: port,
            egressIP: egress.isEmpty ? nil : egress,
            services: services,
            locale: customLocale,
            upstream: upstream
        )
        let paths = session.paths
        let secretValue = cleanSecret.isEmpty ? nil : cleanSecret
        run("Проверяем внешний прокси") {
            let result = try await Task.detached(priority: .utility) {
                try UpstreamRunner.test(profile, paths: paths, secretOverride: secretValue)
            }.value
            try UpstreamSecretStore.save(secretValue, for: profileID, paths: paths)
            profile.egressIP = result.probe.ip
            if profile.locale == nil { profile.locale = result.locale }
            try await self.save(profile)
        }
    }

    private func run(_ label: String, _ operation: @escaping @MainActor () async throws -> Void) {
        guard !waiting, session.activity == nil else { return }
        guard !session.demo else {
            goBack()
            failure = "В демоверсии нельзя подключаться к серверам и сохранять профили."
            return
        }
        waiting = true; failure = nil; session.activity = label
        Task {
            do { try await operation() } catch {
                failure = error.localizedDescription
                goBack()
            }
            waiting = false; session.activity = nil; session.refresh()
        }
    }

    private static func sha256Hex(_ secret: String) -> String {
        SHA256.hash(data: Data(secret.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
