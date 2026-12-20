import Foundation

/// Evidence for provisioning, scoped to this machine's connection. A failed
/// handshake does not identify a particular filtering device or ISP policy.
public struct PlusProbe: Encodable, Equatable, Sendable {
    let tunnel: Bool
    let claude: Bool
    let gemini: Bool
    let chatgpt: Bool
    var failure: String?
    var exitCountry: String?
    public enum BrowserResult: Equatable, Sendable {
        case verified, challenge(Int), unverified(Int), redirect, form, wrongExit, unavailable
    }
    public typealias BrowserCheck = (_ loopbackPort: Int, _ expectedIP: String) -> BrowserResult

    struct Site: Encodable, Equatable, Sendable {
        let http: Int
        let check: String
        var cfMitigated: String?
        var browserHTTP: Int?
        var browserCheck: String?
    }
    var diagnostics: [String: Site]?

    static let failed = Self(tunnel: false, claude: false, gemini: false, chatgpt: false)

    public static func check(_ link: String, requireServerIP: Bool = false, browser: BrowserCheck? = nil) -> Self {
        func failedAt(_ stage: String) -> Self {
            var result = Self.failed
            if requireServerIP { result.failure = stage }
            return result
        }
        guard let parsed = try? UpstreamURIParser.parse(link), parsed.config.proto == .vless,
              parsed.config.tls, let secret = parsed.secret, UUID(uuidString: secret) != nil else {
            return failedAt("profile")
        }
        let config = parsed.config
        guard !requireServerIP || InputRules.ip(config.server) else { return failedAt("expected_ip") }
        let profile = Profile(name: "RelayDesk Plus", host: config.server, username: "proxy",
                              sshPort: config.port, upstream: config)
        var stage = "helper"
        do {
            return try UpstreamRunner.withVerifiedProxy(profile, paths: Paths(), secretOverride: secret,
                                                        progress: { stage = $0 }) { port, probe in
                guard let ip = probe.ip else { return failedAt("exit_ip") }
                if requireServerIP && !InputRules.sameIP(ip, config.server) { return failedAt("wrong_exit") }
                return measure(port: port, ip: ip, browser: browser, request: fetch)
            }
        } catch { return failedAt(stage) }
    }

