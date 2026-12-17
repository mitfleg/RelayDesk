import Foundation

/// Only store comparisons. The diagnostic report must not include IP addresses.
public struct RouteTrace: Sendable, Equatable {
    static let hosts = ["claude.ai", "api.anthropic.com"]
    public let web: GuardVerdict
    public let api: GuardVerdict

    public var verdict: GuardVerdict {
        if web == .unknownIP || api == .unknownIP { return .unknownIP }
        return web == .allowed && api == .allowed ? .allowed : .unverified
    }

    static func compare(_ probe: Probe, expected: String) -> GuardVerdict {
        guard probe.proxyResponded, let ip = probe.ip, InputRules.ip(ip), InputRules.ip(expected) else {
            return .unverified
        }
        return InputRules.sameIP(ip, expected) ? .allowed : .unknownIP
    }

    public static func measure(expected: String, port: Int = Ports.local, service: ProxyService = .claude) async -> Self {
        @Sendable func check(_ host: String) async -> GuardVerdict {
            await Task.detached(priority: .utility) {
                let probe = Probe.requestIP(port, 5, "https://\(host)/cdn-cgi/trace", true)
                return compare(probe, expected: expected)
            }.value
        }
        if service != .claude {
            async let primary = Task.detached(priority: .utility) {
                compare(Probe.measure(port: port, timeout: 5, expectedIP: expected), expected: expected)
            }.value
            async let alternate = check("www.cloudflare.com")
            return await Self(web: primary, api: alternate)
        }
        async let web = check(hosts[0])
        async let api = check(hosts[1])
        return await Self(web: web, api: api)
    }
}
