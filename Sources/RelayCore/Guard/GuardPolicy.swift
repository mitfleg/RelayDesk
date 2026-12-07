import Foundation
import Darwin

public enum GuardVerdict: String, Sendable {
    case unverified, allowed, unknownIP

    public static func check(_ snapshot: Snapshot, profiles: Profiles) -> Self {
        check(snapshot, expectedIP: profiles.active?.egressIP)
    }

    public static func check(_ snapshot: Snapshot, expectedIP: String?) -> Self {
        guard let expectedIP, InputRules.ip(expectedIP),
              snapshot.agentRunning, snapshot.listener, snapshot.probe.proxyResponded,
              let ip = snapshot.probe.ip, InputRules.ip(ip) else { return .unverified }
        return InputRules.sameIP(expectedIP, ip) ? .allowed : .unknownIP
    }
}

public struct GuardEndpoint: Codable, Sendable {
    public let port: UInt16
    public let pid: Int32

    public init(port: UInt16, pid: Int32 = getpid()) {
        self.port = port
        self.pid = pid
    }

    public var proxyURL: String { "http://127.0.0.1:\(port)" }

    public var sandboxProfile: String {
        "(version 1)(allow default)(deny network-outbound)" +
        "(allow network-outbound (remote tcp \"localhost:\(port)\"))"
    }

    public static func location(_ paths: Paths) -> URL {
        paths.root.appendingPathComponent("claude-guard.json")
    }

    public func save(to paths: Paths) throws {
        try Run.atomic(JSONEncoder().encode(self), at: Self.location(paths))
    }

    public static func load(_ paths: Paths, executable: String) throws -> Self {
        let url = location(paths)
        let endpoint = try? JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        guard let endpoint, endpoint.port != 0, endpoint.pid > 1, endpoint.pid != getpid() else {
            throw RelayError("Откройте RelayDesk и включите защиту Claude.")
        }
        var buffer = [CChar](repeating: 0, count: 4096)
        let size = buffer.count
        let n = proc_pidpath(endpoint.pid, &buffer, UInt32(size))
        guard n > 0, URL(fileURLWithPath: String(cString: buffer)).resolvingSymlinksInPath()
                == URL(fileURLWithPath: executable).resolvingSymlinksInPath() else {
            throw RelayError("Шлюз RelayDesk недоступен. Откройте приложение и проверьте защиту Claude.")
        }
        return endpoint
    }

    public func verifyRoute() -> Bool {
        Probe.measure(port: Int(port), timeout: 5).ip != nil ||
        Probe.measure(port: Int(port), timeout: 5, expectedIP: "::").ip != nil
    }
}
