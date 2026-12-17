import Foundation

public struct TimezoneCheck: Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        case matched(system: String)
        case mismatch(system: String, server: String)
        case unknown
    }

    public let status: Status

    public static func evaluate(system: String = TimeZone.current.identifier, serverTimezone: String?) -> TimezoneCheck {
        guard let serverTimezone, !serverTimezone.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return TimezoneCheck(status: .unknown)
        }
        let cleanServer = serverTimezone.trimmingCharacters(in: .whitespacesAndNewlines)
        if system.caseInsensitiveCompare(cleanServer) == .orderedSame {
            return TimezoneCheck(status: .matched(system: system))
        }
        return TimezoneCheck(status: .mismatch(system: system, server: cleanServer))
    }
}

public struct ExternalDNSCheck: Equatable, Sendable {
    public let proxyColo: String?
    public let directColo: String?

    public var differs: Bool {
        guard let proxyColo, let directColo else { return false }
        return proxyColo != directColo
    }

    public static func measure(port: Int) -> ExternalDNSCheck {
        let args = [
            "-q", "--silent", "--show-error", "--fail", "--proto", "=https",
            "--max-filesize", "1024", "--connect-timeout", "3", "--max-time", "5",
            "--noproxy", "", "--proxy", "http://127.0.0.1:\(port)",
            "https://1.1.1.1/cdn-cgi/trace"
        ]
        let r = Run.call("/usr/bin/curl", args, timeout: 7)
        var proxyColo: String?
        if r.ok {
            for line in r.output.split(whereSeparator: \.isNewline) where line.hasPrefix("colo=") {
                proxyColo = String(line.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }
        return ExternalDNSCheck(proxyColo: proxyColo, directColo: nil)
    }
}

/// Local resolver routes describe potential exposure. They cannot prove the path
/// of a browser's encrypted DNS or a specific DNS query.
public struct LeakCheck: Sendable {
    public enum Path: Equatable, Sendable { case tunnel, local, other, unknown }
    public let dns: Path
    public let ipv6: Path
    public let proxyIPv6: GuardVerdict
    public let route: RouteTrace
    public let externalDNS: ExternalDNSCheck
    public let timezone: TimezoneCheck

    static func path(_ output: String) -> Path {
        let interface = output.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            let parts = line.split(separator: ":")
            guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces) == "interface" else { return nil }
            return parts[1].trimmingCharacters(in: .whitespaces)
        }.first
        guard let interface, !interface.isEmpty else { return .unknown }
        if interface == "lo0" { return .local }
        return ["utun", "ipsec", "ppp", "tun"].contains(where: interface.hasPrefix) ? .tunnel : .other
    }

    static func resolverPath(_ config: String, lookup: (String) -> Path) -> Path {
        let servers = Set(config.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard parts.count == 3, parts[0].hasPrefix("nameserver["), parts[1] == ":",
                  InputRules.ip(String(parts[2])) else { return nil }
            return String(parts[2])
        })
        guard !servers.isEmpty, servers.count <= 16 else { return .unknown }
        let paths = servers.map(lookup)
        if paths.contains(.other) { return .other }
        if paths.contains(.unknown) { return .unknown }
        if paths.contains(.local) { return .local }
        return .tunnel
    }

    public static func measure(expected: String, gateway: UInt16, service: ProxyService = .claude,
                               serverTimezone: String? = nil) async -> Self {
        async let route = RouteTrace.measure(expected: expected, port: Int(gateway), service: service)
        async let v6 = Task.detached(priority: .utility) {
            Probe.measure(port: Int(gateway), timeout: 5, expectedIP: "::")
        }.value
        async let extDNS = Task.detached(priority: .utility) {
            ExternalDNSCheck.measure(port: Int(gateway))
        }.value
        let paths = await Task.detached(priority: .utility) {
            func lookup(_ ip: String) -> Path {
                let args = ["-n", "get", ip.contains(":") || ip == "default" ? "-inet6" : "-inet", ip]
                let result = Run.call("/sbin/route", args, timeout: 2)
                return result.ok ? path(result.output) : .unknown
            }
            let dns = Run.call("/usr/sbin/scutil", ["--dns"], timeout: 3)
            return (dns.ok ? resolverPath(dns.output, lookup: lookup) : .unknown, lookup("default"))
        }.value
        let probe = await v6
        let verdict: GuardVerdict
        if let v6IP = probe.ip, v6IP.contains(":") {
            if expected.contains(":") {
                verdict = RouteTrace.compare(probe, expected: expected)
            } else {
                // Unexpected IPv6 egress returned by a proxy expected to exit over IPv4.
                verdict = .unknownIP
            }
        } else {
            verdict = .unverified
        }
        let tz = TimezoneCheck.evaluate(serverTimezone: serverTimezone)
        return await Self(dns: paths.0, ipv6: paths.1, proxyIPv6: verdict, route: route,
                          externalDNS: extDNS, timezone: tz)
    }
}
