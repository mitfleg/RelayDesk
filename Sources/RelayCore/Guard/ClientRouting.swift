import CryptoKit
import Foundation

/// The browser routes, Desktop proxy, and optional local Code policy share one profile.
public enum ClientRouting {
    public static let identifier = "app.relaydesk.mac.client-routing"
    public static let appDomain = "app.relaydesk.mac"
    public static let marker = "ManagedClientRoutingKey"
    public static let chrome = "com.google.Chrome"
    public static let desktop = "com.anthropic.claudefordesktop"
    public static let claudeCode = "com.anthropic.claudecode"
    public static let safari = "com.apple.Safari"
    public static let domains = ["claude.ai", "claude.com", "anthropic.com", "claudeusercontent.com",
                                 "claude.app", "claudemcpcontent.com", "clau.de"]
    public static let desktopPort: UInt16 = 18892
    public static let relayPort: UInt16 = 19943
    public static let checkPort: UInt16 = 19944
    public static let desktopURL = "http://127.0.0.1:\(desktopPort)"
    public static let legacyLocalCodeProfileName = "RelayDesk — локальные команды Claude Code"
    private static let legacyLocalCodeMarker = "ManagedLocalClaudeCode"
    private static let localCodeMarker = "ManagedClientRoutingLocalCode"

    public enum LocalCodeState: Equatable { case available, included, legacyProfile, managedElsewhere }

    public static func runtime(_ paths: Paths) -> URL { paths.root.appendingPathComponent("Mihomo") }

    public static func identity(in paths: Paths) throws -> Data {
        let url = runtime(paths).appendingPathComponent("relay-key.der")
        if FileManager.default.fileExists(atPath: url.path) {
            return try P256.Signing.PrivateKey(derRepresentation: Data(contentsOf: url)).publicKey.derRepresentation
        }
        let key = P256.Signing.PrivateKey()
        try Run.atomic(key.derRepresentation, at: url)
        return key.publicKey.derRepresentation
    }

    public static func fingerprint(_ publicKey: Data) -> String {
        Data(SHA256.hash(data: publicKey)).base64EncodedString()
    }

    public static func verificationScope(publicKey: Data, domains: [String] = domains) -> String {
        let settings = chromeSettings(domains: domains)
        let parts = [identifier, fingerprint(publicKey), desktopURL, String(relayPort),
                     settings["ProxyPacUrl"] as? String ?? ""] + domains
        return fingerprint(Data(parts.joined(separator: "\n").utf8))
    }

    public static var chromeSettings: [String: Any] {
        chromeSettings(domains: domains)
    }

    public static func chromeSettings(domains: [String]) -> [String: Any] {
        let list = domains.map { "\"\($0)\"" }.joined(separator: ",")
        let script = """
        function FindProxyForURL(url, host) {
          var names = [\(list)];
          host = host.toLowerCase().replace(/\\.$/, "");
          for (var i = 0; i < names.length; i++) {
            if (host === names[i] || dnsDomainIs(host, "." + names[i])) return "PROXY 127.0.0.1:\(MihomoRouting.port)";
          }
          return "DIRECT";
        }
        """
        let pac = "data:application/x-ns-proxy-autoconfig;base64," + Data(script.utf8).base64EncodedString()
        return ["ProxyMode": "pac_script", "ProxyPacUrl": pac, "ProxyPacMandatory": true]
    }

    private static func previousPayloads(_ profile: Data?) -> [[String: Any]] {
        guard let profile,
              let previous = try? PropertyListSerialization.propertyList(from: profile, format: nil) as? [String: Any],
              previous["PayloadIdentifier"] as? String == identifier else { return [] }
        return [previous] + (previous["PayloadContent"] as? [[String: Any]] ?? [])
    }

