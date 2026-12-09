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
        XCTAssertTrue(recovery.shouldAttempt(for: active, after: stalled, at: 5, networkAvailable: true))
        XCTAssertFalse(recovery.shouldAttempt(for: active, after: stalled, at: 60, networkAvailable: true))
        XCTAssertFalse(recovery.shouldAttempt(for: active, after: stalled, at: 64, networkAvailable: true))
        XCTAssertTrue(recovery.shouldAttempt(for: active, after: stalled, at: 65, networkAvailable: true))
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

    func testRecoveryCanFixRepeatedStallsAfterConnectWhenBothChecksFailed() {
        var recovery = TunnelRecoveryPolicy()
        var stalledAfterConnect = stalled
        stalledAfterConnect.probe.proxyResponded = true
        stalledAfterConnect.probe.failedIndependentChecks = true
        XCTAssertFalse(recovery.shouldAttempt(for: active, after: stalledAfterConnect, at: 0, networkAvailable: true))
        XCTAssertTrue(recovery.shouldAttempt(for: active, after: stalledAfterConnect, at: 5, networkAvailable: true))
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