    // Local diagnostic only. No profile changes and no arbitrary SSH arguments from the caller.
    public static func checkSavedSSH(id: String, paths: Paths = Paths(), browser: BrowserCheck? = nil) -> Self {
        var failure = Self.failed
        failure.failure = "profile"
        do {
            let profiles = try ProfileStore(paths).load(persistMigration: false)
            guard let p = profiles.servers.first(where: { $0.id == id }),
                  !p.isExternalProxy, p.hostPin != nil,
                  let key = p.identityFile, let expected = p.egressIP, InputRules.ip(expected),
                  URL(fileURLWithPath: key).resolvingSymlinksInPath().deletingLastPathComponent().path ==
                    paths.keys.resolvingSymlinksInPath().path else { return failure }
            failure.failure = "ssh"
            let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: scratch) }
            return try SSH(paths: Paths(root: scratch)).withVerifiedProxy(p) { port, probe in
                guard let ip = probe.ip, InputRules.sameIP(expected, ip) else { return failure }
                return measure(port: port, ip: ip, browser: browser, request: fetch)
            }
        } catch { return failure }
    }

    static func pageStatus(_ response: CommandResult) -> Site {
        guard response.ok else { return Site(http: 0, check: response.timedOut || response.status == 28 ? "timeout" : "network") }
        let lines = response.output.lowercased().split(whereSeparator: \.isNewline)
        guard let first = lines.first else { return Site(http: 0, check: "network") }
        let data = first.split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false)
        guard data.count == 4, data[0] == "rd", data[1] == "200", let code = Int(data[2]),
              (100...599).contains(code) else { return Site(http: 0, check: "network") }
        if lines.contains("cf:challenge") { return Site(http: code, check: "challenge", cfMitigated: "challenge") }
        if lines.contains("page:challenge") { return Site(http: code, check: "challenge") }
        if lines.contains("page:region") { return Site(http: code, check: "region") }
        guard code == 200 else { return Site(http: code, check: "http_\(code)") }
        let html = data[3].split(separator: ";").first == "text/html"
        return Site(http: code, check: html && lines.contains("page:verified") ? "ok" : "unverified_content")
    }

    static func measure(port: Int, ip: String, browser: BrowserCheck? = nil,
                        request: (String, Int, Bool) -> CommandResult) -> Self {
        var countries = [String]()
        func trace(_ id: String) -> Bool {
            guard let target = AIRouteMatrix.targets.first(where: { $0.id == id && $0.isTrace }) else { return false }
            let response = request(target.url, port, true)
            guard response.ok else { return false }
            let test = AIRouteMatrix.classify(target: target, result: response, millis: 0, expectedIP: ip)
            if case .verified = test.status {
                // For a cascade the ingress address is not the exit. Use the two
                // already verified traces, without putting any IP in the report.
                let regions = response.output.split(whereSeparator: \.isNewline)
                    .filter { $0.hasPrefix("loc=") }.map { String($0.dropFirst(4)) }
                if regions.count == 1, let region = regions.first,
                   region.utf8.count == 2 && region.utf8.allSatisfy({ (65...90).contains($0) }) {
                    countries.append(region.lowercased())
                }
                return true
            }
            return false
        }
        // A CDN trace alone says nothing about whether the application's page opens.
        func site(_ url: String, traceID: String? = nil) -> Site {
            if let traceID, !trace(traceID) { return Site(http: 0, check: "trace_unverified") }
            return pageStatus(request(url, port, false))
        }
        var claude = site("https://claude.ai/", traceID: "claude-web")
        let gemini = site("https://gemini.google.com/app")
        let chatgpt = site("https://chatgpt.com/", traceID: "chatgpt-web")
        // Keep the original HTTP evidence. Only a real page on the same verified exit
        // can resolve an ambiguous Cloudflare response. Do not retry explicit denials.
        if let browser, claude.cfMitigated == "challenge", gemini.check == "ok", chatgpt.check == "ok" {
            switch browser(port, ip) {
            case .verified:
                claude = Site(http: claude.http, check: "ok", cfMitigated: claude.cfMitigated,
                              browserHTTP: 200, browserCheck: "verified")
            case .challenge(let status):
                claude.browserHTTP = status
                claude.browserCheck = "challenge"
            case .unverified(let status):
                claude.browserHTTP = status
                claude.browserCheck = "unverified"
            case .redirect: claude.browserCheck = "redirect"
            case .form: claude.browserCheck = "form"
            case .wrongExit: claude.browserCheck = "wrong_exit"
            case .unavailable: claude.browserCheck = "unavailable"
            }
        }
        return Self(tunnel: true, claude: claude.check == "ok", gemini: gemini.check == "ok",
                    chatgpt: chatgpt.check == "ok",
                    exitCountry: countries.count == 2 && countries[0] == countries[1] ? countries[0] : nil,
                    diagnostics: ["claude": claude, "gemini": gemini, "chatgpt": chatgpt])
    }

    private static func fetch(_ url: String, port: Int, trace: Bool) -> CommandResult {
        var args = ["-q", "--silent", "--proto", "=https", "--noproxy", "",
                    "--proxy", "http://127.0.0.1:\(port)", "--max-time", "6", "--connect-timeout", "4"]
        if trace {
            args += ["--max-filesize", "4096", "--write-out", "\nRD:%{http_connect}:%{http_code}"]
            return Run.call("/usr/bin/curl", args + [url], timeout: 8)
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: dir) }
            let page = dir.appendingPathComponent("page")
            args += ["--compressed", "--max-filesize", "6291456", "--output", page.path,
                     "--write-out", "RD:%{http_connect}:%{http_code}:%{content_type}\nCF:%header{cf-mitigated}"]
            let response = Run.call("/usr/bin/curl", args + [url], timeout: 8)
            guard response.ok else { return response }
            let bytes = try Data(contentsOf: page, options: .mappedIfSafe)
            let html = String(decoding: bytes, as: UTF8.self).lowercased()
            let service = URL(string: url)?.host?.split(separator: ".").first.map(String.init)
            let status: String
            if html.contains("_cf_chl_opt") || html.contains("<title>just a moment") ||
                html.contains("<title>verify you are human") { status = "challenge" }
            else if html.prefix(3000).contains("unsupported_country_region_territory") ||
                html.prefix(3000).contains("not available in your country") ||
                html.prefix(3000).contains("not available in your region") { status = "region" }
            else if let service, html.contains(service) { status = "verified" }
            else { status = "unknown" }
            return CommandResult(status: 0, output: response.output + "\nPAGE:" + status, timedOut: false)
        } catch { return CommandResult(status: -1, output: "", timedOut: false) }
    }
}
