import Foundation

public struct TunnelRecoveryPolicy {
    private static let requiredFailures = 2
    private static let stalledReconnectingSeconds: TimeInterval = 20
    private static let retrySeconds: TimeInterval = 60

    private var profile: Profile?
    private var consecutiveFailures = 0
    private var reconnectingSince: TimeInterval?
    private var lastAttempt: TimeInterval?

    public init() {}

    public mutating func shouldAttempt(for active: Profile?, after snapshot: Snapshot,
                                       at uptime: TimeInterval, networkAvailable: Bool) -> Bool {
        if active != profile {
            self = Self()
            profile = active
        }
        guard networkAvailable, active?.hostPin != nil, active?.identityFile != nil, active?.egressIP != nil else {
            consecutiveFailures = 0
            reconnectingSince = nil
            return false
        }
        if snapshot.health == .reconnecting && snapshot.sshReachable != false {
            consecutiveFailures = 0
            guard let started = reconnectingSince else {
                reconnectingSince = uptime
                return false
            }
            guard uptime - started >= Self.stalledReconnectingSeconds,
                  lastAttempt.map({ uptime - $0 >= Self.retrySeconds }) ?? true else { return false }
            lastAttempt = uptime
            reconnectingSince = nil
            return true
        }
        reconnectingSince = nil
        guard snapshot.health == .degraded, snapshot.agentRunning, snapshot.listener,
              !snapshot.probe.proxyResponded || snapshot.probe.failedIndependentChecks else {
            consecutiveFailures = 0
            return false
        }
        consecutiveFailures = min(consecutiveFailures + 1, Self.requiredFailures)
        guard consecutiveFailures == Self.requiredFailures,
              lastAttempt.map({ uptime - $0 >= Self.retrySeconds }) ?? true else { return false }
        lastAttempt = uptime
        consecutiveFailures = 0
        return true
    }
}
