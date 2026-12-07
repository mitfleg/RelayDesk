import Foundation

public enum Health: String, Sendable {
    case connected = "Connected", reconnecting = "Reconnecting", degraded = "Degraded", disconnected = "Disconnected"
    case checking = "Checking", idle = "No server selected", paused = "Paused"
}

public struct Snapshot: Sendable {
    public var checkedAt: Date
    public var agentRunning: Bool
    public var listener: Bool
    public var sshReachable: Bool?
    public var probe: Probe
    public var routes: Routes
    public var health: Health
    public init(checkedAt: Date = Date(), agentRunning: Bool, listener: Bool, sshReachable: Bool? = nil,
                probe: Probe, routes: Routes, health: Health) {
        self.checkedAt = checkedAt; self.agentRunning = agentRunning; self.listener = listener
        self.sshReachable = sshReachable; self.probe = probe; self.routes = routes; self.health = health
    }
}

public enum Monitor {
    public static func measure(_ db: Profiles, _ paths: Paths) -> Snapshot {
        let agent = Launchd().running(paths.label(db.legacyTunnel == true))
        let listener = Run.call("/usr/bin/nc", ["-z", "-G", "1", "127.0.0.1", String(Ports.local)], timeout: 2).ok
        let probe = listener && db.active != nil ? Probe.monitor(expectedIP: db.active?.egressIP) :
            Probe(proxyResponded: false, ip: nil, milliseconds: nil, detail: "На локальном порту нет активного прокси.")
        var reachable: Bool?
        if let p = db.active, probe.ip == nil {
            reachable = Run.call("/usr/bin/nc", ["-z", "-G", "3", "-w", "3", p.host, String(p.sshPort)], timeout: 5).ok
        }
        let routes = Routing.measure(paths)
        let state: Health
        if let p = db.active {
            if reachable == false { state = .disconnected }
            else if !agent || !listener { state = .reconnecting }
            else if (try? probe.require(p.egressIP)) == nil { state = .degraded }
            else { state = .connected }
        } else { state = .idle }
        return Snapshot(agentRunning: agent, listener: listener, sshReachable: reachable, probe: probe, routes: routes, health: state)
    }

    public static func measureGemini(_ db: Profiles) -> Snapshot {
        let agent = Launchd().running(Paths.geminiTunnelLabel)
        let listener = Run.call("/usr/bin/nc", ["-z", "-G", "1", "127.0.0.1", String(Ports.gemini)], timeout: 2).ok
        let active = db.gemini
        let probe = listener && active != nil ? Probe.monitor(port: Ports.gemini, expectedIP: active?.egressIP) :
            Probe(proxyResponded: false, ip: nil, milliseconds: nil, detail: "На порту Gemini нет активного прокси.")
        var reachable: Bool?
        if let active, probe.ip == nil {
            reachable = Run.call("/usr/bin/nc", ["-z", "-G", "3", "-w", "3", active.host, String(active.sshPort)], timeout: 5).ok
        }
        let state: Health
        if let active {
            if reachable == false { state = .disconnected }
            else if !agent || !listener { state = .reconnecting }
            else if (try? probe.require(active.egressIP)) == nil { state = .degraded }
            else { state = .connected }
        } else { state = .idle }
        return Snapshot(agentRunning: agent, listener: listener, sshReachable: reachable, probe: probe,
                        routes: Routes(codeConfigured: true), health: state)
    }
}
