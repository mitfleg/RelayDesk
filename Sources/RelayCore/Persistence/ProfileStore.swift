import Foundation

public struct Paths: Sendable {
    public static let legacyTunnelLabel = "com.mitfleg.claude-tunnel"
    public static let tunnelLabel = "app.relaydesk.tunnel"
    public static let geminiTunnelLabel = "app.relaydesk.gemini-tunnel"
    public static let bbTunnelLabel = "app.relaydesk.bb-tunnel"
    public static let legacyPACLabel = "com.mitfleg.claude-pac"
    public let home: URL
    public let root: URL
    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser, root: URL? = nil) {
        self.home = home
        self.root = root ?? home.appendingPathComponent("Library/Application Support/RelayDesk")
    }
    public var db: URL { root.appendingPathComponent("profiles.json") }
    public var journal: URL { root.appendingPathComponent("switch-journal.json") }
    public var geminiPlist: URL { home.appendingPathComponent("Library/LaunchAgents/\(Self.geminiTunnelLabel).plist") }
    public var bbPlist: URL { home.appendingPathComponent("Library/LaunchAgents/\(Self.bbTunnelLabel).plist") }
    public var previousTunnel: URL { root.appendingPathComponent("previous-tunnel.plist") }
    public var legacyDB: URL { home.appendingPathComponent("Library/Application Support/ClaudeProxyMonitor/servers.json") }
    public var claudeConfig: URL { home.appendingPathComponent(".claude/settings.json") }
    public func label(_ legacy: Bool) -> String { legacy ? Self.legacyTunnelLabel : Self.tunnelLabel }
    public func plist(_ legacy: Bool) -> URL { home.appendingPathComponent("Library/LaunchAgents/\(label(legacy)).plist") }
    public var keys: URL { root.appendingPathComponent("Keys", isDirectory: true) }
    public var pins: URL { root.appendingPathComponent("HostKeys", isDirectory: true) }
    public var upstreams: URL { root.appendingPathComponent("Upstreams", isDirectory: true) }
}
public struct ProfileStore: Sendable {
    public let paths: Paths
    public init(_ paths: Paths = Paths()) { self.paths = paths }

    public func load(persistMigration: Bool = true) throws -> Profiles {
        if FileManager.default.fileExists(atPath: paths.db.path) {
            let db = try JSONDecoder().decode(Profiles.self, from: Data(contentsOf: paths.db))
            guard db.valid else { throw RelayError("Сохранённые профили повреждены. Исходный файл оставлен на месте.") }
            return db
        }

        let legacyFile = FileManager.default.fileExists(atPath: paths.legacyDB.path)
        var db = legacyFile ? try JSONDecoder().decode(Profiles.self, from: Data(contentsOf: paths.legacyDB)) : Profiles()
        guard db.valid else { throw RelayError("Не удалось импортировать профили версии 1.1. Исходный файл оставлен на месте.") }
        let legacyPlist = paths.plist(true)
        if FileManager.default.fileExists(atPath: legacyPlist.path) {
            let data = try Data(contentsOf: legacyPlist)
            guard let target = Self.legacyTarget(data) else {
                throw RelayError("Формат старого SSH-туннеля не распознан. Конфигурация не изменена.")
            }
            db.legacyTunnel = true
            let match = db.servers.first { p in
                p.host.caseInsensitiveCompare(target.host) == .orderedSame && p.sshPort == target.sshPort &&
                p.username == target.username && p.identityFile == target.identityFile
            }
            if let match { db.activeID = match.id } else {
                db.servers.append(target); db.activeID = target.id
            }
        } else if legacyFile {
            // Import profiles when the monitor exists but its tunnel was removed.
            db.activeID = nil
        }
        if persistMigration && (legacyFile || db.legacyTunnel == true) { try save(db) }
        return db
    }

    static func legacyTarget(_ data: Data) -> Profile? {
        guard let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              plist["Label"] as? String == Paths.legacyTunnelLabel,
              let args = plist["ProgramArguments"] as? [String], args.first == "/usr/bin/ssh",
              args.contains("127.0.0.1:18889:127.0.0.1:8888"),
              let endpoint = args.last else { return nil }
        let parts = endpoint.split(separator: "@", maxSplits: 1).map(String.init)
        func option(_ key: String) -> String? {
            guard let i = args.lastIndex(of: key), args.indices.contains(i + 1) else { return nil }
            return args[i + 1]
        }
        let host = InputRules.normalizedHost(parts.last ?? "")
        let profile = Profile(name: "Импортированный VPS", host: host,
                              username: parts.count == 2 ? parts[0] : (option("-l") ?? NSUserName()),
                              sshPort: Int(option("-p") ?? "22") ?? 0, identityFile: option("-i"))
        return profile.valid ? profile : nil
    }

    public func save(_ db: Profiles) throws {
        guard db.valid else { throw RelayError("Некорректные данные профилей. Изменения не сохранены.") }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try Run.atomic(encoder.encode(db), at: paths.db)
    }
}