    public static func profile(publicKey: Data, shellExecutable: URL? = nil,
                               replacing previousProfile: Data? = nil,
                               domains: [String] = domains) throws -> Data {
        _ = try P256.Signing.PublicKey(derRepresentation: publicKey)
        let resolvedDomains = domains.isEmpty ? Self.domains : domains
        let previous = previousPayloads(previousProfile)
        func payload(_ type: String, _ id: String, _ name: String, _ fields: [String: Any]) -> [String: Any] {
            let uuid = previous.first { $0["PayloadIdentifier"] as? String == id && $0["PayloadType"] as? String == type }?["PayloadUUID"] as? String
            var result = fields
            result["PayloadType"] = type
            result["PayloadIdentifier"] = id
            result["PayloadUUID"] = uuid.flatMap(UUID.init(uuidString:))?.uuidString ?? UUID().uuidString
            result["PayloadVersion"] = 1
            result["PayloadDisplayName"] = name
            return result
        }
        var identity: [String: Any] = [marker: fingerprint(publicKey)]
        if shellExecutable != nil { identity[localCodeMarker] = true }
        var contents = [
            payload("com.apple.relay.managed", identifier + ".relay", "Маршрут Safari", [
                "MatchDomains": resolvedDomains, "AllowDNSFailover": false,
                "Relays": [["HTTP2RelayURL": "https://127.0.0.1:\(relayPort)", "RawPublicKeys": [publicKey]]]
            ]),
            payload(chrome, identifier + ".chrome", "Маршрут ИИ в Chrome", [
                "ProxySettings": chromeSettings(domains: resolvedDomains),
                "WebRtcIPHandling": "disable_non_proxied_udp",
            ]),
            payload(desktop, identifier + ".desktop", "Прокси Claude Desktop", ["egressProxyUrl": desktopURL]),
            payload(appDomain, identifier + ".identity", "Ключ RelayDesk", identity),
        ]
        var description = "Claude Desktop и домены Claude в Chrome и Safari используют локальный шлюз RelayDesk. Остальные сайты Chrome используют сетевой маршрут macOS."
        if let shellExecutable {
            contents.append(payload(claudeCode, identifier + ".code", "Локальные команды Claude Code", [
                "parentSettingsBehavior": "merge",
                "sandbox": ["enabled": false],
                "env": ["CLAUDE_CODE_SHELL_PREFIX": shellExecutable.path],
            ]))
            description += " Профиль отключает песочницу команд в локальных сессиях Claude Code этой учётной записи Mac. Команды получают права текущего пользователя."
        }
        let result = payload("Configuration", identifier, "RelayDesk — защита Claude", [
            "PayloadScope": "User", "PayloadContent": contents, "PayloadRemovalDisallowed": false,
            "PayloadDescription": description,
        ])
        return try PropertyListSerialization.data(fromPropertyList: result, format: .xml, options: 0)
    }

    public static func localCodeState() -> LocalCodeState {
        if managed(legacyLocalCodeMarker, appDomain) as? Bool == true { return .legacyProfile }
        if managed(localCodeMarker, appDomain) as? Bool == true { return .included }
        let files = FileManager.default
        let root = URL(fileURLWithPath: "/Library/Application Support/ClaudeCode", isDirectory: true)
        let preferences = URL(fileURLWithPath: "/Library/Managed Preferences", isDirectory: true)
        let dropIns = root.appendingPathComponent("managed-settings.d", isDirectory: true)
        let hasDropIns = (try? files.contentsOfDirectory(atPath: dropIns.path))?.contains { $0.hasSuffix(".json") && !$0.hasPrefix(".") } ?? false
        let managedFiles = [root.appendingPathComponent("managed-settings.json"),
                            preferences.appendingPathComponent(claudeCode + ".plist"),
                            preferences.appendingPathComponent(NSUserName()).appendingPathComponent(claudeCode + ".plist")]
        if hasDropIns || managedFiles.contains(where: { files.fileExists(atPath: $0.path) }) ||
            ["env", "sandbox", "permissions", "parentSettingsBehavior"].contains(where: { managed($0, claudeCode) != nil }) {
            return .managedElsewhere
        }
        return .available
    }

    public static func managed(_ key: String, _ domain: String) -> Any? {
        guard CFPreferencesAppValueIsForced(key as CFString, domain as CFString) else { return nil }
        return CFPreferencesCopyAppValue(key as CFString, domain as CFString)
    }

    public static func applied(publicKey: Data, domains: [String] = domains) -> Bool {
        let resolvedDomains = domains.isEmpty ? Self.domains : domains
        guard managed(marker, appDomain) as? String == fingerprint(publicKey),
              managed("egressProxyUrl", desktop) as? String == desktopURL,
              managed("egressProxyPacUrl", desktop) == nil,
              let chromeValues = managed("ProxySettings", chrome) as? NSDictionary else { return false }
        return chromeValues.isEqual(to: chromeSettings(domains: resolvedDomains))
    }
}
