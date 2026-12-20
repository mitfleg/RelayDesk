import Foundation
import Darwin

public enum ProxyService: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case claude, antigravity, bb

    public var id: Self { self }
    public var title: String {
        switch self {
        case .claude: return "Claude"
        case .antigravity: return "Antigravity"
        case .bb: return "BB"
        }
    }
    public var tag: String {
        switch self {
        case .claude: return "CLAUDE"
        case .antigravity: return "ANTIGRAVITY"
        case .bb: return "BB"
        }
    }
    public var port: Int {
        switch self {
        case .claude: return Ports.local
        case .antigravity: return Ports.gemini
        case .bb: return Ports.bb
        }
    }
    public var proxyURL: String { "http://127.0.0.1:\(port)" }
}

private enum LegacyServerUse: String, Codable {
    case claude, gemini, both

    var services: Set<ProxyService> {
        switch self {
        case .claude: return [.claude]
        case .gemini: return [.antigravity, .bb]
        case .both: return [.claude, .antigravity, .bb]
        }
    }
}

public struct AccountBinding: Codable, Equatable, Sendable {
    public let grant: String
    public let revision: String
    public let expires: Date
    public init(grant: String, revision: String, expires: Date) {
        self.grant = grant; self.revision = revision; self.expires = expires
    }
}

public struct Profile: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var host: String
    public var username: String
    public var sshPort: Int
    public var egressIP: String?
    public var identityFile: String?
    public var hostPin: String?
    public var services: Set<ProxyService>
    public var locale: ServerLocale?
    public var upstream: UpstreamConfig?
    public var account: AccountBinding?
    // Version managed credentials so a failed or interrupted switch can still load the old secret.
    public var secretID: String {
        guard account != nil, let hash = upstream?.secretHash else { return id }
        return id + "-" + hash
    }
    public var isExternalProxy: Bool { upstream != nil }
    public init(id: String = UUID().uuidString, name: String, host: String, username: String,
                sshPort: Int = 22, egressIP: String? = nil, identityFile: String? = nil, hostPin: String? = nil,
                services: Set<ProxyService> = [.claude], locale: ServerLocale? = nil, upstream: UpstreamConfig? = nil) {
        self.id = id; self.name = name; self.host = host; self.username = username
        self.sshPort = sshPort; self.egressIP = egressIP; self.identityFile = identityFile; self.hostPin = hostPin
        self.services = services; self.locale = locale; self.upstream = upstream
    }
    public func supports(_ service: ProxyService) -> Bool { services.contains(service) }
    private enum CodingKeys: String, CodingKey {
        case id, name, host, username, sshPort, egressIP, identityFile, hostPin, services, use, locale, upstream, account
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        host = try c.decode(String.self, forKey: .host)
        username = try c.decode(String.self, forKey: .username)
        sshPort = try c.decode(Int.self, forKey: .sshPort)
        egressIP = try c.decodeIfPresent(String.self, forKey: .egressIP)
        identityFile = try c.decodeIfPresent(String.self, forKey: .identityFile)
        hostPin = try c.decodeIfPresent(String.self, forKey: .hostPin)
        locale = try c.decodeIfPresent(ServerLocale.self, forKey: .locale)
        account = try c.decodeIfPresent(AccountBinding.self, forKey: .account)
        upstream = try c.decodeIfPresent(UpstreamConfig.self, forKey: .upstream)
        if let decodedServices = try c.decodeIfPresent(Set<ProxyService>.self, forKey: .services) {
            services = decodedServices
        } else if let legacyUse = try c.decodeIfPresent(LegacyServerUse.self, forKey: .use) {
            services = legacyUse.services
        } else {
            services = [.claude]
        }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(host, forKey: .host)
        try c.encode(username, forKey: .username)
        try c.encode(sshPort, forKey: .sshPort)
        try c.encodeIfPresent(egressIP, forKey: .egressIP)
        try c.encodeIfPresent(identityFile, forKey: .identityFile)
        try c.encodeIfPresent(hostPin, forKey: .hostPin)
        try c.encodeIfPresent(locale, forKey: .locale)
        try c.encodeIfPresent(account, forKey: .account)
        try c.encodeIfPresent(upstream, forKey: .upstream)
        let sorted = ProxyService.allCases.filter { services.contains($0) }
        try c.encode(sorted, forKey: .services)
    }
    public var endpoint: String { (host.contains(":") ? "[\(host)]" : host) + (sshPort == 22 ? "" : ":\(sshPort)") }
    public var destination: String { "\(username)@\(endpoint)" }
    public var valid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && InputRules.host(host)
        && InputRules.username(username) && (1...65535).contains(sshPort)
        && !services.isEmpty
        && (egressIP == nil || InputRules.ip(egressIP!)) && (hostPin == nil || HostKey.validBlob(hostPin!))
        && (identityFile == nil || (identityFile!.hasPrefix("/") && !identityFile!.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)))
        && (locale?.valid ?? true)
        && (upstream?.valid ?? true)
    }
}

