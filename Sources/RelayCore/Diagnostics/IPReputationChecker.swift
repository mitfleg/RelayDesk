import Foundation

public struct IPReputationReport: Equatable, Sendable {
    public enum RiskLevel: String, Equatable, Sendable {
        case clean = "Чистый"
        case warning = "Повышенный риск"
        case listed = "В блоклистах"
        case unknown = "Не проверен"
    }

    public let risk: RiskLevel
    public let hits: [String]
    public let checkedLists: Int
    public let organization: String?
    public let country: String?

    public init(risk: RiskLevel, hits: [String], checkedLists: Int, organization: String?, country: String?) {
        self.risk = risk
        self.hits = hits
        self.checkedLists = checkedLists
        self.organization = organization
        self.country = country
    }
}

public enum IPReputationChecker {
    private static let cacheTTL: TimeInterval = 6 * 3600

    public struct Feed: Sendable {
        public let name: String
        public let fileName: String
        public let url: String
    }

    public static let feeds: [Feed] = [
        Feed(name: "Spamhaus DROP", fileName: "spamhaus-drop.txt",
             url: "https://www.spamhaus.org/drop/drop.txt"),
        Feed(name: "FireHOL Level 1", fileName: "firehol-level1.netset",
             url: "https://iplists.firehol.org/files/firehol_level1.netset"),
        Feed(name: "Tor Exit Nodes", fileName: "tor-exits.txt",
             url: "https://check.torproject.org/torbulkexitlist"),
    ]

    public static func check(ip: String, port: Int, paths: Paths = Paths()) async -> IPReputationReport {
        guard InputRules.ip(ip) else {
            return IPReputationReport(risk: .unknown, hits: [], checkedLists: 0, organization: nil, country: nil)
        }
        let cacheDir = paths.root.appendingPathComponent("Cache/ip-lists", isDirectory: true)
        return await Task.detached(priority: .utility) {
            async let meta = fetchOrganization(port: port)
            var hits: [String] = []
            var loadedLists = 0
            for feed in feeds {
                if let body = loadOrFetchFeed(feed, cacheDir: cacheDir, port: port) {
                    loadedLists += 1
                    let rules = parseFeed(body)
                    if rules.contains(where: { $0.contains(ip) }) {
                        hits.append(feed.name)
                    }
                }
            }
            let info = await meta
            let risk: IPReputationReport.RiskLevel
            if loadedLists == 0 {
                risk = .unknown
            } else if !hits.isEmpty {
                risk = .listed
            } else if loadedLists < feeds.count {
                risk = .warning
            } else {
                risk = .clean
            }
            return IPReputationReport(risk: risk, hits: hits, checkedLists: loadedLists,
                                      organization: info.org, country: info.country)
        }.value
    }

    public static func parseFeed(_ content: String) -> [IPRule] {
        var rules: [IPRule] = []
        rules.reserveCapacity(1024)
        for rawLine in content.split(whereSeparator: \.isNewline) {
            var line = String(rawLine)
            if let comment = line.firstIndex(of: "#") { line = String(line[..<comment]) }
            if let semi = line.firstIndex(of: ";") { line = String(line[..<semi]) }
            let token = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty else { continue }
            if let rule = try? IPRule.parse(token) {
                rules.append(rule)
            }
        }
        return rules
    }

    private static func loadOrFetchFeed(_ feed: Feed, cacheDir: URL, port: Int) -> String? {
        let file = cacheDir.appendingPathComponent(feed.fileName)
        if let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
           let modified = attrs[.modificationDate] as? Date,
           Date().timeIntervalSince(modified) < cacheTTL,
           let cached = try? String(contentsOf: file, encoding: .utf8), !cached.isEmpty {
            return cached
        }
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let temp = cacheDir.appendingPathComponent("\(feed.fileName).tmp-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        let result = Run.call("/usr/bin/curl", [
            "-q", "--silent", "--show-error", "--fail", "--location", "--proto", "=https",
            "--max-filesize", "5242880",
            "--connect-timeout", "5", "--max-time", "15",
            "--noproxy", "", "--proxy", "http://127.0.0.1:\(port)",
            "-o", temp.path,
            feed.url
        ], timeout: 18)
        guard result.ok,
              let data = try? Data(contentsOf: temp),
              !data.isEmpty,
              let text = String(data: data, encoding: .utf8) else {
            return try? String(contentsOf: file, encoding: .utf8)
        }
        try? Run.atomic(data, at: file, permissions: 0o600)
        return text
    }

    private static func fetchOrganization(port: Int) -> (org: String?, country: String?) {
        let r = Run.call("/usr/bin/curl", [
            "-q", "--silent", "--show-error", "--fail", "--proto", "=https",
            "--max-filesize", "16384",
            "--connect-timeout", "4", "--max-time", "7",
            "--noproxy", "", "--proxy", "http://127.0.0.1:\(port)",
            "https://ipinfo.io/json"
        ], timeout: 9)
        guard r.ok,
              let obj = (try? JSONSerialization.jsonObject(with: Data(r.output.utf8))) as? [String: Any],
              let reported = obj["ip"] as? String, InputRules.ip(reported) else {
            return (nil, nil)
        }
        return (obj["org"] as? String, obj["country"] as? String)
    }
}
