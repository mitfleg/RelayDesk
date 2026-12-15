import Foundation
import XCTest
@testable import RelayCore

final class FailoverPolicyTests: XCTestCase {
    func testGeminiFailoverUsesItsOwnSelectedAndBackupServers() {
        let claude = Profile(id: "claude", name: "Claude", host: "claude.example.com", username: "root",
                             egressIP: "192.0.2.1")
        let gemini = Profile(id: "gemini", name: "Gemini", host: "gemini.example.com", username: "root",
                             egressIP: "192.0.2.2", services: [.antigravity])
        let backup = Profile(id: "backup", name: "Backup", host: "backup.example.com", username: "root",
                             egressIP: "192.0.2.3", services: [.antigravity])
        let profiles = Profiles(activeID: claude.id, servers: [claude, gemini, backup],
                                geminiID: gemini.id, geminiBackupID: backup.id)
        let failed = Snapshot(agentRunning: false, listener: false,
                              probe: Probe(proxyResponded: false, ip: nil, milliseconds: nil),
                              routes: Routes(), health: .disconnected)
        var policy = FailoverPolicy()
        XCTAssertNil(policy.candidate(in: profiles, after: failed, at: 100, networkAvailable: true, service: .antigravity))
        XCTAssertEqual(policy.candidate(in: profiles, after: failed, at: 161, networkAvailable: true, service: .antigravity)?.id,
                       backup.id)
    }

    func testBBFailoverUsesItsOwnSelectedAndBackupServers() {
        let claude = Profile(id: "claude", name: "Claude", host: "claude.example.com", username: "root",
                             egressIP: "192.0.2.1")
        let bb = Profile(id: "bb", name: "BB", host: "bb.example.com", username: "root",
                         egressIP: "192.0.2.4", services: [.bb])
        let backup = Profile(id: "backup", name: "Backup", host: "backup.example.com", username: "root",
                             egressIP: "192.0.2.5", services: [.bb])
        let profiles = Profiles(activeID: claude.id, servers: [claude, bb, backup],
                                bbID: bb.id, bbBackupID: backup.id)
        let failed = Snapshot(agentRunning: false, listener: false,
                              probe: Probe(proxyResponded: false, ip: nil, milliseconds: nil),
                              routes: Routes(), health: .disconnected)
        var policy = FailoverPolicy()
        XCTAssertNil(policy.candidate(in: profiles, after: failed, at: 100, networkAvailable: true, service: .bb))
        XCTAssertEqual(policy.candidate(in: profiles, after: failed, at: 161, networkAvailable: true, service: .bb)?.id,
                       backup.id)
    }

    private let first = Profile(id: "main", name: "Имя основного", host: "main.example.com", username: "private-user",
                                egressIP: "203.0.113.5", identityFile: "/private/keys/internal-identity")
    private let second = Profile(id: "backup", name: "Имя резерва", host: "backup.example.com", username: "root",
                                 egressIP: "203.0.113.6")
    private var enabled: Profiles { Profiles(activeID: first.id, servers: [first, second], backupID: second.id) }

    private func sample(_ health: Health, proxyResponded: Bool = false, ip: String? = nil, detail: String = "") -> Snapshot {
        Snapshot(agentRunning: true, listener: true, probe: Probe(proxyResponded: proxyResponded, ip: ip, milliseconds: nil, detail: detail),
                 routes: Routes(codeConfigured: true), health: health)
    }

    func testCandidateRequiresSustainedFailureAndBacksOffBetweenAttempts() {
        var policy = FailoverPolicy()
        let failed = sample(.disconnected)
        XCTAssertNil(policy.candidate(in: enabled, after: failed, at: 10, networkAvailable: true))
        XCTAssertNil(policy.candidate(in: enabled, after: failed, at: 69, networkAvailable: true))
        XCTAssertEqual(policy.candidate(in: enabled, after: failed, at: 70, networkAvailable: true), second)
        XCTAssertNil(policy.candidate(in: enabled, after: failed, at: 369, networkAvailable: true))
        XCTAssertEqual(policy.candidate(in: enabled, after: failed, at: 370, networkAvailable: true), second)
    }

    func testAnotherOperationDoesNotHideRecoveryOrConsumeTheFailoverAttempt() {
        var policy = FailoverPolicy()
        let failed = sample(.disconnected)
        XCTAssertNil(policy.candidate(in: enabled, after: failed, at: 0, networkAvailable: true))
        XCTAssertNil(policy.candidate(in: enabled, after: sample(.connected), at: 50, networkAvailable: true, allowAttempt: false))
        XCTAssertNil(policy.candidate(in: enabled, after: failed, at: 75, networkAvailable: true))
        XCTAssertNil(policy.candidate(in: enabled, after: failed, at: 140, networkAvailable: true, allowAttempt: false))
        XCTAssertEqual(policy.candidate(in: enabled, after: failed, at: 141, networkAvailable: true), second)
    }

    func testRecoveryOfflineAndFailedIPCheckDoNotTriggerFailover() {
        var policy = FailoverPolicy()
        let failed = sample(.disconnected)
        XCTAssertNil(policy.candidate(in: enabled, after: failed, at: 0, networkAvailable: true))
        XCTAssertNil(policy.candidate(in: enabled, after: sample(.connected), at: 30, networkAvailable: true))
        XCTAssertNil(policy.candidate(in: enabled, after: failed, at: 150, networkAvailable: true))
        XCTAssertNil(policy.candidate(in: enabled, after: failed, at: 220, networkAvailable: false))
        XCTAssertNil(policy.candidate(in: enabled, after: failed, at: 300, networkAvailable: true))
        let couldNotMeasureIP = sample(.degraded, proxyResponded: true)
        XCTAssertNil(policy.candidate(in: enabled, after: couldNotMeasureIP, at: 500, networkAvailable: true))
        XCTAssertNil(policy.candidate(in: enabled, after: couldNotMeasureIP, at: 600, networkAvailable: true))
        XCTAssertNil(policy.candidate(in: enabled, after: sample(.paused), at: 601, networkAvailable: true))
    }

