import Foundation

public struct AIRouteEntry: Equatable, Sendable, Identifiable {
    public enum Status: Equatable, Sendable {
        case verified(ms: Int)
        case reachable(ms: Int)
        case slow(ms: Int)
        case ipMismatch
        case geoBlockedOrDenied(httpCode: Int)
        case unreachable
    }

    public let id: String
    public let title: String
    public let host: String
    public let status: Status

    public init(id: String, title: String, host: String, status: Status) {
        self.id = id
        self.title = title
        self.host = host
        self.status = status
    }
}

public enum AIRouteMatrix {
    public struct Target: Sendable {
        public let id: String
        public let title: String
        public let host: String
        public let url: String
        public let isTrace: Bool
        public let expectAuthChallenge: Bool
    }

    public static let targets: [Target] = [
        Target(id: "claude-web", title: "Claude Web", host: "claude.ai",
               url: "https://claude.ai/cdn-cgi/trace", isTrace: true, expectAuthChallenge: false),
        Target(id: "claude-api", title: "Anthropic API", host: "api.anthropic.com",
               url: "https://api.anthropic.com/cdn-cgi/trace", isTrace: true, expectAuthChallenge: false),
        Target(id: "chatgpt-web", title: "ChatGPT", host: "chatgpt.com",
               url: "https://chatgpt.com/cdn-cgi/trace", isTrace: true, expectAuthChallenge: false),
        Target(id: "openai-api", title: "OpenAI API", host: "api.openai.com",
               url: "https://api.openai.com/v1/models", isTrace: false, expectAuthChallenge: true),
        Target(id: "perplexity", title: "Perplexity", host: "www.perplexity.ai",
               url: "https://www.perplexity.ai/cdn-cgi/trace", isTrace: true, expectAuthChallenge: false),
        Target(id: "gemini", title: "Google Gemini", host: "gemini.google.com",
               url: "https://gemini.google.com/app", isTrace: false, expectAuthChallenge: false),
    ]

    public static func measureAll(expectedIP: String?, port: Int) async -> [AIRouteEntry] {
        await withTaskGroup(of: (Int, AIRouteEntry).self) { group in
            for (index, target) in targets.enumerated() {
                group.addTask(priority: .utility) {
                    let result = fetch(target: target, port: port)
                    let entry = classify(target: target, result: result.command,
                                         millis: result.millis, expectedIP: expectedIP)
                    return (index, entry)
                }
            }
            var collected: [(Int, AIRouteEntry)] = []
            for await item in group { collected.append(item) }
            return collected.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    public static func classify(target: Target, result: CommandResult,
                                millis: Int, expectedIP: String?) -> AIRouteEntry {
        guard let marker = result.output.split(whereSeparator: \.isNewline).last(where: { $0.hasPrefix("RD:") }) else {
            return AIRouteEntry(id: target.id, title: target.title, host: target.host, status: .unreachable)
        }
        let segments = marker.split(separator: ":")
        guard segments.count == 3, segments[1] == "200", let code = Int(segments[2]), code > 0 else {
            return AIRouteEntry(id: target.id, title: target.title, host: target.host, status: .unreachable)
        }

        if target.isTrace {
            let body = result.output.components(separatedBy: "\nRD:").first ?? ""
            let ipLines = body.split(whereSeparator: \.isNewline).filter { $0.hasPrefix("ip=") }
            if code == 200, ipLines.count == 1 {
                let seenIP = String(ipLines[0].dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines)
                if let expectedIP, InputRules.ip(expectedIP), InputRules.ip(seenIP) {
                    if !InputRules.sameIP(seenIP, expectedIP) {
                        return AIRouteEntry(id: target.id, title: target.title, host: target.host, status: .ipMismatch)
                    }
                    return AIRouteEntry(id: target.id, title: target.title, host: target.host,
                                        status: millis > 1500 ? .slow(ms: millis) : .verified(ms: millis))
                }
                if InputRules.ip(seenIP) {
                    return AIRouteEntry(id: target.id, title: target.title, host: target.host,
                                        status: millis > 1500 ? .slow(ms: millis) : .reachable(ms: millis))
                }
            }
            if code == 403 || code == 451 {
                return AIRouteEntry(id: target.id, title: target.title, host: target.host,
                                    status: .geoBlockedOrDenied(httpCode: code))
            }
            if (200...399).contains(code) {
                return AIRouteEntry(id: target.id, title: target.title, host: target.host,
                                    status: millis > 1500 ? .slow(ms: millis) : .reachable(ms: millis))
            }
            return AIRouteEntry(id: target.id, title: target.title, host: target.host, status: .unreachable)
        }

        if code == 403 || code == 451 {
            return AIRouteEntry(id: target.id, title: target.title, host: target.host,
                                status: .geoBlockedOrDenied(httpCode: code))
        }
        if target.expectAuthChallenge && (code == 401 || code == 200) {
            return AIRouteEntry(id: target.id, title: target.title, host: target.host,
                                status: millis > 1500 ? .slow(ms: millis) : .reachable(ms: millis))
        }
        if (200...399).contains(code) {
            return AIRouteEntry(id: target.id, title: target.title, host: target.host,
                                status: millis > 1500 ? .slow(ms: millis) : .reachable(ms: millis))
        }
        return AIRouteEntry(id: target.id, title: target.title, host: target.host, status: .unreachable)
    }

    private static func fetch(target: Target, port: Int) -> (command: CommandResult, millis: Int) {
        let started = ProcessInfo.processInfo.systemUptime
        let args = [
            "-q", "--silent", "--show-error", "--proto", "=https",
            "--max-filesize", "4096",
            "--connect-timeout", "4", "--max-time", "7",
            "--noproxy", "", "--proxy", "http://127.0.0.1:\(port)",
            "--write-out", "\nRD:%{http_connect}:%{http_code}",
            target.url
        ]
        let r = Run.call("/usr/bin/curl", args, timeout: 9)
        let millis = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
        return (r, millis)
    }
}
