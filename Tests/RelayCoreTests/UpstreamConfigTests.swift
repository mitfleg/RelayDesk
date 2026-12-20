import XCTest
@testable import RelayCore

final class UpstreamConfigTests: XCTestCase {
    func testVLESSCertificatePinSurvivesPersistenceAndReachesMihomo() throws {
        let address = "vless://11111111-1111-1111-1111-111111111111@203.0.113.10:8443"
        let pin = String(repeating: "a1", count: 32)
        let alternate = Array(repeating: "A1", count: 32).joined(separator: "%3A")
        for value in [pin, alternate] {
            let parsed = try UpstreamURIParser.parse(address + "?security=tls&type=tcp&fp=chrome&pcs=" + value)
            let saved = try JSONEncoder().encode(parsed.config)
            let restored = try JSONDecoder().decode(UpstreamConfig.self, from: saved)
            XCTAssertEqual(restored.certificateSHA256, pin)
            let profile = Profile(name: "Pinned", host: restored.server, username: "proxy",
                                  sshPort: restored.port, upstream: restored)
            let data = try MihomoUpstreamConfig.data(profile: profile, secret: parsed.secret, listenPort: 18889)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let proxy = try XCTUnwrap((object["proxies"] as? [[String: Any]])?.first)
            XCTAssertEqual(proxy["fingerprint"] as? String, pin)
            XCTAssertEqual(proxy["client-fingerprint"] as? String, "chrome")
            XCTAssertEqual(proxy["tls"] as? Bool, true)
            XCTAssertNil(proxy["skip-cert-verify"])
            XCTAssertNil(proxy["reality-opts"])
        }
    }

    func testInvalidOrConflictingCertificatePinsAreRejected() throws {
        let link = "vless://11111111-1111-1111-1111-111111111111@203.0.113.10:8443?"
        let pin = String(repeating: "ab", count: 32)
        for q in ["security=tls&pcs=", "security=tls&pcs", "security=tls&pcs=xx",
                  "security=tls&pcs=" + pin + "%0A", "security=tls&pcs=" + pin + "&PCS=" + pin,
                  "security=reality&pcs=" + pin, "security=tls&pbk=abc&pcs=" + pin,
                  "security=none&pcs=" + pin] {
            XCTAssertThrowsError(try UpstreamURIParser.parse(link + q))
        }
    }

    func testExternalDiscoveryUsesTheSameLocalPortForCloudflare() throws {
        var hosts: [String] = []
        let ip = Probe.monitor(port: 23456, expectedIP: nil, allowIPv4Discovery: true) { port, _, url, trace in
            XCTAssertEqual(port, 23456)
            hosts.append(url)
            if !trace { return Probe(proxyResponded: true, ip: nil, milliseconds: nil) }
            return Probe.parse(.init(status: 0, output: "ip=192.0.2.9\nRD:200:200", timedOut: false), millis: 11, trace: true)
        }
        XCTAssertEqual(hosts, [Ports.egressURL, "https://www.cloudflare.com/cdn-cgi/trace"])
        try ip.require("192.0.2.9")
        let mismatch = Probe.monitor(port: 23456, expectedIP: "192.0.2.10", allowIPv4Discovery: true) { _, _, _, trace in
            XCTAssertFalse(trace)
            return ip
        }
        XCTAssertThrowsError(try mismatch.require("192.0.2.10"))
        let ipv6 = Probe.monitor(port: 23456, expectedIP: "2001:db8::1", allowIPv4Discovery: true) { _, _, url, trace in
            XCTAssertEqual(url, Ports.egress6URL)
            XCTAssertFalse(trace)
            return Probe(proxyResponded: true, ip: nil, milliseconds: nil)
        }
        XCTAssertNil(ipv6.ip)
    }

