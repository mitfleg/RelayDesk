import Foundation
import Network
import RelayCore

@MainActor
final class LocalExtensionServer: ObservableObject {
    nonisolated static let port: UInt16 = 47891
    @Published private(set) var running = false
    @Published var enabled: Bool {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "extensionBridgeEnabled")
            if !demo {
                if enabled { start() } else { stop() }
            }
        }
    }

    private let demo: Bool
    private let statusProvider: @MainActor () -> StatusPayload
    private let queue = DispatchQueue(label: "app.relaydesk.extension-bridge")
    private var listener: NWListener?

    // Keep this projection anonymous. Browser extensions never get a bearer token,
    // a login, the device identifier, server addresses or a subscription link.
    struct CompanionAccount: Codable, Equatable, Sendable {
        enum State: String, Codable { case signedOut, checking, signedIn, delayed }
        let state: State
        let plans: [String]
        init(state: State, plans: [String] = []) {
            self.state = state
            self.plans = state == .signedIn ? ["plus", "private"].filter(plans.contains) : []
        }
    }

    struct StatusPayload: Codable, Equatable, Sendable {
        let version: String
        let guardEnabled: Bool
        let claudeAllowed: Bool
        let routes: [String: Bool]
        let protectedDomains: [String]
        var account: CompanionAccount = .init(state: .signedOut)
    }

    init(demo: Bool, statusProvider: @escaping @MainActor () -> StatusPayload) {
        self.demo = demo
        self.statusProvider = statusProvider
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "extensionBridgeEnabled") == nil {
            self.enabled = !demo
        } else {
            self.enabled = !demo && defaults.bool(forKey: "extensionBridgeEnabled")
        }
    }

    func start() {
        guard !demo, enabled, listener == nil else { return }
        do {
            let params = NWParameters.tcp
            params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Self.port)!)
            let server = try NWListener(using: params)
            listener = server
            server.stateUpdateHandler = { [weak self, weak server] state in
                Task { @MainActor in
                    guard let self, let server, self.listener === server else { return }
                    switch state {
                    case .ready: self.running = true
                    case .failed, .cancelled:
                        self.running = false
                        self.listener = nil
                    default: break
                    }
                }
            }
            server.newConnectionHandler = { [weak self] conn in
                self?.handleConnection(conn)
            }
            server.start(queue: queue)
        } catch {
            running = false
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        running = false
    }

    nonisolated static func validateHTTPRequest(_ raw: String) -> (method: String, origin: String?)? {
        guard let headerEnd = raw.range(of: "\r\n\r\n") ?? raw.range(of: "\n\n") else { return nil }
        let head = String(raw[..<headerEnd.lowerBound])
        let lines = head.components(separatedBy: .newlines).filter { !$0.isEmpty }
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0]).uppercased()
        let path = String(parts[1])
        guard (method == "GET" || method == "OPTIONS") && (path == "/v1/status" || path.hasPrefix("/v1/status?")) else {
            return nil
        }
        var host: String?
        var origin: String?
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if name == "host" { host = value.lowercased() }
            if name == "origin" { origin = value }
        }
        guard host == "127.0.0.1:\(Self.port)" else { return nil }
        if let origin, !origin.hasPrefix("chrome-extension://") && !origin.hasPrefix("moz-extension://") {
            return nil
        }
        return (method, origin)
    }

    private nonisolated func handleConnection(_ connection: NWConnection) {
        final class RequestBuffer: @unchecked Sendable {
            var data = Data()
            var finished = false
            var cancelTimeout: (@Sendable () -> Void)?
        }
        let buffer = RequestBuffer()
        let timeoutWork = DispatchWorkItem { [weak connection] in
            guard !buffer.finished else { return }
            buffer.finished = true
            let bad = "HTTP/1.1 408 Request Timeout\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"
            connection?.send(content: Data(bad.utf8), completion: .contentProcessed { _ in connection?.cancel() })
        }
        buffer.cancelTimeout = { timeoutWork.cancel() }
        queue.asyncAfter(deadline: .now() + .seconds(3), execute: timeoutWork)
        connection.start(queue: queue)

        @Sendable func receiveNext() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] chunk, _, isComplete, error in
                guard !buffer.finished else { return }
                guard let self else {
                    buffer.finished = true
                    buffer.cancelTimeout?()
                    connection.cancel()
                    return
                }
                if let chunk, !chunk.isEmpty {
                    buffer.data.append(chunk)
                }
                let maxRequestBytes = 16 * 1024
                if buffer.data.count > maxRequestBytes {
                    buffer.finished = true
                    buffer.cancelTimeout?()
                    let tooLarge = "HTTP/1.1 431 Request Header Fields Too Large\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"
                    connection.send(content: Data(tooLarge.utf8), completion: .contentProcessed { _ in connection.cancel() })
                    return
                }
                let text = String(data: buffer.data, encoding: .utf8)
                let hasEndOfHeaders = text?.contains("\r\n\r\n") == true || text?.contains("\n\n") == true
                if error == nil && !isComplete && !hasEndOfHeaders {
                    receiveNext()
                    return
                }
                buffer.finished = true
                buffer.cancelTimeout?()
                guard error == nil, let text, let req = Self.validateHTTPRequest(text) else {
                    let forbidden = "HTTP/1.1 403 Forbidden\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"
                    connection.send(content: Data(forbidden.utf8), completion: .contentProcessed { _ in connection.cancel() })
                    return
                }
                if req.method == "OPTIONS" {
                    let cors = req.origin.map { "Access-Control-Allow-Origin: \($0)\r\n" } ?? ""
                    let reply = "HTTP/1.1 204 No Content\r\n\(cors)Access-Control-Allow-Methods: GET, OPTIONS\r\nConnection: close\r\n\r\n"
                    connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
                    return
                }
                Task { @MainActor in
                    let payload = self.statusProvider()
                    let body = (try? JSONEncoder().encode(payload)) ?? Data("{}".utf8)
                    let cors = req.origin.map { "Access-Control-Allow-Origin: \($0)\r\n" } ?? ""
                    let headers = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n\(cors)Cache-Control: no-store\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                    var full = Data(headers.utf8)
                    full.append(body)
                    connection.send(content: full, completion: .contentProcessed { _ in connection.cancel() })
                }
            }
        }
        receiveNext()
    }
}
