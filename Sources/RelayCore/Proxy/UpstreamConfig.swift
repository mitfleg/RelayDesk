import Foundation

public enum UpstreamProtocol: String, Codable, CaseIterable, Identifiable, Sendable {
    case socks5, http, vless, trojan, shadowsocks

    public var id: Self { self }
    public var title: String {
        switch self {
        case .socks5: return "SOCKS5"
        case .http: return "HTTP / HTTPS"
        case .vless: return "VLESS (Reality / TLS)"
        case .trojan: return "Trojan"
        case .shadowsocks: return "Shadowsocks"
        }
    }

    var mihomoType: String {
        switch self {
        case .socks5: return "socks5"
        case .http: return "http"
        case .vless: return "vless"
        case .trojan: return "trojan"
        case .shadowsocks: return "ss"
        }
    }
}

public struct UpstreamConfig: Codable, Equatable, Sendable {
    public static let supportedNetworks = ["tcp", "xhttp", "ws", "httpupgrade", "grpc", "h2"]

    public var proto: UpstreamProtocol
    public var server: String
    public var port: Int
    public var username: String?
    public var tls: Bool
    public var sni: String?
    public var network: String?
    public var wsPath: String?
    public var wsHost: String?
    public var xhttpMode: String?
    public var grpcServiceName: String?
    public var realityPublicKey: String?
    public var realityShortID: String?
    public var clientFingerprint: String?
    // SHA-256 of the server certificate (VLESS pcs), independent of the client TLS fingerprint.
    public var certificateSHA256: String?
    public var cipher: String?
    public var flow: String?
    public var secretHash: String?
    // Local preference only. Never accept interface selection from an imported link.
    public var directInterface: String?

    public init(proto: UpstreamProtocol, server: String, port: Int, username: String? = nil,
                tls: Bool = false, sni: String? = nil, network: String? = nil,
                wsPath: String? = nil, wsHost: String? = nil,
                xhttpMode: String? = nil, grpcServiceName: String? = nil,
                realityPublicKey: String? = nil, realityShortID: String? = nil,
                clientFingerprint: String? = nil, cipher: String? = nil, flow: String? = nil,
                secretHash: String? = nil, directInterface: String? = nil, certificateSHA256: String? = nil) {
        self.proto = proto
        self.server = server
        self.port = port
        self.username = username
        self.tls = tls
        self.sni = sni
        self.network = Self.canonicalNetwork(network)
        self.wsPath = wsPath
        self.wsHost = wsHost
        self.xhttpMode = xhttpMode
        self.grpcServiceName = grpcServiceName
        self.realityPublicKey = realityPublicKey
        self.realityShortID = realityShortID
        self.clientFingerprint = clientFingerprint
        self.certificateSHA256 = certificateSHA256
        self.cipher = cipher
        self.flow = flow
        self.secretHash = secretHash
        self.directInterface = directInterface
    }

    public static func canonicalNetwork(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !trimmed.isEmpty else { return nil }
        switch trimmed {
        case "raw": return "tcp"
        case "splithttp": return "xhttp"
        case "http": return "h2"
        default: return trimmed
        }
    }

    public var valid: Bool {
        if let pin = certificateSHA256 {
            guard proto == .vless, tls, realityPublicKey == nil, realityShortID == nil,
                  pin.utf8.count == 64, pin.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else { return false }
        }
        if let name = directInterface {
            guard proto == .vless, Self.isPhysicalInterface(name) else { return false }
        }
        let net = Self.canonicalNetwork(network)
        return InputRules.host(server) && (1...65535).contains(port)
            && (username == nil || Self.safeToken(username!, max: 128))
            && (sni == nil || InputRules.host(sni!))
            && (net == nil || Self.supportedNetworks.contains(net!))
            && (wsPath == nil || Self.safeToken(wsPath!, max: 256))
            && (wsHost == nil || InputRules.host(wsHost!))
            && (xhttpMode == nil || Self.safeToken(xhttpMode!, max: 32))
            && (grpcServiceName == nil || Self.safeToken(grpcServiceName!, max: 256))
            && (realityPublicKey == nil || Self.safeToken(realityPublicKey!, max: 128))
            && (realityShortID == nil || Self.safeToken(realityShortID!, max: 64))
            && (clientFingerprint == nil || Self.safeToken(clientFingerprint!, max: 64))
            && (cipher == nil || Self.safeToken(cipher!, max: 64))
            && (flow == nil || Self.safeToken(flow!, max: 64))
    }

    static func isPhysicalInterface(_ name: String) -> Bool {
        name.hasPrefix("en") && (3...6).contains(name.utf8.count) && name.utf8.dropFirst(2).allSatisfy { (48...57).contains($0) }
    }

    private static func safeToken(_ value: String, max: Int) -> Bool {
        !value.isEmpty && value.utf8.count <= max &&
            !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    }
}