public struct Profiles: Codable, Equatable, Sendable {
    public var activeID: String?
    public var servers: [Profile]
    public var legacyTunnel: Bool?
    public var backupID: String?
    public var geminiID: String?
    public var geminiBackupID: String?
    public var bbID: String?
    public var bbBackupID: String?
    public var privacy: PrivacySettings
    public var active: Profile? { servers.first { $0.id == activeID } }
    public var backup: Profile? { servers.first { $0.id == backupID } }
    public var gemini: Profile? { servers.first { $0.id == geminiID } }
    public var geminiBackup: Profile? { servers.first { $0.id == geminiBackupID } }
    public var bb: Profile? { servers.first { $0.id == bbID } }
    public var bbBackup: Profile? { servers.first { $0.id == bbBackupID } }

    public func activeID(for service: ProxyService) -> String? {
        switch service {
        case .claude: return activeID
        case .antigravity: return geminiID
        case .bb: return bbID
        }
    }

    public mutating func setActiveID(_ id: String?, for service: ProxyService) {
        switch service {
        case .claude: activeID = id
        case .antigravity: geminiID = id
        case .bb: bbID = id
        }
    }

    public func backupID(for service: ProxyService) -> String? {
        switch service {
        case .claude: return backupID
        case .antigravity: return geminiBackupID
        case .bb: return bbBackupID
        }
    }

    public mutating func setBackupID(_ id: String?, for service: ProxyService) {
        switch service {
        case .claude: backupID = id
        case .antigravity: geminiBackupID = id
        case .bb: bbBackupID = id
        }
    }

    public func active(for service: ProxyService) -> Profile? {
        guard let id = activeID(for: service) else { return nil }
        return servers.first { $0.id == id }
    }

    public func backup(for service: ProxyService) -> Profile? {
        guard let id = backupID(for: service) else { return nil }
        return servers.first { $0.id == id }
    }

    public var availableBackups: [Profile] { availableBackups(for: .claude) }
    public var availableGeminiBackups: [Profile] { availableBackups(for: .antigravity) }
    public var availableBBBackups: [Profile] { availableBackups(for: .bb) }

    public func availableBackups(for service: ProxyService) -> [Profile] {
        let current = active(for: service)
        let currentBackupID = backupID(for: service)
        return servers.filter { server in
            guard server.supports(service) else { return false }
            guard server.egressIP != nil else { return false }
            guard let current else { return true }
            if server.id == current.id { return server.id == currentBackupID }
            return server.host.caseInsensitiveCompare(current.host) != .orderedSame || server.sshPort != current.sshPort
        }
    }

