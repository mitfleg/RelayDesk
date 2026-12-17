import AppKit
import RelayCore
import Security

/// App identity is separate from route selection. Signed apps can move or update.
/// For a local app without a developer identity, bind to its exact executable.
struct AppTarget: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let team: String?
    var executable: String?
    var launchArgument: String?
    var binaryName: String?
    var argumentSubstring: String?
    var alternateBundleIDs: [String] = []
    var isCLI: Bool { launchArgument != nil || binaryName != nil || argumentSubstring != nil }

    init(id: String, name: String, team: String?, executable: String? = nil,
         launchArgument: String? = nil, binaryName: String? = nil, argumentSubstring: String? = nil,
         alternateBundleIDs: [String] = []) {
        self.id = id
        self.name = name
        self.team = team
        self.executable = executable
        self.launchArgument = launchArgument
        self.binaryName = binaryName
        self.argumentSubstring = argumentSubstring
        self.alternateBundleIDs = alternateBundleIDs
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, team, executable, launchArgument, binaryName, argumentSubstring, alternateBundleIDs
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        team = try c.decodeIfPresent(String.self, forKey: .team)
        executable = try c.decodeIfPresent(String.self, forKey: .executable)
        launchArgument = try c.decodeIfPresent(String.self, forKey: .launchArgument)
        binaryName = try c.decodeIfPresent(String.self, forKey: .binaryName)
        argumentSubstring = try c.decodeIfPresent(String.self, forKey: .argumentSubstring)
        alternateBundleIDs = try c.decodeIfPresent([String].self, forKey: .alternateBundleIDs) ?? []
    }

    static func customCLI(name: String, binaryName: String?, executablePath: String?, argumentSubstring: String?) throws -> Self {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, trimmedName.count <= 64 else {
            throw RelayError("Введите название CLI-правила длиной до 64 символов.")
        }
        let bin = binaryName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let exec = executablePath?.trimmingCharacters(in: .whitespacesAndNewlines)
        let arg = argumentSubstring?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBin = bin?.isEmpty == false ? bin : nil
        let cleanExec = exec?.isEmpty == false ? exec : nil
        let cleanArg = arg?.isEmpty == false ? arg : nil
        guard cleanBin != nil || cleanExec != nil || cleanArg != nil else {
            throw RelayError("Укажите имя бинарного файла, путь к исполняемому файлу или подстроку аргументов.")
        }
        let forbiddenPrefixes = ["/System/", "/sbin/", "/usr/sbin/", "/usr/libexec/", "/bin/", "/usr/bin/"]
        let ownAppPrefix = Bundle.main.bundleURL.resolvingSymlinksInPath().path + "/"
        let ownDataPrefix = Paths().root.resolvingSymlinksInPath().path + "/"
        if let cleanExec {
            let resolvedExec = URL(fileURLWithPath: cleanExec).resolvingSymlinksInPath().path
            if forbiddenPrefixes.contains(where: { cleanExec.hasPrefix($0) || resolvedExec.hasPrefix($0) }) ||
                resolvedExec.hasPrefix(ownAppPrefix) || resolvedExec.hasPrefix(ownDataPrefix) {
                throw RelayError("Системные процессы macOS и службы RelayDesk нельзя добавлять в правила паузы.")
            }
        }
        let forbiddenBinaries: Set<String> = [
            "launchd", "RelayDesk", "RelayDeskHelper", "kernel_task", "WindowServer", "loginwindow",
            "sshd", "sudo", "su", "curl", "nc", "mihomo", "client-relay", "sandbox-exec",
            "pgrep", "pkill", "kill", "killall", "sh", "zsh", "bash", "networksetup", "security"
        ]
        if let cleanBin, forbiddenBinaries.contains(cleanBin) {
            throw RelayError("Системные процессы и службы RelayDesk нельзя добавлять в правила паузы.")
        }
        if let cleanBin, cleanBin.contains("/") || cleanBin.contains("\0") {
            throw RelayError("В имени процесса не должно быть слэшей. Для полного пути используйте поле пути.")
        }
        return Self(id: "cli.custom." + UUID().uuidString.lowercased(),
                    name: trimmedName, team: nil, executable: cleanExec,
                    binaryName: cleanBin, argumentSubstring: cleanArg)
    }

    static func selected(_ url: URL) throws -> Self {
        guard url.pathExtension.lowercased() == "app", let bundle = Bundle(url: url),
              let identifier = bundle.bundleIdentifier, !identifier.isEmpty,
              let binary = bundle.executableURL?.resolvingSymlinksInPath(),
              binary.path.hasPrefix(url.resolvingSymlinksInPath().path + "/Contents/MacOS/"),
              FileManager.default.isExecutableFile(atPath: binary.path),
              identifier != ClientRouting.appDomain, !identifier.hasPrefix("app.relaydesk."),
              !binary.path.hasPrefix("/System/Library/"),
              bundle.object(forInfoDictionaryKey: "LSBackgroundOnly") as? Bool != true else {
            throw RelayError("Выберите пользовательское приложение .app, кроме самого RelayDesk и его служб.")
        }
        let name = url.deletingPathExtension().lastPathComponent
        var code: SecStaticCode?, info: CFDictionary?
        let flags = SecCSFlags(rawValue: 0)
        if SecStaticCodeCreateWithPath(url as CFURL, flags, &code) == errSecSuccess, let code {
            SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
        }
        let data = info as? [String: Any]
        let team = data?[kSecCodeInfoTeamIdentifier as String] as? String
        let target = Self(id: identifier, name: name, team: team, executable: binary.path)
        if let team, !team.isEmpty, !target.trusted(at: url) {
            throw RelayError("Не удалось подтвердить подпись приложения.")
        }
        return target
    }

    var application: URL? {
        guard !isCLI else { return nil }
        if let executable, FileManager.default.fileExists(atPath: executable) {
            return URL(fileURLWithPath: executable).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        }
        for bundleID in [id] + alternateBundleIDs {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                return url
            }
        }
        return nil
    }

    var cliBinary: String? {
        if let binaryName, !binaryName.isEmpty { return binaryName }
        if let executable, !executable.isEmpty { return URL(fileURLWithPath: executable).lastPathComponent }
        return nil
    }

    private var requirements: [SecRequirement] {
        guard let team, !team.isEmpty,
              team.range(of: #"^[a-zA-Z0-9._-]+$"#, options: .regularExpression) != nil else { return [] }
        return ([id] + alternateBundleIDs).compactMap { candidateID in
            guard !candidateID.isEmpty,
                  candidateID.range(of: #"^[a-zA-Z0-9._-]+$"#, options: .regularExpression) != nil else { return nil }
            let expression = "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\" and identifier \"\(candidateID)\""
            var result: SecRequirement?
            guard SecRequirementCreateWithString(expression as CFString, SecCSFlags(rawValue: 0), &result) == errSecSuccess else { return nil }
            return result
        }
    }

    func trusted(at url: URL) -> Bool {
        guard let bundle = Bundle(url: url),
              let bundleID = bundle.bundleIdentifier,
              ([id] + alternateBundleIDs).contains(bundleID) else { return false }
        if team == nil { return executable != nil && bundle.executableURL?.resolvingSymlinksInPath().path == executable }
        var code: SecStaticCode?
        let flags = SecCSFlags(rawValue: 0)
        guard SecStaticCodeCreateWithPath(url as CFURL, flags, &code) == errSecSuccess, let code else { return false }
        return requirements.contains { SecStaticCodeCheckValidity(code, flags, $0) == errSecSuccess }
    }

    func matches(_ stamp: ProcessStamp, path: String) -> Bool {
        if team == nil {
            if let executable, !executable.isEmpty, path != executable { return false }
            if let binaryName, !binaryName.isEmpty, !Self.matchesBinaryOrScript(binaryName, path: path, commandLine: stamp.commandLine) {
                return false
            }
            if let argumentSubstring, !argumentSubstring.isEmpty {
                guard let cmd = stamp.commandLine, cmd.contains(argumentSubstring) else { return false }
            }
            if executable == nil && binaryName == nil && argumentSubstring == nil { return false }
            return ProcessStamp.lookup(stamp.pid)?.id == stamp
        }
        var code: SecCode?
        let flags = SecCSFlags(rawValue: 0)
        let attributes = [kSecGuestAttributePid as String: NSNumber(value: stamp.pid)] as CFDictionary
        if !requirements.isEmpty,
           SecCodeCopyGuestWithAttributes(nil, attributes, flags, &code) == errSecSuccess,
           let code,
           requirements.contains(where: { SecCodeCheckValidity(code, flags, $0) == errSecSuccess }) {
            return ProcessStamp.lookup(stamp.pid)?.id == stamp
        }
        // Fallback for npm-installed Claude Code running under Node/Bun.
        if id == "com.anthropic.claude-code",
           Self.matchesInterpreterScript(named: "claude", packageHint: "@anthropic-ai/claude-code", path: path, commandLine: stamp.commandLine) {
            return ProcessStamp.lookup(stamp.pid)?.id == stamp
        }
        return false
    }

    private static func matchesBinaryOrScript(_ target: String, path: String, commandLine: String?) -> Bool {
        if URL(fileURLWithPath: path).lastPathComponent == target {
            return true
        }
        let hint: String? = switch target {
        case "codex": "@openai/codex"
        case "gemini": "@google/gemini-cli"
        case "opencode": "opencode-ai"
        case "claude": "@anthropic-ai/claude-code"
        default: nil
        }
        return matchesInterpreterScript(named: target, packageHint: hint, path: path, commandLine: commandLine)
    }

    private static func matchesInterpreterScript(named target: String, packageHint: String?,
                                                 path: String, commandLine: String?) -> Bool {
        let exeName = URL(fileURLWithPath: path).lastPathComponent.lowercased()
        let isInterpreter = ["node", "bun", "deno", "python", "python3", "ruby"].contains(exeName)
            || exeName.hasPrefix("python3.") || exeName.hasPrefix("ruby")
        guard isInterpreter, let commandLine, !commandLine.isEmpty else { return false }
        let tokens = commandLine.split(whereSeparator: \.isWhitespace).map(String.init)
        guard tokens.count >= 2 else { return false }
        for arg in tokens.dropFirst() {
            if arg.hasPrefix("-") { continue }
            let scriptFile = URL(fileURLWithPath: arg).lastPathComponent.lowercased()
            let stripped = scriptFile
                .replacingOccurrences(of: #"\.(mjs|cjs|js|ts|py)$"#, with: "", options: .regularExpression)
            if stripped == target.lowercased() { return true }
            if let packageHint, arg.contains("/\(packageHint)/") { return true }
            break
        }
        return false
    }
}

enum OutageAction: Codable, Equatable, Sendable {
    case holdIndefinitely
    case quitAfter(seconds: Int)

    var quitSeconds: Int? {
        if case .quitAfter(let seconds) = self { return seconds }
        return nil
    }
}

struct ProtectionRule: Codable, Equatable, Identifiable, Sendable {
    static let storageKey = "applicationProtection.v1"
    let target: AppTarget
    var service: ProxyService
    var enabled = false
    var includeChildren = true
    var pins: [String] = []
    var allowedCountries: [String] = []
    var holdOnCrash = true
    var outageAction: OutageAction = .holdIndefinitely
    var id: String { target.id }

    init(target: AppTarget, service: ProxyService, enabled: Bool = false, includeChildren: Bool = true,
         pins: [String] = [], allowedCountries: [String] = [], holdOnCrash: Bool = true,
         outageAction: OutageAction = .holdIndefinitely) {
        self.target = target
        self.service = service
        self.enabled = enabled
        self.includeChildren = includeChildren
        self.pins = pins
        self.allowedCountries = allowedCountries
        self.holdOnCrash = holdOnCrash
        self.outageAction = outageAction
    }

    private enum CodingKeys: String, CodingKey {
        case target, service, enabled, includeChildren, pins, allowedCountries, holdOnCrash, outageAction
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        target = try c.decode(AppTarget.self, forKey: .target)
        service = try c.decode(ProxyService.self, forKey: .service)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        includeChildren = try c.decodeIfPresent(Bool.self, forKey: .includeChildren) ?? true
        pins = try c.decodeIfPresent([String].self, forKey: .pins) ?? []
        allowedCountries = try c.decodeIfPresent([String].self, forKey: .allowedCountries) ?? []
        holdOnCrash = try c.decodeIfPresent(Bool.self, forKey: .holdOnCrash) ?? true
        outageAction = try c.decodeIfPresent(OutageAction.self, forKey: .outageAction) ?? .holdIndefinitely
    }

    static func initial(legacyPause: Bool) -> [Self] {
        // Presets only. No process logic is keyed by app name or by service.
        [
            Self(target: AppTarget(id: ClientRouting.desktop, name: "Claude Desktop", team: "Q6L2SF6YDW"),
                 service: .claude, enabled: legacyPause),
            Self(target: AppTarget(id: "com.anthropic.claude-code", name: "Claude Code", team: "Q6L2SF6YDW",
                                   launchArgument: ProtectedClaude.cliFlag),
                 service: .claude, enabled: legacyPause),
            Self(target: AppTarget(id: "com.google.antigravity", name: "Antigravity", team: "EQHXZ8M8AV"), service: .antigravity),
            Self(target: AppTarget(id: "dev.bb.desktop", name: "BB", team: "9QCU24SXK5"), service: .bb)
        ]
    }

    static func parsePins(_ text: String) throws -> [String] {
        var addresses = [String]()
        for token in text.split(whereSeparator: { $0.isWhitespace || $0 == "," }) {
            let parsed = try IPRule.parse(String(token))
            if !addresses.contains(parsed.canonical) { addresses.append(parsed.canonical) }
        }
        return addresses
    }

    static func parseCountries(_ text: String) throws -> [String] {
        try IPRule.parseCountries(text)
    }

    enum State: String, Equatable {
        case disabled = "Выключено"
        case unavailable = "Маршрут не подтверждён"
        case rejected = "IP отличается от IP сервера"
        case unlisted = "IP вне списка"
        case wrongCountry = "Страна вне списка"
        case allowed = "IP подтверждён"
    }

    func evaluate(_ proof: RouteProof?, at now: ContinuousClock.Instant = .now) -> State {
        guard enabled else { return .disabled }
        guard let proof, proof.service == service, proof.until > now else { return .unavailable }
        if proof.verdict == .unknownIP { return .rejected }
        guard proof.verdict == .allowed, let address = proof.address, InputRules.ip(address) else { return .unavailable }
        if !pins.isEmpty {
            let matched = pins.contains { token in
                (try? IPRule.parse(token).contains(address)) == true
            }
            if !matched { return .unlisted }
        }
        if !allowedCountries.isEmpty {
            guard let country = proof.countryCode?.uppercased(), allowedCountries.contains(country) else {
                return .wrongCountry
            }
        }
        return .allowed
    }
}

/// Desktop launchers and CLI entry points run in separate processes. Require
/// their assigned gateway to be live and still bound to the same route.
struct AppBinding: Codable {
    let service: ProxyService
    let endpoint: GuardEndpoint
    static func key(_ id: String) -> String { "protectedEndpoint." + id }

    static func resolve(_ id: String, executable: String, defaults: UserDefaults = .standard) throws -> Self? {
        guard let data = defaults.data(forKey: ProtectionRule.storageKey) else { return nil }
        let rules = try JSONDecoder().decode([ProtectionRule].self, from: data)
        guard let rule = rules.first(where: { $0.id == id && $0.enabled }) else { return nil }
        guard let value = defaults.data(forKey: key(id)),
              let binding = try? JSONDecoder().decode(Self.self, from: value),
              binding.service == rule.service else {
            throw RelayError("У правила нет активного шлюза. Откройте RelayDesk и проверьте маршрут.")
        }
        try binding.endpoint.verifyOwner(executable: executable)
        return binding
    }
}

struct RouteProof {
    let service: ProxyService
    let address: String?
    let countryCode: String?
    let verdict: GuardVerdict
    let until: ContinuousClock.Instant

    init(_ service: ProxyService, snapshot: Snapshot?, expected: String?, online: Bool,
         since: ContinuousClock.Instant, countryCode: String? = nil) {
        self.service = service
        address = snapshot?.probe.ip
        self.countryCode = countryCode
        until = since.advanced(by: .seconds(28))
        guard online, let snapshot else { verdict = .unverified; return }
        verdict = GuardVerdict.check(snapshot, expectedIP: expected)
    }
}
