import Foundation

public struct Probe: Equatable, Sendable {
    public var proxyResponded: Bool
    public var ip: String?
    public var milliseconds: Int?
    public var detail: String
    // An HTTP refusal still proves the SSH forward reached the proxy.
    private var connectRejected = false
    var transportFailed: Bool { !proxyResponded && !connectRejected && ip == nil }
    public init(proxyResponded: Bool, ip: String?, milliseconds: Int?, detail: String = "") {
        self.proxyResponded = proxyResponded; self.ip = ip; self.milliseconds = milliseconds; self.detail = detail
    }

    public func require(_ expected: String?) throws {
        guard let ip, proxyResponded else { throw RelayError("Прокси не вернул публичный IP.") }
        if let expected, !InputRules.sameIP(expected, ip) {
            throw RelayError("Ожидаемый IP: \(expected). Прокси вернул \(ip).")
        }
    }

    static func measure(port: Int = Ports.local, timeout: Int = 7, expectedIP: String? = nil,
                        attempt: Int = 0, request: IPRequest = requestIP) -> Probe {
        // SSH startup alternates only when checking an already known IPv4.
        if !attempt.isMultiple(of: 2), let expectedIP, InputRules.ip(expectedIP), !expectedIP.contains(":") {
            return request(port, timeout, "https://www.cloudflare.com/cdn-cgi/trace", true)
        }
        return request(port, timeout, expectedIP?.contains(":") == true ? Ports.egress6URL : Ports.egressURL, false)
    }

    typealias IPRequest = (_ port: Int, _ timeout: Int, _ url: String, _ trace: Bool) -> Probe

    static func monitor(port: Int = Ports.local, expectedIP: String?, allowIPv4Discovery: Bool = false,
                        request: IPRequest = requestIP) -> Probe {
        let useIPv4 = expectedIP.map { InputRules.ip($0) && !$0.contains(":") } ?? allowIPv4Discovery
        guard useIPv4 else {
            return request(port, 7, expectedIP?.contains(":") == true ? Ports.egress6URL : Ports.egressURL, false)
        }
        let primary = request(port, 5, Ports.egressURL, false)
        // A valid but unexpected IP is evidence of a route mismatch.
        guard primary.ip == nil else { return primary }
        var alternate = request(port, 3, "https://www.cloudflare.com/cdn-cgi/trace", true)
        if alternate.ip != nil {
            alternate.detail = "Исходящий IP проверен через Cloudflare."
            return alternate
        }
        var unverified = alternate.proxyResponded ? alternate : primary
        unverified.connectRejected = !unverified.proxyResponded && (primary.connectRejected || alternate.connectRejected)
        unverified.detail = "Оба сервиса проверки не подтвердили исходящий IP."
        return unverified
    }

    static func requestIP(_ port: Int, _ timeout: Int, _ url: String, _ trace: Bool) -> Probe {
        let started = ProcessInfo.processInfo.systemUptime
        let r = Run.call("/usr/bin/curl", ["-q", "--silent", "--show-error", "--fail", "--proto", "=https", "--max-filesize", "512",
                          "--connect-timeout", String(min(3, timeout)), "--max-time", String(timeout),
                          "--noproxy", "", "--proxy", "http://127.0.0.1:\(port)",
                          "--write-out", "\nRD:%{http_connect}:%{http_code}", url], timeout: Double(timeout + 2))
        return parse(r, millis: Int((ProcessInfo.processInfo.systemUptime - started) * 1000), trace: trace,
                     serviceTrace: RouteTrace.hosts.contains(URL(string: url)?.host ?? ""))
    }

    static func parse(_ r: CommandResult, millis: Int, trace: Bool = false, serviceTrace: Bool = false) -> Probe {
        guard let line = r.output.split(whereSeparator: \.isNewline).last(where: { $0.hasPrefix("RD:") }) else {
            return Probe(proxyResponded: false, ip: nil, milliseconds: nil, detail: "Прокси не ответил на проверку HTTPS.")
        }
        let segments = line.split(separator: ":")
        let accepted = segments.count == 3 && segments[1] == "200"
        let body = r.output.components(separatedBy: "\nRD:").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var candidate = body
        if trace {
            let addresses = body.split(whereSeparator: \.isNewline).filter { $0.hasPrefix("ip=") }
            candidate = addresses.count == 1 ? String(addresses[0].dropFirst(3)) : ""
            if !serviceTrace && candidate.contains(":") { candidate = "" }
        }
        let good = accepted && r.ok && segments[2] == "200" && InputRules.ip(candidate)
        var probe = Probe(proxyResponded: accepted, ip: good ? candidate : nil, milliseconds: good ? millis : nil,
                          detail: good ? "HTTPS через локальный прокси" : accepted ? "CONNECT прошёл, но исходящий IP проверить не удалось." : "Прокси не принял запрос HTTPS CONNECT.")
        if !accepted, segments.count == 3, let status = Int(segments[1]), (100...599).contains(status) {
            probe.connectRejected = true
        }
        return probe
    }
}
