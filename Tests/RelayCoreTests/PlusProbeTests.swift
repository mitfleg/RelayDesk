import XCTest
@testable import RelayCore

final class PlusProbeTests: XCTestCase {
    func testPrivateCheckRequiresLiteralServerIPAndReturnsNoCredentials() throws {
        let link = "vless://11111111-1111-1111-1111-111111111111@server.example:443?security=tls"
        let result = PlusProbe.check(link, requireServerIP: true)
        XCTAssertFalse(result.tunnel)
        XCTAssertEqual(result.failure, "expected_ip")
        let report = String(decoding: try JSONEncoder().encode(result), as: UTF8.self)
        XCTAssertFalse(report.contains("11111111"))
        XCTAssertFalse(report.contains("server.example"))
    }

    func testPinnedVLESSContinuesToUseSameExit() throws {
        guard let path = ProcessInfo.processInfo.environment["RELAYDESK_LIVE_VLESS_FILE"] else {
            throw XCTSkip("Set RELAYDESK_LIVE_VLESS_FILE to a private file for an opt-in live test.")
        }
        let link = try String(contentsOfFile: path, encoding: .utf8)
        let parsed = try UpstreamURIParser.parse(link)
        let config = parsed.config
        guard config.certificateSHA256 != nil, InputRules.ip(config.server), let secret = parsed.secret else {
            return XCTFail("Expected a pinned VLESS link with a literal IP")
        }
        let profile = Profile(name: "Private Test", host: config.server, username: "proxy",
                              sshPort: config.port, upstream: config)
        do {
            try UpstreamRunner.withVerifiedProxy(profile, paths: Paths(), secretOverride: secret) { port, first in
                XCTAssertTrue(first.ip.map { InputRules.sameIP($0, config.server) } == true)
                for _ in 0..<5 {
                    Thread.sleep(forTimeInterval: 12)
                    let next = Probe.monitor(port: port, expectedIP: config.server)
                    XCTAssertTrue(next.ip.map { InputRules.sameIP($0, config.server) } == true)
                }
            }
        } catch { XCTFail("The VLESS session failed") }
    }

    func testTLSAndVLESSAreRequired() throws {
        for value in ["invalid", "http://example.test:80", "vless://invalid@example.test:443?security=tls",
                      "vless://00000000-0000-4000-8000-000000000001@example.test:443?security=none"] {
            XCTAssertEqual(PlusProbe.check(value), .failed)
        }
    }

    func testProbeRequiresTraceAndActualHTTPSPage() {
        var urls = [String]()
        let valid = PlusProbe.measure(port: 54321, ip: "203.0.113.42") { url, port, trace in
            XCTAssertEqual(port, 54321)
            urls.append(url)
            let body = trace ? "ip=203.0.113.42\nloc=NL\nRD:200:200" : "RD:200:200:text/html; charset=utf-8\nCF:\nPAGE:verified"
            return CommandResult(status: 0, output: body, timedOut: false)
        }
        XCTAssertEqual(urls.count, 5)
        XCTAssertEqual(valid.exitCountry, "nl")
        XCTAssertTrue(valid.tunnel && valid.claude && valid.gemini && valid.chatgpt)
        XCTAssertTrue(urls.contains("https://gemini.google.com/app"))
    }

    func testCascadeNeedsMatchingLocationOnBothTrustedTraces() {
        for other in ["DE", "?", ""] {
            let result = PlusProbe.measure(port: 12345, ip: "203.0.113.42") { url, _, trace in
                let code = url.contains("claude") ? "NL" : other
                let text = trace ? "ip=203.0.113.42\nloc=\(code)\nRD:200:200" : "RD:200:200:text/html\nCF:\nPAGE:verified"
                return CommandResult(status: 0, output: text, timedOut: false)
            }
            XCTAssertNil(result.exitCountry)
        }
    }

    func testFailClosedOnMismatchChallengeAndTimeout() {
        let denied = PlusProbe.measure(port: 12345, ip: "203.0.113.42") { url, _, trace in
            if url.contains("gemini") {
                return CommandResult(status: 28, output: "RD:200:200:text/html", timedOut: true)
            }
            if trace {
                let ip = url.contains("claude") ? "203.0.113.8" : "203.0.113.42"
                return CommandResult(status: 0, output: "ip=\(ip)\nRD:200:200", timedOut: false)
            }
            return CommandResult(status: 0, output: "RD:200:403:text/html", timedOut: false)
        }
        XCTAssertTrue(denied.tunnel)
        XCTAssertFalse(denied.claude || denied.gemini || denied.chatgpt)
    }

    func testCloudflareChallengeIsNotAGeoBlockOrProofOfAvailability() {
        func page(_ status: Int, _ cf: String, _ marker: String) -> PlusProbe.Site {
            PlusProbe.pageStatus(.init(status: 0, output: "RD:200:\(status):text/html\nCF:\(cf)\nPAGE:\(marker)", timedOut: false))
        }
        XCTAssertEqual(page(403, "challenge", "verified").cfMitigated, "challenge")
        XCTAssertEqual(page(200, "challenge", "verified").check, "challenge")
        XCTAssertEqual(page(403, "", "unknown").check, "http_403")
        XCTAssertEqual(page(403, "", "region").check, "region")
        XCTAssertEqual(page(200, "", "unknown").check, "unverified_content")
        XCTAssertEqual(page(200, "", "verified").check, "ok")
    }
    func testBrowserEvidenceIsScopedToASingleCloudflareChallengeAndExit() {
        func attempt(_ result: PlusProbe.BrowserResult, http: String = "403", cf: String = "challenge",
                     exit: String = "203.0.113.42", expectedBrowser: Bool = true) -> PlusProbe {
            var called = false
            let report = PlusProbe.measure(port: 8133, ip: "203.0.113.42", browser: { port, ip in
                XCTAssertEqual(port, 8133)
                XCTAssertEqual(ip, "203.0.113.42")
                called = true
                return result
            }) { url, _, trace in
                let text: String
                if trace { text = "ip=\(exit)\nRD:200:200" }
                else if url.contains("claude") { text = "RD:200:\(http):text/html\nCF:\(cf)\nPAGE:verified" }
                else { text = "RD:200:200:text/html\nCF:\nPAGE:verified" }
                return .init(status: 0, output: text, timedOut: false)
            }
            XCTAssertEqual(called, expectedBrowser)
            return report
        }
        let verified = attempt(.verified)
        XCTAssertTrue(verified.claude && verified.gemini && verified.chatgpt && verified.tunnel)
        XCTAssertEqual(verified.diagnostics?["claude"]?.http, 403)
        XCTAssertEqual(verified.diagnostics?["claude"]?.browserHTTP, 200)
        for result in [PlusProbe.BrowserResult.challenge(403), .challenge(200), .unverified(200),
                       .wrongExit, .unavailable, .form, .redirect] {
            XCTAssertFalse(attempt(result).claude)
        }
        XCTAssertFalse(attempt(.verified, cf: "", expectedBrowser: false).claude)
        XCTAssertFalse(attempt(.verified, exit: "203.0.113.9", expectedBrowser: false).claude)
        XCTAssertTrue(attempt(.unavailable, http: "200", cf: "", expectedBrowser: false).claude)
    }
}