    public init(activeID: String? = nil, servers: [Profile] = [], legacyTunnel: Bool? = nil, backupID: String? = nil,
                geminiID: String? = nil, geminiBackupID: String? = nil,
                bbID: String? = nil, bbBackupID: String? = nil,
                privacy: PrivacySettings = PrivacySettings()) {
        self.activeID = activeID; self.servers = servers; self.legacyTunnel = legacyTunnel; self.backupID = backupID
        self.geminiID = geminiID; self.geminiBackupID = geminiBackupID
        self.bbID = bbID; self.bbBackupID = bbBackupID
        self.privacy = privacy
    }
    private enum CodingKeys: String, CodingKey {
        case activeID, servers, legacyTunnel, backupID, geminiID, geminiBackupID, bbID, bbBackupID, privacy
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        activeID = try c.decodeIfPresent(String.self, forKey: .activeID)
        servers = try c.decodeIfPresent([Profile].self, forKey: .servers) ?? []
        legacyTunnel = try c.decodeIfPresent(Bool.self, forKey: .legacyTunnel)
        backupID = try c.decodeIfPresent(String.self, forKey: .backupID)
        geminiID = try c.decodeIfPresent(String.self, forKey: .geminiID)
        geminiBackupID = try c.decodeIfPresent(String.self, forKey: .geminiBackupID)
        bbID = try c.decodeIfPresent(String.self, forKey: .bbID)
        bbBackupID = try c.decodeIfPresent(String.self, forKey: .bbBackupID)
        privacy = try c.decodeIfPresent(PrivacySettings.self, forKey: .privacy) ?? PrivacySettings()
    }
    public var valid: Bool {
        servers.allSatisfy(\.valid) && Set(servers.map(\.id)).count == servers.count
            && privacy.valid
            && ProxyService.allCases.allSatisfy { service in
                (activeID(for: service) == nil || active(for: service)?.supports(service) == true)
                && (backupID(for: service) == nil || backup(for: service)?.supports(service) == true)
            }
    }
}

public enum InputRules {
    public static func normalizedHost(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("[") && trimmed.hasSuffix("]") ? String(trimmed.dropFirst().dropLast()).lowercased() : trimmed.lowercased()
    }
    public static func ip(_ s: String) -> Bool {
        guard !s.contains("\0"), !s.isEmpty else { return false }
        var v4 = in_addr(); var v6 = in6_addr()
        return s.withCString { inet_pton(AF_INET, $0, &v4) == 1 || inet_pton(AF_INET6, $0, &v6) == 1 }
    }
    public static func sameIP(_ a: String, _ b: String) -> Bool {
        var first = in6_addr(); var second = in6_addr()
        if a.withCString({ inet_pton(AF_INET6, $0, &first) }) == 1,
           b.withCString({ inet_pton(AF_INET6, $0, &second) }) == 1 {
            return withUnsafeBytes(of: first) { x in withUnsafeBytes(of: second) { x.elementsEqual($0) } }
        }
        return a == b
    }
    public static func host(_ s: String) -> Bool {
        if ip(s) { return true }
        guard !s.isEmpty, s.utf8.count <= 254 else { return false }
        let name = s.hasSuffix(".") ? String(s.dropLast()) : s
        if name.allSatisfy({ $0.isNumber || $0 == "." }) { return false }
        return name.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { p in
            !p.isEmpty && p.utf8.count <= 63 && p.first != "-" && p.last != "-" &&
                p.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 }
        }
    }
    public static func username(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 64 && !s.hasPrefix("-") &&
            s.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95].contains($0) }
    }
    public static func secret(_ s: String) -> Bool { !s.isEmpty && s.utf8.count <= 4096 && !s.contains(where: { $0.isNewline || $0 == "\0" }) }
    public static func countryCode(_ s: String) -> Bool {
        s.utf8.count == 2 && s.utf8.allSatisfy { (65...90).contains($0) }
    }
    public static func timezone(_ s: String) -> Bool {
        guard !s.isEmpty, s.utf8.count <= 128, !s.hasPrefix("/"), !s.hasSuffix("/"), !s.contains("..") else { return false }
        return s.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [43, 45, 47, 95].contains($0) }
    }
    public static func languageTag(_ s: String) -> Bool {
        guard !s.isEmpty, s.utf8.count <= 35 else { return false }
        return s.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 }
    }
    public static func posixLocale(_ s: String) -> Bool {
        guard !s.isEmpty, s.utf8.count <= 64 else { return false }
        return s.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95].contains($0) }
    }
    public static func userAgent(_ s: String) -> Bool {
        guard !s.isEmpty, s.utf8.count <= 512 else { return false }
        return s.utf8.allSatisfy { (32...126).contains($0) }
    }
}

public struct RelayError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public enum Ports {
    public static let local = 18889
    public static let gemini = 18890
    public static let bb = 18893
    public static let remote = 8888
    public static let proxy = "http://127.0.0.1:\(local)"
    public static let geminiProxy = "http://127.0.0.1:\(gemini)"
    public static let bbProxy = "http://127.0.0.1:\(bb)"
    public static let pac = "http://127.0.0.1:18777/claude.pac"
    public static let egressURL = "https://api4.ipify.org"
    public static let egress6URL = "https://api6.ipify.org"
}
