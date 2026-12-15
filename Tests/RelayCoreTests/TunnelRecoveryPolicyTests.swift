import XCTest
@testable import RelayCore

final class TunnelRecoveryPolicyTests: XCTestCase {
    private let active = Profile(id: "primary", name: "Primary", host: "192.0.2.15", username: "relay",
                                 egressIP: "192.0.2.15", identityFile: "/tmp/fixture-key", hostPin: "fixture")
    private let stalled = Snapshot(agentRunning: true, listener: true,
                                   probe: Probe(proxyResponded: false, ip: nil, milliseconds: nil),
                                   routes: Routes(), health: .degraded)

    func testRequiresRepeatedFailuresAndThrottlesRecoveryForTheSameProfile() {
        var recovery = TunnelRecoveryPolicy()
        XCTAssertFalse(recovery.shouldAttempt(for: active, after: stalled, at: 0, networkAvailable: true))
        XCTAssertFalse(recovery.shouldAttempt(for: active, after: stalled, at: 10, networkAvailable: true))
        XCTAssertFalse(recovery.shouldAttempt(for: active, after: stalled, at: 19, networkAvailable: true))
        XCTAssertTrue(recovery.shouldAttempt(for: active, after: stalled, at: 20, networkAvailable: true))
        XCTAssertFalse(recovery.shouldAttempt(for: active, after: stalled, at: 30, networkAvailable: true))
        XCTAssertFalse(recovery.shouldAttempt(for: active, after: stalled, at: 79, networkAvailable: true))
        XCTAssertTrue(recovery.shouldAttempt(for: active, after: stalled, at: 80, networkAvailable: true))
    }

    func testSamplesDuringAnotherOperationResetTheStreakWithoutSpendingARetry() {
        var recovery = TunnelRecoveryPolicy()
        var healthy = stalled
        healthy.health = .connected
        XCTAssertFalse(recovery.shouldAttempt(for: active, after: stalled, at: 0, networkAvailable: true))
        XCTAssertFalse(recovery.shouldAttempt(for: active, after: healthy, at: 12, networkAvailable: true, allowAttempt: false))
        XCTAssertFalse(recovery.shouldAttempt(for: active, after: stalled, at: 30, networkAvailable: true))
        XCTAssertFalse(recovery.shouldAttempt(for: active, after: stalled, at: 60, networkAvailable: true, allowAttempt: false))
        XCTAssertTrue(recovery.shouldAttempt(for: active, after: stalled, at: 61, networkAvailable: true))
    }

    func testBrokenOrUnverifiedRoutesDoNotRestartTheAgent() {
        var recovery = TunnelRecoveryPolicy()
        var ipCheckFailed = stalled
        ipCheckFailed.probe.proxyResponded = true
        var missingListener = stalled
        missingListener.listener = false
        var unpinned = active
        unpinned.hostPin = nil

        for (index, sample) in [stalled, ipCheckFailed, stalled, missingListener, stalled].enumerated() {
            XCTAssertFalse(recovery.shouldAttempt(for: active, after: sample, at: Double(index), networkAvailable: true))
        }
        XCTAssertFalse(recovery.shouldAttempt(for: active, after: stalled, at: 6, networkAvailable: false))
        XCTAssertFalse(recovery.shouldAttempt(for: active, after: stalled, at: 7, networkAvailable: true))
        XCTAssertFalse(recovery.shouldAttempt(for: unpinned, after: stalled, at: 8, networkAvailable: true))
        XCTAssertFalse(recovery.shouldAttempt(for: unpinned, after: stalled, at: 9, networkAvailable: true))
    }

    func testAnySuccessfulConnectBreaksTheStreakEvenIfBothIPChecksFail() {
        for acceptedOnFallback in [true, false] {
            var recovery = TunnelRecoveryPolicy()
            var unverified = stalled
            unverified.probe = Probe.monitor(port: 18890, expectedIP: active.egressIP) { _, _, _, trace in
                let result = trace == acceptedOnFallback ? "RD:200:000" : "RD:000:000"
                return Probe.parse(.init(status: 28, output: result, timedOut: false), millis: 3000, trace: trace)
            }
            XCTAssertEqual(GuardVerdict.check(unverified, expectedIP: active.egressIP), .unverified)
            XCTAssertFalse(recovery.shouldAttempt(for: active, after: stalled, at: 0, networkAvailable: true))
            for time: Double in [10, 30, 60, 90] {
                XCTAssertFalse(recovery.shouldAttempt(for: active, after: unverified, at: time, networkAvailable: true))
            }
            XCTAssertFalse(recovery.shouldAttempt(for: active, after: stalled, at: 100, networkAvailable: true))
            XCTAssertTrue(recovery.shouldAttempt(for: active, after: stalled, at: 120, networkAvailable: true))
        }
    }