    func testDirectVLESSIsAnExplicitPerProfileChoice() throws {
        let uri = "vless://00000000-0000-4000-8000-000000000003@relay.example.org:10443?type=tcp&security=reality&flow=xtls-rprx-vision&sni=edge.example.org&fp=firefox&pbk=example&sid=1234&interface-name=en0"
        let parsed = try UpstreamURIParser.parse(uri)
        func rendered(_ upstream: UpstreamConfig, port: Int) throws -> [String: Any] {
            let profile = Profile(name: "NL", host: upstream.server, username: "proxy", sshPort: upstream.port, upstream: upstream)
            let data = try MihomoUpstreamConfig.data(profile: profile, secret: parsed.secret, listenPort: port)
            let doc = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertNil(doc["interface-name"])
            XCTAssertEqual(doc["rules"] as? [String], ["MATCH,upstream"])
            XCTAssertEqual(doc["allow-lan"] as? Bool, false)
            return try XCTUnwrap((doc["proxies"] as? [[String: Any]])?.first)
        }
        let system = try rendered(parsed.config, port: 19000)
        XCTAssertNil(system["interface-name"], "An imported link must not select a network interface")
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(parsed.config)) as? [String: Any])
        func fromDisk(_ name: String) throws -> UpstreamConfig {
            fields["directInterface"] = name
            return try JSONDecoder().decode(UpstreamConfig.self, from: JSONSerialization.data(withJSONObject: fields))
        }
        let direct = try fromDisk("en0")
        for port in [19000, 18889, 18890, 18893] {
            let result = try rendered(direct, port: port)
            XCTAssertEqual(result["interface-name"] as? String, "en0")
            XCTAssertEqual(result["port"] as? Int, 10443)
            XCTAssertEqual(result["servername"] as? String, "edge.example.org")
            XCTAssertEqual(result["flow"] as? String, "xtls-rprx-vision")
        }
        for name in ["utun0", "lo0", "", "en", "en0\n", "en-1", "en0,en1"] {
            XCTAssertFalse(try fromDisk(name).valid)
        }
    }

    func testPastedMarkdownVLESSIsRecognized() throws {
        let value = try UpstreamURIParser.parse("vless\\://00000000-0000-4000-8000-000000000003@relay.example.org:10443?type=tcp#NL")
        XCTAssertEqual(value.config.port, 10443)
        XCTAssertEqual(value.suggestedName, "NL")
    }

    func testParsesVLESSRealityAndGeneratesMihomoJSON() throws {
        let uri = "vless://11111111-1111-1111-1111-111111111111@203.0.113.10:443?security=reality&encryption=none&pbk=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA&sid=abcd&sni=example.com&fp=chrome&flow=xtls-rprx-vision&type=tcp#Amsterdam%20VLESS"
        let parsed = try UpstreamURIParser.parse(uri)
        XCTAssertEqual(parsed.config.proto, .vless)
        XCTAssertEqual(parsed.config.server, "203.0.113.10")
        XCTAssertEqual(parsed.config.port, 443)
        XCTAssertEqual(parsed.secret, "11111111-1111-1111-1111-111111111111")
        XCTAssertEqual(parsed.config.sni, "example.com")
        XCTAssertEqual(parsed.config.realityPublicKey, "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA")
        XCTAssertEqual(parsed.config.realityShortID, "abcd")
        XCTAssertEqual(parsed.config.flow, "xtls-rprx-vision")
        XCTAssertEqual(parsed.suggestedName, "Amsterdam VLESS")

        let profile = Profile(name: "Test", host: parsed.config.server, username: "proxy",
                              sshPort: parsed.config.port, upstream: parsed.config)
        XCTAssertTrue(profile.valid)
        let data = try MihomoUpstreamConfig.data(profile: profile, secret: parsed.secret, listenPort: 18889)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("\\/"),
                       "Mihomo YAML parser rejects JSON escaped slashes (\\/)")
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(obj["port"] as? Int, 18889)
        let proxies = try XCTUnwrap(obj["proxies"] as? [[String: Any]])
        XCTAssertEqual(proxies.first?["type"] as? String, "vless")
        XCTAssertEqual(proxies.first?["uuid"] as? String, "11111111-1111-1111-1111-111111111111")
    }

    func testParsesSocks5TrojanAndShadowsocksAndStoresSecretWith0600() throws {
        let socks = try UpstreamURIParser.parse("socks5://alice:s3cr3t@198.51.100.5:1080#My%20Socks")
        XCTAssertEqual(socks.config.proto, .socks5)
        XCTAssertEqual(socks.config.username, "alice")
        XCTAssertEqual(socks.secret, "s3cr3t")
        XCTAssertEqual(socks.suggestedName, "My Socks")

        let trojan = try UpstreamURIParser.parse("trojan://trpass@proxy.example.com:8443?sni=cdn.example.com")
        XCTAssertEqual(trojan.config.proto, .trojan)
        XCTAssertEqual(trojan.secret, "trpass")
        XCTAssertEqual(trojan.config.sni, "cdn.example.com")

        let encodedUserInfo = Data("aes-256-gcm:sspass".utf8).base64EncodedString()
        let ss = try UpstreamURIParser.parse("ss://\(encodedUserInfo)@192.0.2.50:8388#SS")
        XCTAssertEqual(ss.config.proto, .shadowsocks)
        XCTAssertEqual(ss.config.cipher, "aes-256-gcm")
        XCTAssertEqual(ss.secret, "sspass")

        XCTAssertThrowsError(try UpstreamURIParser.parse("ftp://example.com"))
        XCTAssertThrowsError(try UpstreamURIParser.parse("vless://uuid@example.com\n:443"))

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("relaydesk-secret-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let paths = Paths(home: tmp, root: tmp)
        try UpstreamSecretStore.save("top-secret", for: "prof-1", paths: paths)
        XCTAssertEqual(UpstreamSecretStore.load(for: "prof-1", paths: paths), "top-secret")
        let attrs = try FileManager.default.attributesOfItem(atPath: UpstreamSecretStore.url(for: "prof-1", paths: paths).path)
        XCTAssertEqual(attrs[.posixPermissions] as? Int, 0o600)
        UpstreamSecretStore.remove(for: "prof-1", paths: paths)
        XCTAssertNil(UpstreamSecretStore.load(for: "prof-1", paths: paths))
    }

    func testAIDomainSetAndLegacyProfileDecoding() throws {
        let domains = AIDomainSet.allDomains(groups: [.openai, .perplexity], custom: ["mistral.ai", "Claude.ai"])
        XCTAssertTrue(domains.contains("claude.ai"))
        XCTAssertTrue(domains.contains("chatgpt.com"))
        XCTAssertTrue(domains.contains("perplexity.ai"))
        XCTAssertTrue(domains.contains("mistral.ai"))
        XCTAssertEqual(domains.filter { $0 == "claude.ai" }.count, 1)

        XCTAssertEqual(try AIDomainSet.parseCustomDomains("poe.com, MISTRAL.ai"), ["poe.com", "mistral.ai"])
        XCTAssertThrowsError(try AIDomainSet.parseCustomDomains("192.168.1.1"))
        XCTAssertThrowsError(try AIDomainSet.parseCustomDomains("https://chatgpt.com"))

        let legacyJSON = """
        {
          "id": "p1",
          "name": "Legacy",
          "host": "203.0.113.1",
          "username": "root",
          "sshPort": 22
        }
        """
        let decoded = try JSONDecoder().decode(Profile.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(decoded.upstream)
        XCTAssertFalse(decoded.isExternalProxy)
    }

    func testParsesDuplicateQueryKeysShadowsocksPluginAndMihomoDoHDNS() throws {
        let vless = try UpstreamURIParser.parse(
            "vless://11111111-1111-1111-1111-111111111111@proxy.example.com:443?sni=first.example&sni=cdn.example.com&security=tls#Test"
        )
        XCTAssertEqual(vless.config.sni, "cdn.example.com")

        let domainProfile = Profile(name: "Domain Proxy", host: "proxy.example.com", username: "proxy",
                                    sshPort: 443, egressIP: "203.0.113.20", upstream: vless.config)
        let domainConfig = try MihomoUpstreamConfig.data(profile: domainProfile, secret: vless.secret, listenPort: 18889)
        let domainJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: domainConfig) as? [String: Any])
        XCTAssertEqual(domainJSON["ipv6"] as? Bool, false)
        let dns = try XCTUnwrap(domainJSON["dns"] as? [String: Any])
        XCTAssertEqual(dns["enable"] as? Bool, true)
        XCTAssertEqual(dns["ipv6"] as? Bool, false)

        let ipv6Profile = Profile(name: "IPv6 Proxy", host: "203.0.113.10", username: "proxy",
                                  sshPort: 443, egressIP: "2001:db8::1",
                                  upstream: UpstreamConfig(proto: .socks5, server: "203.0.113.10", port: 1080))
        let ipv6Config = try MihomoUpstreamConfig.data(profile: ipv6Profile, secret: nil, listenPort: 18889)
        let ipv6JSON = try XCTUnwrap(JSONSerialization.jsonObject(with: ipv6Config) as? [String: Any])
        XCTAssertEqual(ipv6JSON["ipv6"] as? Bool, true)
        let ipDNS = try XCTUnwrap(ipv6JSON["dns"] as? [String: Any])
        XCTAssertEqual(ipDNS["enable"] as? Bool, false)

        let creds = Data("chacha20-ietf-poly1305:p@ss:100%".utf8).base64EncodedString()
        let ss = try UpstreamURIParser.parse("ss://\(creds)@192.0.2.50:8388/?plugin=obfs-local#SS%20Plugin")
        XCTAssertEqual(ss.config.proto, .shadowsocks)
        XCTAssertEqual(ss.config.cipher, "chacha20-ietf-poly1305")
        XCTAssertEqual(ss.secret, "p@ss:100%")
        XCTAssertEqual(ss.suggestedName, "SS Plugin")
    }

    func testParsesVLESSXHTTPStreamOneRealityAndModernTransports() throws {
        let uri = "vless://00000000-0000-4000-8000-000000000001@relay.example.org:443?encryption=none&type=xhttp&path=%2Fv1%2Fhealth&mode=stream-one&security=reality&sni=edge.example.org&fp=firefox&pbk=AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8&sid=0123456789abcdef#Test"
        let parsed = try UpstreamURIParser.parse(uri)
        XCTAssertTrue(parsed.config.valid)
        XCTAssertEqual(parsed.config.proto, .vless)
        XCTAssertEqual(parsed.config.server, "relay.example.org")
        XCTAssertEqual(parsed.config.port, 443)
        XCTAssertEqual(parsed.secret, "00000000-0000-4000-8000-000000000001")
        XCTAssertEqual(parsed.config.network, "xhttp")
        XCTAssertEqual(parsed.config.wsPath, "/v1/health")
        XCTAssertEqual(parsed.config.xhttpMode, "stream-one")
        XCTAssertEqual(parsed.config.sni, "edge.example.org")
        XCTAssertEqual(parsed.config.clientFingerprint, "firefox")
        XCTAssertEqual(parsed.config.realityPublicKey, "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8")
        XCTAssertEqual(parsed.config.realityShortID, "0123456789abcdef")
        XCTAssertEqual(parsed.suggestedName, "Test")

        let profile = Profile(name: "Test", host: parsed.config.server, username: "proxy",
                              sshPort: parsed.config.port, upstream: parsed.config)
        let data = try MihomoUpstreamConfig.data(profile: profile, secret: parsed.secret, listenPort: 18889)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("\\/"),
                       "Mihomo YAML parser rejects JSON escaped slashes (\\/)")
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let proxy = try XCTUnwrap((obj["proxies"] as? [[String: Any]])?.first)
        XCTAssertEqual(proxy["network"] as? String, "xhttp")
        XCTAssertEqual(proxy["servername"] as? String, "edge.example.org")
        XCTAssertEqual(proxy["client-fingerprint"] as? String, "firefox")
        let xhttpOpts = try XCTUnwrap(proxy["xhttp-opts"] as? [String: Any])
        XCTAssertEqual(xhttpOpts["path"] as? String, "/v1/health")
        XCTAssertEqual(xhttpOpts["mode"] as? String, "stream-one")

        // Verify splithttp, raw, httpupgrade, and grpc aliases/transports
        let split = try UpstreamURIParser.parse("vless://00000000-0000-4000-8000-000000000001@example.com:443?type=splithttp&path=%2Fapi&host=cdn.example.com&security=tls")
        XCTAssertEqual(split.config.network, "xhttp")
        XCTAssertEqual(split.config.wsHost, "cdn.example.com")

        let rawTCP = try UpstreamURIParser.parse("vless://00000000-0000-4000-8000-000000000001@example.com:443?type=raw&security=tls")
        XCTAssertEqual(rawTCP.config.network, "tcp")

        let upgrade = try UpstreamURIParser.parse("vless://00000000-0000-4000-8000-000000000001@example.com:443?type=httpupgrade&path=%2Fup&security=tls")
        let upProfile = Profile(name: "Up", host: "example.com", username: "proxy", sshPort: 443, upstream: upgrade.config)
        let upJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: MihomoUpstreamConfig.data(profile: upProfile, secret: upgrade.secret, listenPort: 18889)) as? [String: Any])
        let upProxy = try XCTUnwrap((upJSON["proxies"] as? [[String: Any]])?.first)
        XCTAssertEqual(upProxy["network"] as? String, "ws")
        XCTAssertEqual((upProxy["ws-opts"] as? [String: Any])?["v2ray-http-upgrade"] as? Bool, true)

        let grpc = try UpstreamURIParser.parse("vless://00000000-0000-4000-8000-000000000001@example.com:443?type=grpc&serviceName=gun-svc&security=tls")
        XCTAssertEqual(grpc.config.network, "grpc")
        XCTAssertEqual(grpc.config.grpcServiceName, "gun-svc")
    }
}
