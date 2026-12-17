import Foundation

public enum PrivacyRedactor {
    public static let hiddenIPPlaceholder = "•••.•••.•••.•••"

    private static let ipv4Regex = try? NSRegularExpression(
        pattern: #"(?<![0-9.])(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(?:\.(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)){3}(?::\d{1,5})?(?![0-9.])"#,
        options: []
    )
    private static let ipv6Regex = try? NSRegularExpression(
        pattern: #"(?<![A-Fa-f0-9:])(?:[A-Fa-f0-9]{0,4}:){2,7}[A-Fa-f0-9]{0,4}(?:%\w+)?(?![A-Fa-f0-9:])"#,
        options: []
    )

    public static func displayIP(_ ip: String?, hidden: Bool) -> String {
        if hidden { return hiddenIPPlaceholder }
        return ip ?? "—"
    }

    public static func displayEndpoint(_ destination: String, hidden: Bool) -> String {
        guard hidden else { return destination }
        if let at = destination.firstIndex(of: "@") {
            return String(destination[...at]) + hiddenIPPlaceholder
        }
        return hiddenIPPlaceholder
    }

    public static func displayDiagnosticLine(_ text: String, server: Profile, hidden: Bool) -> String {
        guard hidden else { return text }
        var redacted = text
        if let ip = server.egressIP, !ip.isEmpty {
            redacted = redacted.replacingOccurrences(of: ip, with: hiddenIPPlaceholder)
        }
        if !server.host.isEmpty {
            redacted = redacted.replacingOccurrences(of: server.host, with: hiddenIPPlaceholder)
        }
        return redactFreeText(redacted, hidden: true)
    }

    public static func redactFreeText(_ text: String, profiles: Profiles? = nil, hidden: Bool) -> String {
        guard hidden, !text.isEmpty else { return text }
        var redacted = text
        if let servers = profiles?.servers {
            var secrets: [String] = []
            for server in servers {
                if let ip = server.egressIP, !ip.isEmpty { secrets.append(ip) }
                if !server.host.isEmpty { secrets.append(server.host) }
                if let up = server.upstream {
                    secrets.append(up.server)
                    if let sni = up.sni, !sni.isEmpty { secrets.append(sni) }
                    if let wsHost = up.wsHost, !wsHost.isEmpty { secrets.append(wsHost) }
                }
            }
            for token in Set(secrets).sorted(by: { $0.count > $1.count }) {
                redacted = redacted.replacingOccurrences(of: token, with: hiddenIPPlaceholder, options: .caseInsensitive)
            }
        }
        if let ipv4Regex {
            let range = NSRange(redacted.startIndex..<redacted.endIndex, in: redacted)
            redacted = ipv4Regex.stringByReplacingMatches(in: redacted, options: [], range: range, withTemplate: hiddenIPPlaceholder)
        }
        if let ipv6Regex {
            let matches = ipv6Regex.matches(in: redacted, options: [], range: NSRange(redacted.startIndex..<redacted.endIndex, in: redacted))
            for match in matches.reversed() {
                guard let range = Range(match.range, in: redacted) else { continue }
                let token = String(redacted[range])
                if token.contains(":"), InputRules.ip(token.replacingOccurrences(of: #"%\w+$"#, with: "", options: .regularExpression)) || token.contains("::") {
                    redacted.replaceSubrange(range, with: hiddenIPPlaceholder)
                }
            }
        }
        return redacted
    }
}
