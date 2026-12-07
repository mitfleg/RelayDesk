import Foundation
import Darwin

public enum ServerUse: String, Codable, CaseIterable, Identifiable, Sendable {
    case claude, gemini, both

    public var id: Self { self }
    public var supportsClaude: Bool { self == .claude || self == .both }
    public var supportsGemini: Bool { self == .gemini || self == .both }
    public var title: String {
        switch self {
        case .claude: return "Claude"
        case .gemini: return "Gemini (Antigravity)"
        case .both: return "Claude и Gemini"
        }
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
    public var use: ServerUse
    public init(id: String = UUID().uuidString, name: String, host: String, username: String,
                sshPort: Int = 22, egressIP: String? = nil, identityFile: String? = nil, hostPin: String? = nil,
                use: ServerUse = .claude) {
        self.id = id; self.name = name; self.host = host; self.username = username
        self.sshPort = sshPort; self.egressIP = egressIP; self.identityFile = identityFile; self.hostPin = hostPin
        self.use = use
    }
    private enum CodingKeys: String, CodingKey {
        case id, name, host, username, sshPort, egressIP, identityFile, hostPin, use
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
        use = try c.decodeIfPresent(ServerUse.self, forKey: .use) ?? .claude
    }
    public var endpoint: String { (host.contains(":") ? "[\(host)]" : host) + (sshPort == 22 ? "" : ":\(sshPort)") }
    public var destination: String { "\(username)@\(endpoint)" }
    public var valid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && InputRules.host(host)
        && InputRules.username(username) && (1...65535).contains(sshPort)
        && (egressIP == nil || InputRules.ip(egressIP!)) && (hostPin == nil || HostKey.validBlob(hostPin!))
        && (identityFile == nil || (identityFile!.hasPrefix("/") && !identityFile!.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)))
    }
}

public struct Profiles: Codable, Equatable, Sendable {
    public var activeID: String?
    public var servers: [Profile]
    public var legacyTunnel: Bool?
    public var backupID: String?
    public var geminiID: String?
    public var geminiBackupID: String?
    public var active: Profile? { servers.first { $0.id == activeID } }
    public var backup: Profile? { servers.first { $0.id == backupID } }
    public var gemini: Profile? { servers.first { $0.id == geminiID } }
    public var geminiBackup: Profile? { servers.first { $0.id == geminiBackupID } }
    public var availableBackups: [Profile] {
        availableBackups(for: active, backupID: backupID, supports: \.use.supportsClaude)
    }
    public var availableGeminiBackups: [Profile] {
        availableBackups(for: gemini, backupID: geminiBackupID, supports: \.use.supportsGemini)
    }
    private func availableBackups(for active: Profile?, backupID: String?, supports: KeyPath<Profile, Bool>) -> [Profile] {
        servers.filter { server in
            guard server[keyPath: supports] else { return false }
            guard server.egressIP != nil else { return false }
            guard let active else { return true }
            if server.id == active.id { return server.id == backupID }
            return server.host.caseInsensitiveCompare(active.host) != .orderedSame || server.sshPort != active.sshPort
        }
    }

    public init(activeID: String? = nil, servers: [Profile] = [], legacyTunnel: Bool? = nil, backupID: String? = nil,
                geminiID: String? = nil, geminiBackupID: String? = nil) {
        self.activeID = activeID; self.servers = servers; self.legacyTunnel = legacyTunnel; self.backupID = backupID
        self.geminiID = geminiID; self.geminiBackupID = geminiBackupID
    }
    public var valid: Bool {
        servers.allSatisfy(\.valid) && Set(servers.map(\.id)).count == servers.count
            && (activeID == nil || active?.use.supportsClaude == true)
            && (backupID == nil || backup?.use.supportsClaude == true)
            && (geminiID == nil || gemini?.use.supportsGemini == true)
            && (geminiBackupID == nil || geminiBackup?.use.supportsGemini == true)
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
}

public struct RelayError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public enum Ports {
    public static let local = 18889
    public static let gemini = 18890
    public static let remote = 8888
    public static let proxy = "http://127.0.0.1:\(local)"
    public static let geminiProxy = "http://127.0.0.1:\(gemini)"
    public static let pac = "http://127.0.0.1:18777/claude.pac"
    public static let egressURL = "https://api4.ipify.org"
    public static let egress6URL = "https://api6.ipify.org"
}
