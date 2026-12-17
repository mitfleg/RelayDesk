import Foundation
import Network
import XCTest
@testable import RelayCore

final class GuardTests: XCTestCase {
    func testGeminiRouteGuardRequiresTheExpectedEgressIP() {
        let expected = "203.0.113.8"
        let good = Snapshot(agentRunning: true, listener: true,
                            probe: Probe(proxyResponded: true, ip: expected, milliseconds: 40),
                            routes: Routes(), health: .connected)
        XCTAssertEqual(GuardVerdict.check(good, expectedIP: expected), .allowed)
        var wrong = good
        wrong.probe.ip = "203.0.113.9"
        XCTAssertEqual(GuardVerdict.check(wrong, expectedIP: expected), .unknownIP)
        wrong.agentRunning = false
        XCTAssertEqual(GuardVerdict.check(wrong, expectedIP: expected), .unverified)
    }

    func testRequiresLocalTunnelAndTheActiveProfileIP() {
        let primary = Profile(name: "First", host: "first.example", username: "root", egressIP: "203.0.113.25")
        let secondary = Profile(name: "Second", host: "second.example", username: "root", egressIP: "2001:db8::20")
        var profiles = Profiles(activeID: primary.id, servers: [primary, secondary])
        var report = Snapshot(agentRunning: true, listener: true,
                              probe: Probe(proxyResponded: true, ip: primary.egressIP, milliseconds: 10),
                              routes: Routes(), health: .connected)
        XCTAssertEqual(GuardVerdict.check(report, profiles: profiles), .allowed)
        report.probe.ip = "2001:db8:0:0:0:0:0:20"
        XCTAssertEqual(GuardVerdict.check(report, profiles: profiles), .unknownIP)
        profiles.activeID = secondary.id
        XCTAssertEqual(GuardVerdict.check(report, profiles: profiles), .allowed)
        report.probe.ip = "203.0.113.26"
        XCTAssertEqual(GuardVerdict.check(report, profiles: profiles), .unknownIP)
        report.probe.ip = nil
        XCTAssertEqual(GuardVerdict.check(report, profiles: profiles), .unverified)
        profiles.activeID = primary.id
        report.probe.ip = primary.egressIP
        report.listener = false
        XCTAssertEqual(GuardVerdict.check(report, profiles: profiles), .unverified)
        report.listener = true
        profiles.activeID = nil
        XCTAssertEqual(GuardVerdict.check(report, profiles: profiles), .unverified)
        let unverified = Profile(name: "Unverified", host: "unverified.example", username: "root")
        profiles = Profiles(activeID: unverified.id, servers: [unverified, primary, secondary])
        XCTAssertEqual(GuardVerdict.check(report, profiles: profiles), .unverified)
    }

