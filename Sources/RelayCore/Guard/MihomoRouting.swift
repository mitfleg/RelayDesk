import Foundation

public enum MihomoRouting {
    public static let port: UInt16 = 18891
    public static let proxy = "http://127.0.0.1:\(port)"

    public static func executable(in bundle: Bundle) -> URL {
        bundle.bundleURL.appendingPathComponent("Contents/Helpers/mihomo")
    }

    public static func configuration(gatewayPort: UInt16, listenPort: UInt16 = port,
                                     domains: [String] = ClientRouting.domains) throws -> Data {
        guard gatewayPort > 0, listenPort > 0, Set([gatewayPort, listenPort, ClientRouting.desktopPort, ClientRouting.relayPort, ClientRouting.checkPort]).count == 5 else {
            throw RelayError("Порты маршрутизатора и шлюза Claude должны различаться.")
        }
        let resolvedDomains = domains.isEmpty ? ClientRouting.domains : domains
        let config: [String: Any] = [
            "port": listenPort,
            "bind-address": "127.0.0.1",
            "allow-lan": false,
            "mode": "rule",
            "log-level": "silent",
            "ipv6": false,
            "tun": ["enable": false],
            "dns": ["enable": false],
            "proxies": [["name": "relaydesk", "type": "http", "server": "127.0.0.1", "port": gatewayPort],
                        ["name": "route-check", "type": "http", "server": "127.0.0.1", "port": ClientRouting.checkPort]],
            "listeners": [["name": "desktop", "type": "http", "listen": "127.0.0.1",
                           "port": ClientRouting.desktopPort, "proxy": "relaydesk"]],
            "rules": ["DOMAIN-SUFFIX,relaydesk-check.claude.ai,route-check"]
                + resolvedDomains.map { "DOMAIN-SUFFIX,\($0),relaydesk" }
                + ["MATCH,DIRECT"],
        ]
        return try JSONSerialization.data(withJSONObject: config, options: [.sortedKeys, .withoutEscapingSlashes])
    }
}
