import Foundation
import XCTest
@testable import RelayCore

final class RelayCoreTests: XCTestCase {
    func fixture(_ body: (Paths) throws -> Void) throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        try body(Paths(home: temp))
    }

    private func legacy(_ arguments: [String]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: ["Label": Paths.legacyTunnelLabel,
            "ProgramArguments": [SSH.executable, "-N", "-L", "127.0.0.1:18889:127.0.0.1:8888"] + arguments],
            format: .xml, options: 0)
    }
    private let designated = Profile(id: "primary", name: "Primary", host: "primary.example", username: "root", egressIP: "192.0.2.11")
    private let alternate = Profile(id: "other", name: "Other", host: "other.example", username: "operator", sshPort: 2222, egressIP: "192.0.2.12")
    private func pins(_ n: UInt8) throws -> HostKey {
        let data = Data([0, 0, 0, 11] + Array("ssh-ed25519".utf8) + [0, 0, 0, 32] + Array(repeating: n, count: 32))
        return try HostKey(blob: data.base64EncodedString())
    }

    func testValidHostPortAndInjectionGuards() {
        for host in ["vps.example.com", "192.0.2.4", "2001:db8::1", "host", "example.com."] {
            XCTAssertTrue(InputRules.host(host))
        }
        for host in ["-oProxyCommand", "foo.test\nOption", "http://host", "999.1.1.1", "foo;bar", "", "x..y", "host:22", "1.2.3.4\0bad"] {
            XCTAssertFalse(InputRules.host(host))
        }
        XCTAssertEqual(InputRules.normalizedHost(" [2001:DB8::1] "), "2001:db8::1")
        XCTAssertTrue(InputRules.username("service_admin-1"))
        XCTAssertFalse(InputRules.username("root;echo"))
        XCTAssertFalse(InputRules.secret("x\ny"))
        XCTAssertTrue(InputRules.sameIP("2001:db8:0::1", "2001:db8::1"))
    }

    func testLegacyDBAndTunnelImportWithoutMutatingSource() throws {
        try fixture { paths in
            let old = try legacy(["-p", "2222", "-i", "/Users/example/old key", "operator@other.example"])
            var second = alternate; second.identityFile = "/Users/example/old key"
            let profiles = Profiles(activeID: designated.id, servers: [designated, second])
            let oldJSON = try JSONEncoder().encode(profiles)
            try Run.atomic(oldJSON, at: paths.legacyDB)
            try Run.atomic(old, at: paths.plist(true))

            let store = ProfileStore(paths)
            let diagnostic = try store.load(persistMigration: false)
            XCTAssertFalse(FileManager.default.fileExists(atPath: paths.db.path))
            XCTAssertEqual(diagnostic.activeID, second.id)
            XCTAssertTrue(diagnostic.legacyTunnel ?? false)
            XCTAssertEqual(try store.load(), diagnostic)
            XCTAssertEqual(try Data(contentsOf: paths.legacyDB), oldJSON)
            XCTAssertEqual(try Data(contentsOf: paths.plist(true)), old)
            let attrs = try FileManager.default.attributesOfItem(atPath: paths.db.path)
            XCTAssertEqual(attrs[.posixPermissions] as? Int, 0o600)
        }
    }

    func testImportFromPlistOnlyAndFailOnMalformedLegacyFile() throws {
        try fixture { paths in
            let store = ProfileStore(paths)
            XCTAssertTrue(try store.load().servers.isEmpty)
            try Run.atomic(Data("broken".utf8), at: paths.legacyDB)
            XCTAssertThrowsError(try store.load())
            XCTAssertFalse(FileManager.default.fileExists(atPath: paths.db.path))
            try FileManager.default.removeItem(at: paths.legacyDB)
            let old = try legacy(["-l", "ubuntu", "--", "example.org"])
            try Run.atomic(old, at: paths.plist(true))
            let imported = try store.load()
            XCTAssertEqual(imported.active?.host, "example.org")
            XCTAssertEqual(imported.active?.username, "ubuntu")
            XCTAssertNil(imported.active?.egressIP)
        }
    }

    func testExactHostKeyPinUsedByOpenSSHAndFingerprintMatches() throws {
        try fixture { paths in
            var p = alternate; let trusted = try pins(5), different = try pins(6)
            p.hostPin = trusted.blob
            let args = try SSH(paths: paths).arguments(p, forward: 49991)
            XCTAssertTrue(args.contains("StrictHostKeyChecking=yes"))
            XCTAssertTrue(args.contains("GlobalKnownHostsFile=/dev/null"))
            XCTAssertTrue(args.contains("HostKeyAlias=relaydesk-target"))
            XCTAssertFalse(args.contains(where: { $0.contains("accept-new") }))
            let pin = try trusted.install(in: paths)
            XCTAssertEqual(try String(contentsOf: pin, encoding: .utf8), trusted.record)
            XCTAssertNotEqual(try different.install(in: paths), pin)
            let parse = Run.call("/usr/bin/ssh", ["-G"] + args)
            XCTAssertTrue(parse.ok, parse.output)
            XCTAssertTrue(parse.output.contains("userknownhostsfile \(pin.path)"))
            let fingerprint = Run.call("/usr/bin/ssh-keygen", ["-lf", pin.path])
            XCTAssertTrue(fingerprint.ok)
            XCTAssertTrue(fingerprint.output.contains(trusted.fingerprint))
        }
    }

    func testProbeSeparatesConnectFromEgressAndRejectsMismatch() throws {
        let bad = Probe.parse(.init(status: 28, output: "curl: timeout\nRD:200:000", timedOut: false), millis: 20)
        XCTAssertTrue(bad.proxyResponded)
        XCTAssertNil(bad.ip)
        XCTAssertThrowsError(try bad.require(nil))
        let good = Probe.parse(.init(status: 0, output: "198.51.100.4\nRD:200:200", timedOut: false), millis: 20)
        XCTAssertNoThrow(try good.require("198.51.100.4"))
        XCTAssertThrowsError(try good.require("198.51.100.5"))
        XCTAssertEqual(good.milliseconds, 20)
        let fake = Probe.parse(.init(status: 0, output: "not an ip\nRD:200:200", timedOut: false), millis: 20)
        XCTAssertNil(fake.ip)
        let direct = Probe.parse(.init(status: 0, output: "198.51.100.4\nRD:000:200", timedOut: false), millis: 20)
        XCTAssertNil(direct.ip)
    }

    func testMonitoringUsesTheSameProxyForFallbackAndRequiresMatchingEgress() throws {
        let expected = "192.0.2.11"
        let profiles = Profiles(activeID: designated.id, servers: [designated])
        let probe = Probe.monitor(port: 18889, expectedIP: expected) { port, timeout, url, trace in
            XCTAssertEqual(port, 18889)
            if trace {
                XCTAssertEqual(timeout, 3)
                XCTAssertEqual(url, "https://www.cloudflare.com/cdn-cgi/trace")
                return Probe.parse(.init(status: 0, output: "fl=test\nip=192.0.2.11\nRD:200:200", timedOut: false),
                                   millis: 90, trace: true)
            }
            XCTAssertEqual(timeout, 5)
            XCTAssertEqual(url, Ports.egressURL)
            return Probe.parse(.init(status: 28, output: "\nRD:200:000", timedOut: false), millis: 5000)
        }
        let verified = Snapshot(agentRunning: true, listener: true, probe: probe, routes: Routes(), health: .connected)
        XCTAssertEqual(GuardVerdict.check(verified, profiles: profiles), .allowed)
        for (body, trailer) in [("ip=192.0.2.11", "000:200"), ("ip=192.0.2.11\nip=192.0.2.13", "200:200"),
                                ("ip=2001:db8::1", "200:200")] {
            let invalid = Probe.parse(.init(status: 0, output: "\(body)\nRD:\(trailer)", timedOut: false),
                                      millis: 90, trace: true)
            XCTAssertNil(invalid.ip)
        }
    }

    func testTunnelStartupCanVerifyIPv4OnRetryWhenIpifyIsDown() throws {
        let expected = "192.0.2.11"
        let request: Probe.IPRequest = { port, timeout, url, trace in
            XCTAssertEqual(port, 18890)
            XCTAssertEqual(timeout, 3)
            if url == "https://www.cloudflare.com/cdn-cgi/trace" {
                return Probe.parse(.init(status: 0, output: "ip=192.0.2.11\nRD:200:200", timedOut: false),
                                   millis: 50, trace: trace)
            }
            return Probe(proxyResponded: true, ip: nil, milliseconds: nil)
        }
        let first = Probe.measure(port: 18890, timeout: 3, expectedIP: expected, request: request)
        XCTAssertThrowsError(try first.require(expected))
        let retry = Probe.measure(port: 18890, timeout: 3, expectedIP: expected, attempt: 1, request: request)
        try retry.require(expected)
        XCTAssertThrowsError(try retry.require("192.0.2.13"))
        for address in [nil, "2001:db8::1"] as [String?] {
            let other = Probe.measure(port: 18890, timeout: 3, expectedIP: address, attempt: 1, request: request)
            XCTAssertNil(other.ip)
        }
    }

    func testMonitoringPreservesEvidenceOfAnUnexpectedPrimaryIP() {
        let profiles = Profiles(activeID: designated.id, servers: [designated])
        let probe = Probe.monitor(expectedIP: designated.egressIP) { _, _, _, trace in
            XCTAssertFalse(trace)
            return Probe(proxyResponded: true, ip: "192.0.2.13", milliseconds: 90)
        }
        let unexpected = Snapshot(agentRunning: true, listener: true, probe: probe, routes: Routes(), health: .degraded)
        XCTAssertEqual(GuardVerdict.check(unexpected, profiles: profiles), .unknownIP)
    }

    func testMonitoringDistinguishesIndependentFailuresFromCONNECTFailure() {
        let probe = Probe.monitor(expectedIP: designated.egressIP) { _, _, _, trace in
            Probe.parse(.init(status: 28, output: trace ? "RD:200:000" : "RD:000:000", timedOut: false),
                        millis: 3000, trace: trace)
        }
        XCTAssertTrue(probe.proxyResponded)
        XCTAssertFalse(probe.transportFailed)
        XCTAssertNil(probe.ip)
    }

    func testPreflightFailureDoesNotStopWorkingTunnel() throws {
        try fixture { paths in
            let store = ProfileStore(paths); let agent = FakeAgent(loaded: true)
            let original = try legacy(["root@primary.example"])
            try Run.atomic(original, at: paths.plist(true))
            let first = Profiles(activeID: designated.id, servers: [designated, alternate], legacyTunnel: true)
            try store.save(first)
            var next = first; next.activeID = alternate.id
            let tunnel = TunnelController(store: store, driver: agent, preflight: { _ in throw RelayError("preflight rejected") },
                                          confirm: { _ in XCTFail("Must not cut over") })
            XCTAssertThrowsError(try tunnel.change(from: first, to: next))
            XCTAssertEqual(agent.events, [])
            XCTAssertEqual(try Data(contentsOf: paths.plist(true)), original)
            XCTAssertEqual(try store.load(), first)
        }
    }

    func testRecoveryRechecksTheAffectedLivePortAfterVerifyingTheCandidate() throws {
        try fixture { paths in
            var server = designated
            server.services = [.claude, .antigravity, .bb]
            let db = Profiles(activeID: server.id, servers: [server], geminiID: server.id, bbID: server.id)
            for (service, port) in [(ProxyService.claude, 18889), (.antigravity, 18890), (.bb, 18893)] {
                for ip in [nil, "192.0.2.11", "192.0.2.13"] as [String?] {
                    let tunnel = TunnelController(store: ProfileStore(paths), driver: FakeAgent(loaded: true),
                        preflight: { _ in "192.0.2.11" }, confirm: { _ in XCTFail("No restart during preflight") },
                        liveProbe: { actualPort, expected in
                            XCTAssertEqual(actualPort, port)
                            XCTAssertEqual(expected, "192.0.2.11")
                            return Probe(proxyResponded: true, ip: ip, milliseconds: 30)
                        })
                    XCTAssertFalse(try tunnel.prepareRecovery(db, for: service))
                }
            }
        }
    }

    func testOnlyVerifiedCandidateAndStillBrokenLivePortPermitRecovery() throws {
        try fixture { paths in
            let db = Profiles(activeID: designated.id, servers: [designated])
            func candidate(_ ip: String) -> TunnelController {
                TunnelController(store: ProfileStore(paths), driver: FakeAgent(loaded: true),
                                 preflight: { _ in ip }, confirm: { _ in },
                                 liveProbe: { _, _ in Probe(proxyResponded: false, ip: nil, milliseconds: nil) })
            }
            XCTAssertThrowsError(try candidate("192.0.2.13").prepareRecovery(db, for: .claude))
            XCTAssertTrue(try candidate("192.0.2.11").prepareRecovery(db, for: .claude))
            XCTAssertThrowsError(try candidate("192.0.2.11").prepareRecovery(db, for: .bb))
        }
    }

    func testVerifiedReconnectRequiresTheExpectedIPAfterRestart() throws {
        try fixture { paths in
            let store = ProfileStore(paths), agent = FakeAgent(loaded: true)
            let original = try legacy(["root@primary.example"])
            try Run.atomic(original, at: paths.plist(true))
            let first = Profiles(activeID: designated.id, servers: [designated], legacyTunnel: true)
            try store.save(first)
            let tunnel = TunnelController(store: store, driver: agent, preflight: { _ in
                XCTFail("The caller verifies the temporary tunnel before the cutover.")
                return ""
            }, confirm: { active in
                XCTAssertEqual(active.egressIP, "192.0.2.11")
                XCTAssertEqual(agent.events, ["restart"])
                throw RelayError("The live port gave the wrong egress.")
            })

            XCTAssertThrowsError(try tunnel.reconnect(first, verifyEgress: true)) { error in
                XCTAssertEqual(error.localizedDescription, "The live port gave the wrong egress.")
            }
            XCTAssertEqual(try store.load(), first)
            XCTAssertEqual(try Data(contentsOf: paths.plist(true)), original)
        }
    }

    func testLiveCheckFailureRestoresPlistAndSelection() throws {
        try fixture { paths in
            let store = ProfileStore(paths), agent = FakeAgent(loaded: true)
            let original = try legacy(["root@primary.example"])
            try Run.atomic(original, at: paths.plist(true))
            let first = Profiles(activeID: designated.id, servers: [designated, alternate], legacyTunnel: true)
            try store.save(first)
            var next = first; next.activeID = alternate.id
            let prevID = designated.id
            let tunnel = TunnelController(store: store, driver: agent, preflight: { try XCTUnwrap($0.egressIP) },
                confirm: { if $0.id != prevID { throw RelayError("The live port gave the wrong egress.") } })
            XCTAssertThrowsError(try tunnel.change(from: first, to: next)) { err in
                XCTAssertTrue(err.localizedDescription.contains("восстановлено и проверено"))
            }
            XCTAssertEqual(agent.events, ["stop", "boot", "stop", "boot"])
            XCTAssertEqual(try Data(contentsOf: paths.plist(true)), original)
            XCTAssertFalse(FileManager.default.fileExists(atPath: paths.journal.path))
            XCTAssertEqual(try store.load(), first)
        }
    }

    func testSwitchAndDeleteInactiveAndActiveWithReplacement() throws {
        try fixture { paths in
            let store = ProfileStore(paths), agent = FakeAgent(loaded: true)
            try Run.atomic(try legacy(["root@primary.example"]), at: paths.plist(true))
            let first = Profiles(activeID: designated.id, servers: [designated, alternate], legacyTunnel: true)
            try store.save(first)
            let controller = TunnelController(store: store, driver: agent, preflight: { try XCTUnwrap($0.egressIP) },
                                              confirm: { XCTAssertNotNil($0.egressIP) })
            var next = first; next.activeID = alternate.id
            try controller.change(from: first, to: next)
            XCTAssertEqual(try store.load().active, alternate)
            XCTAssertTrue(try String(contentsOf: paths.plist(true), encoding: .utf8).contains("127.0.0.1:18889:127.0.0.1:8888"))
            var inactiveDeleted = next; inactiveDeleted.servers.removeAll { $0.id == designated.id }
            try controller.change(from: next, to: inactiveDeleted)
            XCTAssertEqual(agent.events, ["stop", "boot"])
            XCTAssertEqual(try store.load().servers, [alternate])
            // Delete the active profile while switching to a verified replacement.
            var replace = next; replace.servers = [designated]; replace.activeID = designated.id
            try store.save(next)
            try controller.change(from: next, to: replace)
            XCTAssertEqual(try store.load().active, designated)
            let empty = Profiles(activeID: nil, servers: [], legacyTunnel: true)
            try controller.change(from: replace, to: empty)
            XCTAssertFalse(FileManager.default.fileExists(atPath: paths.plist(true).path))
            XCTAssertEqual(try store.load(), empty)
        }
    }

    func testInterruptedSwitchIsRecoveredFromDisk() throws {
        try fixture { paths in
            let store = ProfileStore(paths), agent = FakeAgent(loaded: true)
            let before = Profiles(activeID: designated.id, servers: [designated, alternate], legacyTunnel: true)
            var next = before; next.activeID = alternate.id
            let original = try legacy(["root@primary.example"])
            try store.save(before)
            try Run.atomic(try legacy(["operator@other.example"]), at: paths.plist(true))
            let journal = SwitchJournal(before: before, after: next, legacy: true, wasLoaded: true, oldPlist: original)
            try Run.atomic(JSONEncoder().encode(journal), at: paths.journal)
            let c = TunnelController(store: store, driver: agent, preflight: { _ in "" }, confirm: { _ in })
            try c.recover()
            XCTAssertEqual(try Data(contentsOf: paths.plist(true)), original)
            XCTAssertEqual(try store.load(), before)
            XCTAssertFalse(FileManager.default.fileExists(atPath: paths.journal.path))
        }
    }

    func testMultiRouteSwitchRollsBackAllTunnelsWhenBBFails() throws {
        try fixture { paths in
            var first = designated; first.services = Set(ProxyService.allCases)
            var second = alternate; second.services = Set(ProxyService.allCases)
            let secondID = second.id
            let before = Profiles(activeID: first.id, servers: [first, second], geminiID: first.id, bbID: first.id)
            var after = before; after.activeID = second.id; after.geminiID = second.id; after.bbID = second.id
            let store = ProfileStore(paths)
            try store.save(before)
            let oldClaude = Data("claude-old".utf8), oldGemini = Data("gemini-old".utf8), oldBB = Data("bb-old".utf8)
            try Run.atomic(oldClaude, at: paths.plist(false))
            try Run.atomic(oldGemini, at: paths.geminiPlist)
            try Run.atomic(oldBB, at: paths.bbPlist)
            let driver = DualAgent()
            driver.loadedJobs = [Paths.tunnelLabel, Paths.geminiTunnelLabel, Paths.bbTunnelLabel]
            let controller = TunnelController(store: store, driver: driver,
                preflight: { try XCTUnwrap($0.egressIP) },
                confirm: { _ in },
                confirmGemini: { _ in },
                confirmBB: { if $0.id == secondID { throw RelayError("BB route failed") } })

            XCTAssertThrowsError(try controller.change(from: before, to: after))
            XCTAssertEqual(try store.load(), before)
            XCTAssertEqual(try Data(contentsOf: paths.plist(false)), oldClaude)
            XCTAssertEqual(try Data(contentsOf: paths.geminiPlist), oldGemini)
            XCTAssertEqual(try Data(contentsOf: paths.bbPlist), oldBB)
            XCTAssertEqual(driver.loadedJobs, [Paths.tunnelLabel, Paths.geminiTunnelLabel, Paths.bbTunnelLabel])
            XCTAssertFalse(FileManager.default.fileExists(atPath: paths.journal.path))
        }
    }

    func testOldProfilesDecodeAsClaudeOnlyAndLegacyUseMigrates() throws {
        let json = #"{"activeID":"primary","servers":[{"id":"primary","name":"Old","host":"primary.example","username":"root","sshPort":22}]}"#
        let profiles = try JSONDecoder().decode(Profiles.self, from: Data(json.utf8))
        XCTAssertEqual(profiles.active?.services, [.claude])
        XCTAssertNil(profiles.geminiID)
        XCTAssertNil(profiles.bbID)
        XCTAssertTrue(profiles.valid)
        var invalid = profiles
        invalid.geminiID = "primary"
        XCTAssertFalse(invalid.valid)
        var invalidBB = profiles
        invalidBB.bbID = "primary"
        XCTAssertFalse(invalidBB.valid)

        let legacyGeminiJSON = #"{"geminiID":"g1","servers":[{"id":"g1","name":"G","host":"g.example","username":"root","sshPort":22,"use":"gemini"}]}"#
        let legacyGemini = try JSONDecoder().decode(Profiles.self, from: Data(legacyGeminiJSON.utf8))
        XCTAssertEqual(legacyGemini.gemini?.services, [.antigravity, .bb])
        XCTAssertTrue(legacyGemini.valid)

        let legacyBothJSON = #"{"activeID":"b1","servers":[{"id":"b1","name":"B","host":"b.example","username":"root","sshPort":22,"use":"both"}]}"#
        let legacyBoth = try JSONDecoder().decode(Profiles.self, from: Data(legacyBothJSON.utf8))
        XCTAssertEqual(legacyBoth.active?.services, [.claude, .antigravity, .bb])

        var emptyServices = designated
        emptyServices.services = []
        XCTAssertFalse(emptyServices.valid)
    }

    func testClaudeSettingsBackupKeepsExistingFieldsAndIsProtected() throws {
        try fixture { paths in
            let initial = Data(#"{"env":{"EXISTING_KEY":"test-value","https_proxy":"old","NO_PROXY":"localhost"},"unrelated":true}"#.utf8)
            try Run.atomic(initial, at: paths.claudeConfig)
            try Routing.configureCode(paths)
            XCTAssertTrue(Routing.codeConfigured(paths))
            let result = try JSONSerialization.jsonObject(with: Data(contentsOf: paths.claudeConfig)) as? [String: Any]
            XCTAssertEqual(result?["unrelated"] as? Bool, true)
            XCTAssertEqual((result?["env"] as? [String: String])?["EXISTING_KEY"], "test-value")
            let dir = paths.claudeConfig.deletingLastPathComponent()
            let backup = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
                .first { $0.pathExtension == "backup" })
            XCTAssertEqual(try Data(contentsOf: backup), initial)
            XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: backup.path))[.posixPermissions] as? Int, 0o600)
            let invalid = Data(#"{"env":{"HTTP_PROXY":"http://127.0.0.1:18889","HTTPS_PROXY":"http://127.0.0.1:18889","NO_PROXY":".anthropic.com"}}"#.utf8)
            try Run.atomic(invalid, at: paths.claudeConfig)
            XCTAssertFalse(Routing.codeConfigured(paths))
        }
    }

    func testProcessDeadlineAndBoundedOutput() {
        let result = Run.call("/bin/sleep", ["8"], timeout: 0.15)
        XCTAssertTrue(result.timedOut)
        let output = Run.call("/bin/bash", ["-c", "head -c 300000 /dev/zero; printf finished"], timeout: 3)
        XCTAssertTrue(output.ok)
        XCTAssertTrue(output.output.hasSuffix("finished"))
        XCTAssertLessThanOrEqual(output.output.utf8.count, 192 * 1024)
    }
}

private final class FakeAgent: AgentDriver, @unchecked Sendable {
    var running: Bool
    var events: [String] = []
    init(loaded: Bool) { running = loaded }
    func loaded(_ label: String) -> Bool { running }
    func boot(_ label: String, file: URL) throws {
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        events.append("boot"); running = true
    }
    func stop(_ label: String) throws { if running { events.append("stop"); running = false } }
    func restart(_ label: String, file: URL) throws { events.append("restart") }
}

private final class DualAgent: AgentDriver, @unchecked Sendable {
    var loadedJobs = Set<String>()
    func loaded(_ label: String) -> Bool { loadedJobs.contains(label) }
    func boot(_ label: String, file: URL) throws { loadedJobs.insert(label) }
    func stop(_ label: String) throws { loadedJobs.remove(label) }
    func restart(_ label: String, file: URL) throws { loadedJobs.insert(label) }
}