    func testGatewayAllowsOnlyGuardedRouteAndStopsOpenConnections() throws {
        guard ProcessInfo.processInfo.environment["RELAYDESK_RUN_GUARD_TEST"] == "1" else {
            throw XCTSkip("Set RELAYDESK_RUN_GUARD_TEST=1 to use loopback listeners and sandbox-exec.")
        }
        let allowed = expectation(description: "Upstream TCP listener")
        let gatewayReady = expectation(description: "Gateway and IPv6 reservation")
        let blocked = expectation(description: "Blocked attempt reported")
        blocked.assertForOverFulfill = false
        let expired = expectation(description: "Verification timed out")
        let queue = DispatchQueue(label: "app.relaydesk.test.guard")
        let upstreamPort = Value<UInt16>()
        let gatewayPort = Value<UInt16>()
        let streamStarted = Value<XCTestExpectation>()
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let upstream = try NWListener(using: parameters)
        upstream.stateUpdateHandler = { [weak upstream] state in
            if case .ready = state, let port = upstream?.port {
                upstreamPort.set(port.rawValue)
                allowed.fulfill()
            }
        }
        upstream.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, _ in
                let request = String(decoding: data ?? Data(), as: UTF8.self)
                if request.contains("GET /stream ") {
                    let headers = "HTTP/1.1 200 OK\r\nContent-Length: 40\r\n\r\nstart"
                    connection.send(content: Data(headers.utf8), completion: .contentProcessed { _ in
                        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { _, _, _, _ in connection.cancel() }
                        streamStarted.get()?.fulfill()
                    })
                } else {
                    let response = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok"
                    connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
                }
            }
        }
        upstream.start(queue: queue)
        defer { upstream.cancel() }
        wait(for: [allowed], timeout: 3)
        let origin = try XCTUnwrap(upstreamPort.get())
        let gateway = GuardGateway(upstreamPort: origin) { event in
            if case .ready(let port) = event {
                gatewayPort.set(port)
                gatewayReady.fulfill()
            } else if case .unavailable(let error) = event {
                XCTFail(error)
                gatewayReady.fulfill()
            } else if case .blocked = event {
                blocked.fulfill()
            } else if case .expired = event {
                expired.fulfill()
            }
        }
        gateway.start()
        defer { gateway.stop() }
        wait(for: [gatewayReady], timeout: 3)
        let port = try XCTUnwrap(gatewayPort.get())
        let endpoint = GuardEndpoint(port: port)

        func curl(_ url: String, sandboxed: Bool = false) -> CommandResult {
            let request = ["-q", "--noproxy", "*", "-fsS", "--max-time", "2", url]
            return sandboxed ? Run.call("/usr/bin/sandbox-exec", ["-p", endpoint.sandboxProfile, "/usr/bin/curl"] + request) :
                Run.call("/usr/bin/curl", request)
        }
        XCTAssertFalse(curl("http://127.0.0.1:\(port)", sandboxed: true).ok)
        wait(for: [blocked], timeout: 2)
        gateway.allow(until: .now.advanced(by: .seconds(30)))
        XCTAssertEqual(curl("http://127.0.0.1:\(port)", sandboxed: true).output, "ok")
        XCTAssertFalse(curl("http://[::1]:\(port)", sandboxed: true).ok)
        XCTAssertTrue(curl("http://127.0.0.1:\(origin)").ok)
        XCTAssertFalse(curl("http://127.0.0.1:\(origin)", sandboxed: true).ok)

        func checkStreamCloses(_ invalidate: () -> Void) throws {
            let started = expectation(description: "Upstream opened an SSE stream")
            let completed = expectation(description: "Guard closed the SSE stream")
            let opened = Value<CommandResult>()
            streamStarted.set(started)
            DispatchQueue.global().async {
                let result = Run.call("/usr/bin/curl", ["-q", "--noproxy", "*", "-fsS", "--max-time", "7", "http://127.0.0.1:\(port)/stream"])
                opened.set(result)
                completed.fulfill()
            }
            wait(for: [started], timeout: 3)
            invalidate()
            wait(for: [completed], timeout: 3)
            XCTAssertFalse(try XCTUnwrap(opened.get()).ok)
        }

        try checkStreamCloses { gateway.revoke() }
        XCTAssertFalse(curl("http://127.0.0.1:\(port)", sandboxed: true).ok)
        gateway.allow(until: .now.advanced(by: .seconds(30)))
        try checkStreamCloses { gateway.allow(until: .now.advanced(by: .milliseconds(300))) }
        wait(for: [expired], timeout: 2)
        XCTAssertFalse(curl("http://127.0.0.1:\(port)", sandboxed: true).ok)
    }

    func testSandboxProfileDeniesMachLookupServices() {
        let profile = GuardEndpoint.sandboxProfile(port: 41234)
        XCTAssertTrue(profile.contains("com.apple.dnssd.service"))
        XCTAssertTrue(profile.contains("com.apple.nsurlsessiond"))
        XCTAssertTrue(profile.contains("com.apple.cfnetwork.cfnetworkagent"))
        XCTAssertTrue(profile.contains("com.apple.nehelper"))
    }
}

private final class Value<T>: @unchecked Sendable {
    private var value: T?
    private let lock = NSLock()
    func get() -> T? { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ value: T) { lock.lock(); defer { lock.unlock() }; self.value = value }
}