public enum UpstreamSecretStore {
    public static func url(for profileID: String, paths: Paths) -> URL {
        let safeID = profileID.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "..", with: "_")
        return paths.keys.appendingPathComponent("upstream-\(safeID).secret")
    }

    public static func save(_ secret: String?, for profileID: String, paths: Paths) throws {
        let target = url(for: profileID, paths: paths)
        guard let secret, !secret.isEmpty else {
            try? FileManager.default.removeItem(at: target)
            return
        }
        try Run.atomic(Data(secret.utf8), at: target, permissions: 0o600)
    }

    public static func load(for profileID: String, paths: Paths) -> String? {
        let target = url(for: profileID, paths: paths)
        guard let data = try? Data(contentsOf: target),
              let value = String(data: data, encoding: .utf8),
              !value.isEmpty else { return nil }
        return value
    }

    public static func remove(for profileID: String, paths: Paths) {
        try? FileManager.default.removeItem(at: url(for: profileID, paths: paths))
    }
}

public enum UpstreamURIParser {
    public struct Parsed: Equatable, Sendable {
        public let config: UpstreamConfig
        public let secret: String?
        public let suggestedName: String?
    }

    public static func parse(_ raw: String) throws -> Parsed {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("vless\\://") {
            trimmed.remove(at: trimmed.index(trimmed.startIndex, offsetBy: 5))
        }
        guard !trimmed.isEmpty, !trimmed.contains(where: { $0.isNewline || $0 == "\0" }) else {
            throw RelayError("Вставьте ссылку прокси (socks5://, http://, vless://, trojan:// или ss://).")
        }
        if let colon = trimmed.firstIndex(of: ":"), InputRules.ip(String(trimmed[..<colon])) {
            // Provider credentials are literal. A password may contain colons or URL delimiters.
            let fields = trimmed.split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false)
            guard fields.count == 4, fields[1].allSatisfy({ $0.isNumber }), let port = Int(fields[1]),
                  !fields[2].contains(where: \.isWhitespace), fields[3].first?.isWhitespace == false,
                  fields[3].utf8.count <= 255, !fields[3].unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
                throw RelayError("Проверьте строку SOCKS5. Нужны IP, порт, логин и пароль через двоеточие.")
            }
            let config = UpstreamConfig(proto: .socks5, server: String(fields[0]), port: port, username: String(fields[2]))
            guard config.valid else { throw RelayError("Проверьте порт и логин SOCKS5.") }
            return Parsed(config: config, secret: String(fields[3]), suggestedName: "SOCKS5")
        }
        guard let schemeEnd = trimmed.range(of: "://") else {
            throw RelayError("Вставьте ссылку прокси или строку SOCKS5 в формате IP:порт:логин:пароль.")
        }
        let scheme = String(trimmed[..<schemeEnd.lowerBound]).lowercased()
        switch scheme {
        case "ss":
            return try parseShadowsocks(trimmed)
        case "socks", "socks5", "http", "https", "vless", "trojan":
            return try parseStandardURL(trimmed, scheme: scheme)
        default:
            throw RelayError("Неподдерживаемый протокол прокси.")
        }
    }

    private static func parseStandardURL(_ raw: String, scheme: String) throws -> Parsed {
        guard let components = URLComponents(string: raw),
              let host = components.host, !host.isEmpty else {
            throw RelayError("Не удалось разобрать адрес сервера из ссылки.")
        }
        let normalizedHost = InputRules.normalizedHost(host)
        let defaultPort = (scheme == "https" || scheme == "vless" || scheme == "trojan") ? 443 :
            scheme == "http" ? 8080 : 1080
        let port = components.port ?? defaultPort
        let query = Dictionary(
            (components.queryItems ?? []).compactMap { item in
                item.value.map { (item.name.lowercased(), $0) }
            },
            uniquingKeysWith: { _, last in last }
        )
        let fragment = components.fragment?.removingPercentEncoding?.trimmingCharacters(in: .whitespacesAndNewlines)

        let proto: UpstreamProtocol
        switch scheme {
        case "socks", "socks5": proto = .socks5
        case "http", "https": proto = .http
        case "vless": proto = .vless
        case "trojan": proto = .trojan
        default: throw RelayError("Неподдерживаемый протокол.")
        }

        let user = components.user?.removingPercentEncoding
        let password = components.password?.removingPercentEncoding
        let secret: String?
        let username: String?
        if proto == .vless || proto == .trojan {
            secret = user
            username = nil
        } else {
            username = user
            secret = password
        }

        let security = query["security"]?.lowercased()
        let tls = scheme == "https" || proto == .trojan || security == "tls" || security == "reality"
        let sni = query["sni"]?.nilIfEmpty ?? query["peer"]?.nilIfEmpty
        let network = UpstreamConfig.canonicalNetwork(query["type"])
        let wsPath = query["path"]?.nilIfEmpty
        let wsHost = (query["host"]?.nilIfEmpty ?? query["authority"]?.nilIfEmpty).map(InputRules.normalizedHost)
        let xhttpMode = query["mode"]?.lowercased().nilIfEmpty
        let grpcServiceName = query["servicename"]?.nilIfEmpty
        let pbk = query["pbk"]?.nilIfEmpty
        let sid = query["sid"]?.nilIfEmpty
        let fp = query["fp"]?.nilIfEmpty
        let pins = (components.queryItems ?? []).filter { $0.name.lowercased() == "pcs" }
        var certificateSHA256: String?
        if !pins.isEmpty {
            guard pins.count == 1, proto == .vless, security == "tls",
                  let value = pins.first?.value,
                  value.range(of: #"\A(?:[a-fA-F0-9]{64}|(?:[a-fA-F0-9]{2}:){31}[a-fA-F0-9]{2})\z"#,
                              options: .regularExpression) != nil else {
                throw RelayError("Проверьте отпечаток сертификата TLS в ссылке VLESS.")
            }
            certificateSHA256 = value.replacingOccurrences(of: ":", with: "").lowercased()
        }
        let flow = query["flow"]?.nilIfEmpty

        let config = UpstreamConfig(proto: proto, server: normalizedHost, port: port, username: username,
                                    tls: tls, sni: sni, network: network, wsPath: wsPath, wsHost: wsHost,
                                    xhttpMode: xhttpMode, grpcServiceName: grpcServiceName,
                                    realityPublicKey: pbk, realityShortID: sid,
                                    clientFingerprint: fp, cipher: nil, flow: flow, certificateSHA256: certificateSHA256)
        guard config.valid else {
            throw RelayError("Некорректные параметры сервера или транспорта в ссылке.")
        }
        return Parsed(config: config, secret: secret, suggestedName: fragment?.nilIfEmpty)
    }

    private static func parseShadowsocks(_ raw: String) throws -> Parsed {
        let withoutScheme = String(raw.dropFirst(5))
        let fragmentParts = withoutScheme.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let body = String(fragmentParts[0])
        let name = fragmentParts.count > 1 ? String(fragmentParts[1]).removingPercentEncoding?.trimmingCharacters(in: .whitespacesAndNewlines) : nil

        let queryStripped = body.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? body
        let atParts = queryStripped.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)
        let decodedUserInfo: String
        let hostPortPart: String
        if atParts.count == 2 {
            let userRaw = String(atParts[0]).removingPercentEncoding ?? String(atParts[0])
            decodedUserInfo = decodeBase64Flexible(userRaw) ?? userRaw
            hostPortPart = String(atParts[1]).split(separator: "/", maxSplits: 1).first.map(String.init) ?? String(atParts[1])
        } else {
            let stripped = queryStripped.split(separator: "/", maxSplits: 1).first.map(String.init) ?? queryStripped
            guard let full = decodeBase64Flexible(stripped),
                  let at = full.lastIndex(of: "@") else {
                throw RelayError("Некорректная ссылка Shadowsocks.")
            }
            let rawCreds = String(full[..<at])
            decodedUserInfo = rawCreds.removingPercentEncoding ?? rawCreds
            hostPortPart = String(full[full.index(after: at)...])
        }

        let credParts = decodedUserInfo.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard credParts.count == 2 else {
            throw RelayError("В ссылке Shadowsocks должны быть шифр и пароль.")
        }
        let cipher = String(credParts[0]).removingPercentEncoding ?? String(credParts[0])
        let password = String(credParts[1]).removingPercentEncoding ?? String(credParts[1])

        guard let colon = hostPortPart.lastIndex(of: ":"),
              let port = Int(hostPortPart[hostPortPart.index(after: colon)...]) else {
            throw RelayError("В ссылке Shadowsocks отсутствует порт.")
        }
        let server = InputRules.normalizedHost(String(hostPortPart[..<colon]))
        let config = UpstreamConfig(proto: .shadowsocks, server: server, port: port, cipher: cipher)
        guard config.valid else {
            throw RelayError("Некорректный адрес или шифр Shadowsocks.")
        }
        return Parsed(config: config, secret: password, suggestedName: name?.nilIfEmpty)
    }

    private static func decodeBase64Flexible(_ raw: String) -> String? {
        var padded = raw.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let rem = padded.count % 4
        if rem > 0 { padded += String(repeating: "=", count: 4 - rem) }
        guard let data = Data(base64Encoded: padded), let text = String(data: data, encoding: .utf8) else { return nil }
        return text
    }
}

