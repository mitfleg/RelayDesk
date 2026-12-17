import XCTest
@testable import RelayCore

final class RouteTraceTests: XCTestCase {
    func testLocalProxyAndGuardedServiceTracesWhenRequested() async throws {
        guard ProcessInfo.processInfo.environment["RELAYDESK_RUN_LIVE_TRACE"] == "1" else {
            throw XCTSkip("Set RELAYDESK_RUN_LIVE_TRACE=1 for a running, configured RelayDesk.")
        }
        let paths = Paths()
        let profiles = try ProfileStore(paths).load(persistMigration: false)
        let expected = try XCTUnwrap(profiles.active?.egressIP)
        let data = try Data(contentsOf: GuardEndpoint.location(paths))
        let endpoint = try JSONDecoder().decode(GuardEndpoint.self, from: data)
        async let direct = RouteTrace.measure(expected: expected)
        async let diagnostic = LeakCheck.measure(expected: expected, gateway: endpoint.port)
        let result = await (direct, diagnostic)
        XCTAssertEqual(result.0.verdict, .allowed)
        XCTAssertEqual(result.1.route.verdict, .allowed)
        print("DNS route: \(result.1.dns); IPv6 route: \(result.1.ipv6); IPv6 comparison: \(result.1.proxyIPv6)")
    }

    func testEitherMismatchBlocksAndMissingEvidenceDoesNotPass() {
        for web in [GuardVerdict.allowed, .unverified, .unknownIP] {
            for api in [GuardVerdict.allowed, .unverified, .unknownIP] {
                let route = RouteTrace(web: web, api: api)
                if [web, api].contains(.unknownIP) { XCTAssertEqual(route.verdict, .unknownIP) }
                else if [web, api].contains(.unverified) { XCTAssertEqual(route.verdict, .unverified) }
                else { XCTAssertEqual(route.verdict, .allowed) }
            }
        }
    }

    func testTraceRequiresOneIPAndBothHTTPStatuses() {
        func verdict(_ body: String, status: String = "200:200") -> GuardVerdict {
            let response = CommandResult(status: 0, output: body + "\nRD:" + status, timedOut: false)
            return RouteTrace.compare(Probe.parse(response, millis: 1, trace: true, serviceTrace: true),
                                       expected: "2001:db8::1")
        }
        XCTAssertEqual(verdict("h=claude.ai\nip=2001:db8:0::1\n"), .allowed)
        XCTAssertEqual(verdict("ip=203.0.113.1"), .unknownIP)
        XCTAssertEqual(verdict("ip=2001:db8::1\nip=2001:db8::1"), .unverified)
        XCTAssertEqual(verdict("ip=2001:db8::1", status: "000:200"), .unverified)
        XCTAssertEqual(verdict("ip=2001:db8::1", status: "200:403"), .unverified)
        XCTAssertEqual(verdict("unavailable"), .unverified)
    }

    func testDNSAndRouteClassificationNeverAssumeSuccess() {
        let dns = "nameserver[0] : 192.0.2.1\n nameserver[1] : 2001:db8::1\nnameserver[5] : invalid"
        XCTAssertEqual(LeakCheck.resolverPath(dns) { $0.contains(":") ? .other : .tunnel }, .other)
        XCTAssertEqual(LeakCheck.resolverPath(dns) { _ in .local }, .local)
        XCTAssertEqual(LeakCheck.resolverPath(dns) { _ in .tunnel }, .tunnel)
        XCTAssertEqual(LeakCheck.resolverPath("invalid") { _ in .tunnel }, .unknown)
        XCTAssertEqual(LeakCheck.path(" interface: utun4\n"), .tunnel)
        XCTAssertEqual(LeakCheck.path(" interface: en0\n"), .other)
        XCTAssertEqual(LeakCheck.path(" interface: lo0\n"), .local)
        XCTAssertEqual(LeakCheck.path(""), .unknown)
    }
}
