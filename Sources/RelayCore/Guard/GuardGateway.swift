import Foundation
import Network
import Darwin

public final class GuardGateway: @unchecked Sendable {
    public enum Event: Sendable { case ready(UInt16), unavailable(String), blocked, expired }
    private let queue = DispatchQueue(label: "app.relaydesk.claude-guard")
    private let upstreamPort: NWEndpoint.Port
    private let report: @Sendable (Event) -> Void
    private var listener: NWListener?
    private var ipv6Reservation: Int32?
    private var clock: DispatchSourceTimer?
    private var allowedUntil: ContinuousClock.Instant?
    private var flows: [UUID: Bridge] = [:]

    public init(upstreamPort: UInt16 = UInt16(Ports.local), report: @escaping @Sendable (Event) -> Void) {
        self.upstreamPort = NWEndpoint.Port(rawValue: upstreamPort)!
        self.report = report
    }

    public func start() {
        queue.async { [self] in
            guard listener == nil else { return }
            do {
                let parameters = NWParameters.tcp
                parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
                let server = try NWListener(using: parameters)
                listener = server
                server.stateUpdateHandler = { [weak self, weak server] state in
                    guard let self, let server, self.listener === server else { return }
                    switch state {
                    case .ready:
                        if let port = server.port { self.reserveIPv6(port: port.rawValue) }
                    case .failed(let error):
                        self.close()
                        self.report(.unavailable("IPv4: \(error)"))
                    default: break
                    }
                }
                server.newConnectionHandler = { [weak self] in self?.accept($0) }
                server.start(queue: queue)
                let timer = DispatchSource.makeTimerSource(queue: queue)
                timer.schedule(deadline: .now(), repeating: .milliseconds(500))
                timer.setEventHandler { [weak self] in self?.expireIfNeeded() }
                timer.resume()
                clock = timer
            } catch { report(.unavailable("IPv4: \(error)")) }
        }
    }

    public func allow(until deadline: ContinuousClock.Instant) {
        queue.async { [self] in
            if let allowedUntil, allowedUntil <= .now { closeFlows() }
            allowedUntil = deadline
            expireIfNeeded()
        }
    }

    public func stop() { queue.async { [self] in close() } }

    public func revoke() {
        queue.sync {
            allowedUntil = nil
            closeFlows()
        }
    }

    // Seatbelt's "localhost" also permits ::1. Reserve that address without
    // listening so another service cannot claim the same port over IPv6.
    private func reserveIPv6(port: UInt16) {
        guard ipv6Reservation == nil else { return }
        let fd = socket(AF_INET6, SOCK_STREAM, 0)
        guard fd >= 0 else {
            let code = errno
            close()
            report(.unavailable("IPv6 socket: \(code)"))
            return
        }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var v6Only: Int32 = 1
        var address = sockaddr_in6()
        address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        address.sin6_family = sa_family_t(AF_INET6)
        address.sin6_port = port.bigEndian
        address.sin6_addr = in6addr_loopback
        let size = socklen_t(MemoryLayout<sockaddr_in6>.size)
        guard setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &v6Only, socklen_t(MemoryLayout<Int32>.size)) == 0,
              withUnsafePointer(to: &address, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                  Darwin.bind(fd, $0, size)
              }}) == 0 else {
            let code = errno
            Darwin.close(fd)
            close()
            report(.unavailable("IPv6 bind: \(code)"))
            return
        }
        ipv6Reservation = fd
        report(.ready(port))
    }

    private func accept(_ incoming: NWConnection) {
        expireIfNeeded()
        guard allowedUntil != nil, flows.count < 128 else {
            incoming.cancel()
            if allowedUntil == nil { report(.blocked) }
            return
        }
        let id = UUID()
        let outgoing = NWConnection(host: "127.0.0.1", port: upstreamPort, using: .tcp)
        let flow = Bridge(incoming, outgoing, routeIsVerified: { [weak self] in
            guard let deadline = self?.allowedUntil else { return false }
            return deadline > .now
        }, didClose: { [weak self] in self?.flows.removeValue(forKey: id) })
        flows[id] = flow
        flow.start(on: queue)
    }

    private func expireIfNeeded() {
        guard let deadline = allowedUntil, ContinuousClock.now >= deadline else { return }
        allowedUntil = nil
        closeFlows()
        report(.expired)
    }

    private func closeFlows() {
        let open = Array(flows.values)
        flows.removeAll()
        open.forEach { $0.cancel() }
    }

    private func close() {
        clock?.cancel()
        clock = nil
        listener?.cancel()
        listener = nil
        if let ipv6Reservation { Darwin.close(ipv6Reservation) }
        ipv6Reservation = nil
        allowedUntil = nil
        closeFlows()
    }
}

private final class Bridge {
    private let client: NWConnection
    private let target: NWConnection
    private let routeIsVerified: () -> Bool
    private let didClose: () -> Void
    private var ready = 0
    private var finished = false
    private var completedStreams = 0

    init(_ client: NWConnection, _ target: NWConnection, routeIsVerified: @escaping () -> Bool,
         didClose: @escaping () -> Void) {
        self.client = client
        self.target = target
        self.routeIsVerified = routeIsVerified
        self.didClose = didClose
    }

    func start(on queue: DispatchQueue) {
        for connection in [client, target] {
            connection.stateUpdateHandler = { [weak self] status in
                guard let self, !self.finished else { return }
                switch status {
                case .ready:
                    self.ready += 1
                    if self.ready == 2 {
                        self.relay(self.client, to: self.target)
                        self.relay(self.target, to: self.client)
                    }
                case .failed, .cancelled:
                    self.cancel()
                default: break
                }
            }
            connection.start(queue: queue)
        }
    }

    func cancel() {
        guard !finished else { return }
        finished = true
        client.cancel()
        target.cancel()
        didClose()
    }

    private func relay(_ from: NWConnection, to: NWConnection) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] bytes, _, complete, error in
            guard let self, !self.finished else { return }
            guard error == nil, self.routeIsVerified() else { self.cancel(); return }
            to.send(content: bytes, contentContext: complete ? .finalMessage : .defaultMessage, isComplete: complete,
                    completion: .contentProcessed { [weak self] error in
                guard let self, !self.finished else { return }
                if error != nil { self.cancel(); return }
                if complete {
                    self.completedStreams += 1
                    if self.completedStreams == 2 { self.cancel() }
                } else {
                    self.relay(from, to: to)
                }
            })
        }
    }
}