public enum MihomoUpstreamConfig {
    public static func data(profile: Profile, secret: String?, listenPort: Int) throws -> Data {
        guard let upstream = profile.upstream, upstream.valid, (1...65535).contains(listenPort) else {
            throw RelayError("Некорректная конфигурация внешнего прокси.")
        }
        var outbound: [String: Any] = [
            "name": "upstream",
            "type": upstream.proto.mihomoType,
            "server": upstream.server,
            "port": upstream.port,
        ]
        switch upstream.proto {
        case .socks5, .http:
            if let user = upstream.username { outbound["username"] = user }
            if let secret { outbound["password"] = secret }
            if upstream.tls {
                outbound["tls"] = true
                if let sni = upstream.sni { outbound["sni"] = sni }
            }
        case .vless:
            guard let uuid = secret, !uuid.isEmpty else {
                throw RelayError("Для VLESS требуется UUID.")
            }
            outbound["uuid"] = uuid
            if let name = upstream.directInterface { outbound["interface-name"] = name }
            outbound["udp"] = false
            outbound["tls"] = upstream.tls
            if let sni = upstream.sni { outbound["servername"] = sni }
            if let pin = upstream.certificateSHA256 { outbound["fingerprint"] = pin }
            if let fp = upstream.clientFingerprint { outbound["client-fingerprint"] = fp }
            if let flow = upstream.flow { outbound["flow"] = flow }
            if let pbk = upstream.realityPublicKey {
                var reality: [String: Any] = ["public-key": pbk]
                if let sid = upstream.realityShortID { reality["short-id"] = sid }
                outbound["reality-opts"] = reality
                outbound["tls"] = true
            }
            applyTransport(&outbound, upstream: upstream)
        case .trojan:
            guard let password = secret, !password.isEmpty else {
                throw RelayError("Для Trojan требуется пароль.")
            }
            outbound["password"] = password
            if let sni = upstream.sni { outbound["sni"] = sni }
            if let fp = upstream.clientFingerprint { outbound["client-fingerprint"] = fp }
            applyTransport(&outbound, upstream: upstream)
        case .shadowsocks:
            guard let cipher = upstream.cipher, let password = secret, !password.isEmpty else {
                throw RelayError("Для Shadowsocks требуются шифр и пароль.")
            }
            outbound["cipher"] = cipher
            outbound["password"] = password
        }

        let allowIPv6 = profile.egressIP?.contains(":") == true
        let dnsConfig: [String: Any] = InputRules.ip(upstream.server)
            ? ["enable": false]
            : [
                "enable": true,
                "ipv6": false,
                "proxy-server-nameserver": [
                    "https://1.1.1.1/dns-query",
                    "https://9.9.9.9/dns-query",
                ],
                "nameserver": [
                    "https://1.1.1.1/dns-query",
                ],
            ]

        let doc: [String: Any] = [
            "port": listenPort,
            "bind-address": "127.0.0.1",
            "allow-lan": false,
            "mode": "rule",
            "log-level": "silent",
            "ipv6": allowIPv6,
            "tun": ["enable": false],
            "dns": dnsConfig,
            "proxies": [outbound],
            "rules": ["MATCH,upstream"],
        ]
        return try JSONSerialization.data(withJSONObject: doc, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    private static func applyTransport(_ outbound: inout [String: Any], upstream: UpstreamConfig) {
        let net = UpstreamConfig.canonicalNetwork(upstream.network) ?? "tcp"
        switch net {
        case "ws":
            outbound["network"] = "ws"
            var ws: [String: Any] = ["path": upstream.wsPath ?? "/"]
            if let host = upstream.wsHost { ws["headers"] = ["Host": host] }
            outbound["ws-opts"] = ws
        case "httpupgrade":
            outbound["network"] = "ws"
            var ws: [String: Any] = [
                "path": upstream.wsPath ?? "/",
                "v2ray-http-upgrade": true
            ]
            if let host = upstream.wsHost { ws["headers"] = ["Host": host] }
            outbound["ws-opts"] = ws
        case "xhttp":
            outbound["network"] = "xhttp"
            var xhttp: [String: Any] = ["path": upstream.wsPath ?? "/"]
            if let host = upstream.wsHost { xhttp["host"] = host }
            if let mode = upstream.xhttpMode, !mode.isEmpty { xhttp["mode"] = mode }
            outbound["xhttp-opts"] = xhttp
        case "grpc":
            outbound["network"] = "grpc"
            let svc = upstream.grpcServiceName ?? upstream.wsPath ?? ""
            if !svc.isEmpty {
                outbound["grpc-opts"] = ["grpc-service-name": svc]
            }
        case "h2":
            outbound["network"] = "h2"
            var h2: [String: Any] = ["path": upstream.wsPath ?? "/"]
            if let host = upstream.wsHost { h2["host"] = [host] }
            outbound["h2-opts"] = h2
        default:
            outbound["network"] = "tcp"
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
