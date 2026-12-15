import Foundation

public enum ServerLocaleDetector {
    public static func detect(port: Int, timeout: Int = 6) -> ServerLocale? {
        if let data = fetch(port: port, timeout: timeout, url: "https://ipinfo.io/json"),
           let parsed = parseIPInfo(data) {
            return parsed
        }
        if let data = fetch(port: port, timeout: timeout, url: "https://ipwho.is/"),
           let parsed = parseIPWhois(data) {
            return parsed
        }
        return nil
    }

    public static func parseIPInfo(_ data: Data) -> ServerLocale? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return ServerLocale.from(countryCode: object["country"] as? String,
                                 timezone: object["timezone"] as? String)
    }

    public static func parseIPWhois(_ data: Data) -> ServerLocale? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        if let success = object["success"] as? Bool, !success { return nil }
        let tzObject = object["timezone"] as? [String: Any]
        return ServerLocale.from(countryCode: object["country_code"] as? String,
                                 timezone: tzObject?["id"] as? String)
    }

    private static func fetch(port: Int, timeout: Int, url: String) -> Data? {
        let r = Run.call("/usr/bin/curl", [
            "-q", "--silent", "--show-error", "--fail", "--proto", "=https",
            "--max-filesize", "16384",
            "--connect-timeout", String(min(3, timeout)), "--max-time", String(timeout),
            "--noproxy", "", "--proxy", "http://127.0.0.1:\(port)", url,
        ], timeout: Double(timeout + 2))
        guard r.ok, !r.output.isEmpty else { return nil }
        return Data(r.output.utf8)
    }
}
