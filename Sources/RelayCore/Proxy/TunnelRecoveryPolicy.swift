import Foundation

public struct TunnelRecoveryPolicy {
    private static let stallSeconds: TimeInterval = 20
    private static let retrySeconds: TimeInterval = 60

    private var profile: Profile?
    private var failure: (health: Health, since: TimeInterval)?
    private var lastAttempt: TimeInterval?

    public init() {}

    public static func needsRecovery(_ snapshot: Snapshot) -> Bool {
        guard snapshot.sshReachable != false, snapshot.probe.transportFailed else { return false }
        switch snapshot.health {
        case .reconnecting: return !snapshot.agentRunning || !snapshot.listener
        case .degraded: return snapshot.agentRunning && snapshot.listener
        default: return false
        }
    }

    public mutating func clearFailure() {
        failure = nil
    }

    public mutating func shouldAttempt(for active: Profile?, after snapshot: Snapshot,
                                       at uptime: TimeInterval, networkAvailable: Bool, allowAttempt: Bool = true) -> Bool {
        if TunnelController.routeChanged(profile, active) {
            self = Self()
            profile = active
        }
        guard networkAvailable, (active?.isExternalProxy == true || (active?.hostPin != nil && active?.identityFile != nil)),
              active?.egressIP != nil,
              Self.needsRecovery(snapshot) else {
            clearFailure()
            return false
        }
        guard let failure, failure.health == snapshot.health else {
            failure = (snapshot.health, uptime)
            return false
        }
        guard allowAttempt, uptime - failure.since >= Self.stallSeconds,
              lastAttempt.map({ uptime - $0 >= Self.retrySeconds }) ?? true else { return false }
        lastAttempt = uptime
        clearFailure()
        return true
    }
}