    func testOfflineAndUnexpectedIPDiscardPriorFailures() {
        var mismatch = stalled
        mismatch.probe = Probe(proxyResponded: true, ip: "192.0.2.16", milliseconds: 40)
        XCTAssertEqual(GuardVerdict.check(mismatch, expectedIP: active.egressIP), .unknownIP)
        for (sample, online) in [(stalled, false), (mismatch, true)] {
            var policy = TunnelRecoveryPolicy()
            XCTAssertFalse(policy.shouldAttempt(for: active, after: stalled, at: 0, networkAvailable: true))
            XCTAssertFalse(policy.shouldAttempt(for: active, after: sample, at: 21, networkAvailable: online))
            XCTAssertFalse(policy.shouldAttempt(for: active, after: stalled, at: 40, networkAvailable: true))
            XCTAssertFalse(policy.shouldAttempt(for: active, after: stalled, at: 50, networkAvailable: true))
            XCTAssertTrue(policy.shouldAttempt(for: active, after: stalled, at: 60, networkAvailable: true))
        }
    }

    func testProxyRejectingAnIPServiceIsNotAStalledSSHConnection() {
        var rejected = stalled
        rejected.probe = Probe.monitor(expectedIP: active.egressIP) { _, _, _, trace in
            Probe.parse(.init(status: 56, output: trace ? "RD:000:000" : "RD:502:000", timedOut: false),
                        millis: 150, trace: trace)
        }
        var recovery = TunnelRecoveryPolicy()
        XCTAssertFalse(rejected.probe.proxyResponded)
        for time: Double in [0, 20, 40] {
            XCTAssertFalse(recovery.shouldAttempt(for: active, after: rejected, at: time, networkAvailable: true))
        }
    }

    func testStallHistoryDoesNotCrossNetworkChangesOrResetTheCooldown() {
        var policy = TunnelRecoveryPolicy()
        XCTAssertFalse(policy.shouldAttempt(for: active, after: stalled, at: 0, networkAvailable: true))
        policy.clearFailure()
        XCTAssertFalse(policy.shouldAttempt(for: active, after: stalled, at: 25, networkAvailable: true))
        XCTAssertTrue(policy.shouldAttempt(for: active, after: stalled, at: 45, networkAvailable: true))
        policy.clearFailure()
        var renamed = active
        renamed.name = "Renamed"
        XCTAssertFalse(policy.shouldAttempt(for: renamed, after: stalled, at: 50, networkAvailable: true))
        XCTAssertFalse(policy.shouldAttempt(for: renamed, after: stalled, at: 75, networkAvailable: true))
        XCTAssertTrue(policy.shouldAttempt(for: renamed, after: stalled, at: 105, networkAvailable: true))
    }

    func testAnAnsweredLivePortVetoesRestartEvenWhileLaunchdIsReconnecting() {
        var samplingRace = stalled
        samplingRace.health = .reconnecting
        samplingRace.agentRunning = false
        samplingRace.probe = Probe(proxyResponded: true, ip: active.egressIP, milliseconds: 50)
        var policy = TunnelRecoveryPolicy()
        XCTAssertFalse(policy.shouldAttempt(for: active, after: samplingRace, at: 0, networkAvailable: true))
        XCTAssertFalse(policy.shouldAttempt(for: active, after: samplingRace, at: 20, networkAvailable: true))
    }

    func testStuckReconnectingTriggersRecoveryAfterThresholdAndThrottles() {
        var recovery = TunnelRecoveryPolicy()
        let stuck = Snapshot(agentRunning: true, listener: false, sshReachable: nil,
                             probe: Probe(proxyResponded: false, ip: nil, milliseconds: nil),
                             routes: Routes(), health: .reconnecting)
        XCTAssertFalse(recovery.shouldAttempt(for: active, after: stuck, at: 100, networkAvailable: true))
        XCTAssertFalse(recovery.shouldAttempt(for: active, after: stuck, at: 119, networkAvailable: true))
        XCTAssertTrue(recovery.shouldAttempt(for: active, after: stuck, at: 120, networkAvailable: true))
        XCTAssertFalse(recovery.shouldAttempt(for: active, after: stuck, at: 150, networkAvailable: true))
        XCTAssertFalse(recovery.shouldAttempt(for: active, after: stuck, at: 175, networkAvailable: true))
        XCTAssertTrue(recovery.shouldAttempt(for: active, after: stuck, at: 180, networkAvailable: true))

        var unreachable = stuck
        unreachable.sshReachable = false
        XCTAssertFalse(recovery.shouldAttempt(for: active, after: unreachable, at: 300, networkAvailable: true))
        XCTAssertFalse(recovery.shouldAttempt(for: active, after: unreachable, at: 350, networkAvailable: true))
    }
}
