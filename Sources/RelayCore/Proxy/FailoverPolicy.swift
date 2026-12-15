import Foundation

public struct FailoverPolicy {
    public static let outageSeconds: TimeInterval = 60
    private static let retrySeconds: TimeInterval = 300

    private struct Pair: Equatable {
        let active: String
        let backup: String
    }

    private var pair: Pair?
    private var firstFailure: TimeInterval?
    private var lastAttempt: TimeInterval?

    public init() {}

    public mutating func candidate(in profiles: Profiles, after snapshot: Snapshot,
                                   at uptime: TimeInterval, networkAvailable: Bool,
                                   service: ProxyService = .claude, allowAttempt: Bool = true) -> Profile? {
        let active = profiles.active(for: service)
        let backup = profiles.backup(for: service)
        let available = profiles.availableBackups(for: service)
        guard let active, let backup,
              active.id != backup.id, available.contains(where: { $0.id == backup.id }) else {
            self = FailoverPolicy()
            return nil
        }

        let current = Pair(active: active.id, backup: backup.id)
        if current != pair {
            self = FailoverPolicy()
            pair = current
        }

        guard networkAvailable, canFailOver(after: snapshot) else {
            firstFailure = nil
            if snapshot.health == .connected { lastAttempt = nil }
            return nil
        }
        guard let firstFailure else {
            self.firstFailure = uptime
            return nil
        }
        guard allowAttempt, uptime - firstFailure >= Self.outageSeconds else { return nil }
        if let lastAttempt, uptime - lastAttempt < Self.retrySeconds { return nil }
        lastAttempt = uptime
        return backup
    }

    private func canFailOver(after snapshot: Snapshot) -> Bool {
        switch snapshot.health {
        case .reconnecting, .disconnected, .degraded:
            // A new connection to the SSH port can fail while the existing forward still answers.
            return snapshot.probe.transportFailed || snapshot.probe.ip != nil
        case .connected, .checking, .idle, .paused: return false
        }
    }
}