    func testProxyResponseFromEitherCheckPreventsAnUnnecessaryServerSwitch() {
        for rejectedOnFallback in [true, false] {
            var policy = FailoverPolicy()
            var failed = sample(.degraded)
            failed.probe = Probe.monitor(expectedIP: first.egressIP) { _, _, _, trace in
                let result = trace == rejectedOnFallback ? "RD:502:000" : "RD:000:000"
                return Probe.parse(.init(status: 56, output: result, timedOut: false), millis: 50, trace: trace)
            }
            XCTAssertNil(policy.candidate(in: enabled, after: failed, at: 0, networkAvailable: true))
            XCTAssertNil(policy.candidate(in: enabled, after: failed, at: 90, networkAvailable: true))
        }
    }

    func testExistingForwardSurvivesFailedSSHPortCheckAndMissingIP() {
        var policy = FailoverPolicy()
        var responding = sample(.disconnected, proxyResponded: true)
        responding.sshReachable = false
        XCTAssertNil(policy.candidate(in: enabled, after: responding, at: 0, networkAvailable: true))
        XCTAssertNil(policy.candidate(in: enabled, after: responding, at: 75, networkAvailable: true))
        var mismatch = sample(.degraded, proxyResponded: true, ip: "192.0.2.77")
        mismatch.sshReachable = true
        XCTAssertNil(policy.candidate(in: enabled, after: mismatch, at: 85, networkAvailable: true))
        XCTAssertEqual(policy.candidate(in: enabled, after: mismatch, at: 150, networkAvailable: true), second)
    }

    func testFallbackIsOptInAndDoesNotSwitchBackWhileBackupIsActive() throws {
        var policy = FailoverPolicy()
        var profiles = enabled; profiles.backupID = nil
        XCTAssertNil(policy.candidate(in: profiles, after: sample(.disconnected), at: 0, networkAvailable: true))
        XCTAssertNil(policy.candidate(in: profiles, after: sample(.disconnected), at: 120, networkAvailable: true))
        profiles = enabled
        profiles.activeID = second.id
        XCTAssertNil(policy.candidate(in: profiles, after: sample(.disconnected), at: 180, networkAvailable: true))
        XCTAssertNil(policy.candidate(in: profiles, after: sample(.disconnected), at: 250, networkAvailable: true))
        XCTAssertEqual(try JSONDecoder().decode(Profiles.self, from: JSONEncoder().encode(profiles)), profiles)
    }

    func testSameEndpointAndBackupWithoutExpectedIPAreNotEligible() {
        var wrongEndpoint = second
        wrongEndpoint.host = first.host
        var missingIP = second; missingIP.egressIP = nil
        for backup in [wrongEndpoint, missingIP] {
            let profiles = Profiles(activeID: first.id, servers: [first, backup], backupID: backup.id)
            XCTAssertTrue(profiles.availableBackups.isEmpty)
            var policy = FailoverPolicy()
            XCTAssertNil(policy.candidate(in: profiles, after: sample(.reconnecting), at: 0, networkAvailable: true))
            XCTAssertNil(policy.candidate(in: profiles, after: sample(.reconnecting), at: 90, networkAvailable: true))
        }
    }

    func testSecondaryDiagnosticsShowTheirOwnConnectResultAndActiveReserve() {
        var server = first
        server.services = [.antigravity, .bb]
        let db = Profiles(servers: [server], geminiID: server.id, geminiBackupID: server.id, bbID: server.id)
        let report = DiagnosticReport.text(version: "test", health: .degraded, profiles: db, snapshot: sample(.idle),
                                           geminiSnapshot: sample(.degraded, proxyResponded: true, detail: "private-error"),
                                           bbSnapshot: sample(.degraded))
        XCTAssertTrue(report.contains("Antigravity HTTPS CONNECT: прошёл"))
        XCTAssertTrue(report.contains("Резерв Antigravity: сейчас активен"))
        XCTAssertTrue(report.contains("BB HTTPS CONNECT: не прошёл"))
        XCTAssertFalse(report.contains("private-error"))
        XCTAssertFalse(report.contains("Служба SSH: работает"))
    }

    func testDiagnosticReportContainsUsefulResultsWithoutCopyingSensitiveFields() {
        let rawError = "raw-secret https://example.com/?token=secret PASSWORD=irrelevant"
        let snapshot = sample(.degraded, proxyResponded: true, ip: second.egressIP, detail: rawError)
        let report = DiagnosticReport.text(version: "2.0.2", health: snapshot.health, profiles: enabled, snapshot: snapshot)
        XCTAssertTrue(report.contains("HTTPS CONNECT: прошёл"))
        XCTAssertTrue(report.contains("Проверка исходящего IP: отличается от ожидаемого"))
        XCTAssertTrue(report.contains("Резервный VPS: настроен"))
        for privateValue in [first.name, first.username, first.host, first.egressIP!, first.identityFile!,
                             second.name, second.host, second.egressIP!, "raw-secret", "token=secret", "PASSWORD="] {
            XCTAssertFalse(report.contains(privateValue))
        }
    }
}
