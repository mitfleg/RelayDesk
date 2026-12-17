import XCTest
import RelayCore
@testable import RelayApp

final class OverviewTests: XCTestCase {
    @MainActor func testImportedServerCannotChooseAPhysicalNetwork() throws {
        let form = Setup(session: Session(demo: true))
        form.upstreamURI = "vless://00000000-0000-4000-8000-000000000003@one.example.org:10443?type=tcp&flow=xtls-rprx-vision&interface-name=en0#Test"
        form.applyUpstreamURI()
        XCTAssertNil(form.directInterface)
        XCTAssertEqual(form.port, "10443")
        form.directInterface = "en0"
        form.applyUpstreamURI()
        XCTAssertEqual(form.directInterface, "en0")
        form.upstreamURI = form.upstreamURI.replacingOccurrences(of: "one.example.org", with: "two.example.org")
        form.applyUpstreamURI()
        XCTAssertNil(form.directInterface)
        XCTAssertEqual(form.upstreamFlow, "xtls-rprx-vision")
    }

    @MainActor func testClosingDemoPreservesRunningInstanceEndpoint() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("relaydesk-preview-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = Paths(home: root, root: root)
        let endpoint = IsolationManager.endpointFile(in: paths)
        let original = Data("running".utf8)
        try original.write(to: endpoint)
        let model = Session(paths: paths, demo: true)
        model.start()
        model.stop()
        XCTAssertEqual(try Data(contentsOf: endpoint), original)
    }

    @MainActor func testDemoCannotProbeOrSaveAnEditedServer() throws {
        let model = Session(demo: true)
        let server = try XCTUnwrap(model.profiles.servers.first)
        let form = Setup(session: model, profile: server)
        form.egress = "192.0.2.15"
        form.submit()
        XCTAssertTrue(form.fieldErrors.isEmpty)
        XCTAssertTrue(form.failure?.contains("демоверсии") == true)
        XCTAssertNil(model.activity)
        XCTAssertFalse(form.waiting)
        XCTAssertEqual(model.profiles.servers.first, server)
    }

    @MainActor func testServerSearchUsesOnlyNameAndRegion() {
        let options = Session(demo: true).profiles.servers
        XCTAssertEqual(ServerSearch.matches(options, query: " фРанК ").map(\.name), ["Франкфурт"])
        XCTAssertEqual(ServerSearch.matches(options, query: "Europe/Berlin").map(\.name), ["Франкфурт"])
        XCTAssertEqual(ServerSearch.matches(options, query: "  "), options)
        XCTAssertTrue(ServerSearch.matches(options, query: "203.0.113").isEmpty)
        XCTAssertTrue(ServerSearch.matches(options, query: "admin").isEmpty)
    }

    @MainActor func testSwitchingSetupModesKeepsEndpointsSeparate() {
        let form = Setup(session: Session(demo: true))
        form.host = "ssh.example.org"
        form.port = "2222"
        form.selectMode(.external)
        XCTAssertEqual(form.port, "443")
        XCTAssertTrue(form.host.isEmpty)
        XCTAssertTrue(form.user.isEmpty)
        form.host = "proxy.example.org"
        form.port = "8443"
        form.user = "relay"
        form.selectMode(.ssh)
        XCTAssertEqual([form.host, form.port, form.user], ["ssh.example.org", "2222", "root"])
        form.selectMode(.external)
        XCTAssertEqual([form.host, form.port, form.user], ["proxy.example.org", "8443", "relay"])
    }

    @MainActor func testSetupUsesSelectedRouteOnlyForNewServers() throws {
        let model = Session(demo: true)
        XCTAssertEqual(Setup(session: model).services, [.claude])
        for service in ProxyService.displayOrder {
            XCTAssertEqual(Setup(session: model, service: service).services, [service])
        }
        let existing = try XCTUnwrap(model.profiles.active)
        XCTAssertEqual(Setup(session: model, profile: existing, service: .bb).services, existing.services)
    }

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
