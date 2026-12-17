import Foundation
import SystemConfiguration

public struct Routes: Equatable, Sendable {
    public var codeConfigured: Bool
    public var pacService: Bool
    public var pacEffective: Bool
    public var wifiPAC: Bool
    public var pacAgent: Bool
    public init(codeConfigured: Bool = false, pacService: Bool = false, pacEffective: Bool = false,
                wifiPAC: Bool = false, pacAgent: Bool = false) {
        self.codeConfigured = codeConfigured; self.pacService = pacService; self.pacEffective = pacEffective
        self.wifiPAC = wifiPAC; self.pacAgent = pacAgent
    }
}

public enum Routing {
    static func measure(_ paths: Paths) -> Routes {
        let prefs = SCDynamicStoreCopyProxies(nil) as? [String: Any] ?? [:]
        let effective = (prefs[kSCPropNetProxiesProxyAutoConfigEnable as String] as? Int) == 1 &&
            (prefs[kSCPropNetProxiesProxyAutoConfigURLString as String] as? String) == Ports.pac
        let pacAgent = Launchd().running(Paths.legacyPACLabel)
        let pac = Run.call("/usr/bin/curl", ["-q", "-fsS", "--max-time", "2", "--max-filesize", "65536",
                           "--noproxy", "*", Ports.pac], timeout: 3)
        let wifi = Run.call("/usr/sbin/networksetup", ["-getautoproxyurl", "Wi-Fi"], timeout: 3)
        return Routes(codeConfigured: codeConfigured(paths), pacService: pac.ok && pac.output.contains("PROXY 127.0.0.1:18889"),
                      pacEffective: effective, wifiPAC: wifi.ok && wifi.output.contains("Enabled: Yes") && wifi.output.contains(Ports.pac),
                      pacAgent: pacAgent)
    }

    public static func codeConfigured(_ paths: Paths) -> Bool {
        guard let data = try? Data(contentsOf: paths.claudeConfig),
              let doc = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let env = doc["env"] as? [String: Any] else { return false }
        let values = ["HTTP_PROXY", "HTTPS_PROXY"]
        let standard = values.allSatisfy { env[$0] as? String == Ports.proxy }
        let lowerCaseMatches = values.allSatisfy { env[$0.lowercased()] == nil || env[$0.lowercased()] as? String == Ports.proxy }
        let bypass = ["NO_PROXY", "no_proxy"].compactMap { env[$0] as? String }.joined(separator: ",")
            .lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        return standard && lowerCaseMatches && !bypass.contains(where: { s in
            let suffix = s.trimmingCharacters(in: CharacterSet(charactersIn: ".*"))
            return s == "*" || (!suffix.isEmpty && ["api.anthropic.com", "claude.ai", "console.anthropic.com"].contains {
                $0 == suffix || $0.hasSuffix("." + suffix) || s.hasPrefix($0 + ":")
            })
        })
    }

    public static func configureCode(_ paths: Paths) throws {
        let url = paths.claudeConfig
        let diskFile = FileManager.default.fileExists(atPath: url.path)
        let data = diskFile ? try Data(contentsOf: url) : Data("{}".utf8)
        guard var original = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              original["env"] == nil || original["env"] is [String: Any] else {
            throw RelayError("Не удалось прочитать настройки Claude Code как JSON. Файл не изменён.")
        }
        var env = original["env"] as? [String: Any] ?? [:]
        for key in ["HTTPS_PROXY", "HTTP_PROXY", "ALL_PROXY"] {
            env[key] = Ports.proxy
            if env[key.lowercased()] != nil { env[key.lowercased()] = Ports.proxy }
        }
        env["NO_PROXY"] = ""
        if env["no_proxy"] != nil { env["no_proxy"] = "" }
        env["NODE_USE_ENV_PROXY"] = "1"
        let profiles = (try? ProfileStore(paths).load()) ?? Profiles()
        let desired = ClientLaunchConfig.environment(for: .claude, proxyURL: Ports.proxy,
                                                     profiles: profiles, includeLocalhostBypass: false)
        for key in ClientLaunchConfig.managedCodeEnvKeys {
            if let value = desired[key] {
                env[key] = value
            } else {
                env.removeValue(forKey: key)
            }
        }
        original["env"] = env
        let next = try JSONSerialization.data(withJSONObject: original, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        if diskFile {
            let backup = url.deletingLastPathComponent().appendingPathComponent("settings.relaydesk-\(UUID().uuidString).backup")
            // Settings may contain unrelated secrets. Create the backup with its final permissions.
            let fd = open(backup.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
            guard fd >= 0 else { throw RelayError("Не удалось создать защищённую копию настроек Claude Code.") }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            try file.write(contentsOf: data); try file.close()
        }
        try Run.atomic(next, at: url)
    }

    public static func checkAnthropic() throws {
        let r = Run.call("/usr/bin/curl", ["-q", "-sS", "-o", "/dev/null", "--max-time", "10",
                           "--noproxy", "", "--proxy", Ports.proxy, "--write-out", "%{http_connect} %{http_code}",
                           "https://api.anthropic.com/v1/models"], timeout: 12)
        let parts = r.output.split(whereSeparator: \.isWhitespace)
        guard r.ok, parts.count == 2, parts[0] == "200", let http = Int(parts[1]), (200..<500).contains(http) else {
            throw RelayError("API не ответил через этот прокси.")
        }
    }
}
