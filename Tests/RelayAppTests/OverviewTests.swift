import XCTest
import RelayCore
@testable import RelayApp

final class OverviewTests: XCTestCase {
    @MainActor func testDemoIncludesMeasurementsForEveryRoute() {
        let session = Session(demo: true)
        for service in ProxyService.allCases {
            XCTAssertEqual(session.history.latency[service]?.last, session.snapshot(for: service)?.probe.milliseconds)
            XCTAssertEqual(session.history.filtered(service).count, 1)
        }
    }

    @MainActor func testManualSwitchToReserveRetainsPreviousServer() throws {
        let session = Session(demo: true)
        for service in ProxyService.allCases {
            let backup = try XCTUnwrap(session.reserve(for: service))
            let next = session.selecting(backup, for: service)
            XCTAssertEqual(next.activeID(for: service), backup.id)
            XCTAssertEqual(next.backupID(for: service), session.profiles.activeID(for: service))
            XCTAssertEqual(Session.changedServices(from: session.profiles, to: next), [service])
            XCTAssertTrue(next.valid)
        }
    }

    @MainActor func testSwitchKeepsOtherRoutesAndGuardIntact() {
        let session = Session(demo: true)
        var next = session.profiles
        next.geminiID = next.bbID
        XCTAssertEqual(Session.changedServices(from: session.profiles, to: next), [.antigravity])
        next = session.profiles
        next.geminiBackupID = next.bbID
        next.servers[0].name += " 2"
        XCTAssertTrue(Session.changedServices(from: session.profiles, to: next).isEmpty)
    }

    @MainActor func testUnavailableIPIsNotAnSSHFailure() {
        let s = Session(demo: true)
        s.geminiSnapshot?.health = .degraded
        s.geminiSnapshot?.probe.ip = nil
        XCTAssertEqual(s.attention, .antigravity)
        XCTAssertEqual(s.issue(for: .antigravity), .unverified)
        s.geminiSnapshot?.probe.ip = "192.0.2.3"
        XCTAssertEqual(s.issue(for: .antigravity), .mismatch)
        s.geminiSnapshot?.probe = Probe(proxyResponded: false, ip: nil, milliseconds: nil)
        s.geminiSnapshot?.health = .reconnecting
        s.geminiSnapshot?.listener = false
        XCTAssertEqual(s.issue(for: .antigravity), .port)
        XCTAssertEqual(s.health(for: .claude), .connected)
        s.profiles.geminiID = nil
        XCTAssertNil(s.attention)
    }

    @MainActor func testHistoryFiltersRepeatsAndKeepsLatencyPerServer() throws {
        let session = Session(demo: true)
        var data = RouteHistory()
        var sample = try XCTUnwrap(session.geminiSnapshot)
        for i in 1...40 {
            sample.probe.milliseconds = i
            data.sample(.antigravity, snapshot: sample, serverID: "one")
        }
        XCTAssertEqual(data.events.count, 1)
        XCTAssertEqual(data.latency[.antigravity], Array(17...40))
        XCTAssertNil(data.latency[.claude])
        sample.health = .disconnected
        data.sample(.antigravity, snapshot: sample, serverID: "one")
        XCTAssertTrue(data.latency[.antigravity]?.isEmpty == true)
        sample.health = .connected
        data.sample(.antigravity, snapshot: sample, serverID: "two")
        XCTAssertEqual(data.latency[.antigravity], [40])
        XCTAssertEqual(data.events.count, 3)
        for _ in 0..<230 { data.record(.power, "Прокси включён") }
        XCTAssertEqual(data.events.count, 200)
    }
}
