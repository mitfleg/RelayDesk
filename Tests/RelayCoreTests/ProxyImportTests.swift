import XCTest
@testable import RelayCore

final class ProxyImportTests: XCTestCase {
    func testProviderFormatKeepsCredentialsLiteral() throws {
        let parsed = try UpstreamURIParser.parse(" 192.0.2.5:8000:alice:p@ss://%23#? \n")
        XCTAssertEqual(parsed.config.proto, .socks5)
        XCTAssertFalse(parsed.config.tls)
        XCTAssertEqual(parsed.config.server, "192.0.2.5")
        XCTAssertEqual(parsed.config.port, 8000)
        XCTAssertEqual(parsed.config.username, "alice")
        XCTAssertEqual(parsed.secret, "p@ss://%23#?")
        let profile = Profile(name: "Proxy", host: parsed.config.server, username: "proxy", upstream: parsed.config)
        let data = try MihomoUpstreamConfig.data(profile: profile, secret: parsed.secret, listenPort: 18889)
        let doc = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let outbound = try XCTUnwrap((doc["proxies"] as? [[String: Any]])?.first)
        XCTAssertEqual(outbound["type"] as? String, "socks5")
        XCTAssertEqual(outbound["username"] as? String, "alice")
        XCTAssertEqual(outbound["password"] as? String, parsed.secret)
        XCTAssertNil(outbound["tls"])
    }

    func testInvalidProviderInputDoesNotEchoCredentials() {
        for value in ["192.0.2.1:0:u:secret", "192.0.2.1:65536:u:secret", "192.0.2.1:+80:u:secret",
                      "192.0.2.1:80::secret", "192.0.2.1:80:u:", "192.0.2.1:80:secret", "192.0.2.1:80:u:secret\nnext",
                      "999.0.2.1:80:u:secret://x", "192.0.2.1:80:u:secret\tvalue", "2001:db8::1:80:u:secret"] {
            XCTAssertThrowsError(try UpstreamURIParser.parse(value)) { error in
                XCTAssertFalse(error.localizedDescription.contains("secret"))
            }
        }
    }

    func testMihomoInstancesUsePrivateCacheDirectories() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["probe", Paths.tunnelLabel, Paths.geminiTunnelLabel, Paths.bbTunnelLabel] {
            let home = root.appendingPathComponent(name, isDirectory: true)
            let file = root.appendingPathComponent(name + ".json")
            let arguments = try UpstreamRunner.mihomoArguments(configFile: file, home: home)
            XCTAssertEqual(arguments, ["-d", home.path, "-f", file.path])
            let attributes = try FileManager.default.attributesOfItem(atPath: home.path)
            XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o700)
        }
    }
}
