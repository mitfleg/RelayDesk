import Foundation
import CryptoKit
import JavaScriptCore
import XCTest
@testable import RelayCore

final class ClientRoutingTests: XCTestCase {
    func testProfilePinsThisInstallationAndLeavesControlSitesOutOfRelay() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = Paths(root: root)
        let key = try ClientRouting.identity(in: paths)
        XCTAssertEqual(try ClientRouting.identity(in: paths), key)
        let profile = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: ClientRouting.profile(publicKey: key), format: nil) as? [String: Any])
        XCTAssertEqual(profile["PayloadIdentifier"] as? String, ClientRouting.identifier)
        XCTAssertNil(profile["DurationUntilRemoval"])
        let contents = try XCTUnwrap(profile["PayloadContent"] as? [[String: Any]])
        func payload(_ type: String) throws -> [String: Any] {
            try XCTUnwrap(contents.first { $0["PayloadType"] as? String == type })
        }
        let relay = try payload("com.apple.relay.managed")
        let domains = ["claude.ai", "claude.com", "anthropic.com", "claudeusercontent.com",
                       "claude.app", "claudemcpcontent.com", "clau.de"]
        XCTAssertEqual(Set(try XCTUnwrap(relay["MatchDomains"] as? [String])), Set(domains))
        XCTAssertEqual(relay["AllowDNSFailover"] as? Bool, false)
        let hops = try XCTUnwrap(relay["Relays"] as? [[String: Any]])
        XCTAssertEqual(hops.first?["RawPublicKeys"] as? [Data], [key])
        XCTAssertEqual(try payload(ClientRouting.desktop)["egressProxyUrl"] as? String, ClientRouting.desktopURL)
        XCTAssertEqual(try payload(ClientRouting.chrome)["WebRtcIPHandling"] as? String, "disable_non_proxied_udp")
        let pac = try XCTUnwrap(try payload(ClientRouting.chrome)["ProxySettings"] as? NSDictionary)
        XCTAssertTrue(pac.isEqual(to: ClientRouting.chromeSettings))
        XCTAssertEqual(pac["ProxyPacMandatory"] as? Bool, true)
        let url = try XCTUnwrap(pac["ProxyPacUrl"] as? String)
        let script = try XCTUnwrap(Data(base64Encoded: String(url.split(separator: ",").last ?? "")))
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("function dnsDomainIs(host, suffix) { return host.endsWith(suffix); }")
        context.evaluateScript(String(decoding: script, as: UTF8.self))
        let findProxy = try XCTUnwrap(context.objectForKeyedSubscript("FindProxyForURL"))
        for host in domains + ["assets-proxy.anthropic.com", "cdn.claude.app", "CDN.ClaudeMCPContent.com.", "test.clau.de"] {
            let result = findProxy.call(withArguments: ["https://\(host)/", host])?.toString()
            XCTAssertEqual(result, "PROXY 127.0.0.1:18891", host)
        }
        for host in ["example.com", "notclaude.app", "claudemcpcontent.com.example.com", "notclau.de"] {
            let result = findProxy.call(withArguments: ["https://\(host)/", host])?.toString()
            XCTAssertEqual(result, "DIRECT", host)
        }
        XCTAssertEqual(try payload(ClientRouting.appDomain)[ClientRouting.marker] as? String, ClientRouting.fingerprint(key))
        XCTAssertThrowsError(try ClientRouting.profile(publicKey: Data()))
    }

    func testRouterPinsDesktopAndProtectsBrowserChallenge() throws {
        let data = try MihomoRouting.configuration(gatewayPort: 54321)
        let config = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(config["ipv6"] as? Bool, false)
        let listeners = try XCTUnwrap(config["listeners"] as? [[String: Any]])
        XCTAssertEqual(listeners.first?["proxy"] as? String, "relaydesk")
        XCTAssertEqual(listeners.first?["listen"] as? String, "127.0.0.1")
        let rules = try XCTUnwrap(config["rules"] as? [String])
        XCTAssertEqual(rules.first, "DOMAIN-SUFFIX,relaydesk-check.claude.ai,route-check")
        XCTAssertEqual(Array(rules.dropFirst().dropLast()), ClientRouting.domains.map { "DOMAIN-SUFFIX,\($0),relaydesk" })
        XCTAssertEqual(rules.last, "MATCH,DIRECT")
        for port in [MihomoRouting.port, ClientRouting.desktopPort, ClientRouting.relayPort, ClientRouting.checkPort] {
            XCTAssertThrowsError(try MihomoRouting.configuration(gatewayPort: port))
        }
    }

    func testLocalCodeSharesProfileWithRoutesAndCanBeRemovedByUpdatingIt() throws {
        let shell = URL(fileURLWithPath: "/Applications/RelayDesk.app/Contents/Resources/claude-code-shell")
        let key = P256.Signing.PrivateKey().publicKey.derRepresentation
        func read(_ data: Data) throws -> [String: Any] {
            try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        }
        func idsAndUUIDs(_ profile: [String: Any]) throws -> [String: String] {
            let payloads = try XCTUnwrap(profile["PayloadContent"] as? [[String: Any]])
            return try Dictionary(uniqueKeysWithValues: ([profile] + payloads).map { payload in
                (try XCTUnwrap(payload["PayloadIdentifier"] as? String), try XCTUnwrap(payload["PayloadUUID"] as? String))
            })
        }

        let protection = try ClientRouting.profile(publicKey: key)
        let combined = try ClientRouting.profile(publicKey: key, shellExecutable: shell, replacing: protection)
        let profile = try read(combined)
        XCTAssertEqual(profile["PayloadIdentifier"] as? String, ClientRouting.identifier)
        XCTAssertEqual(profile["PayloadScope"] as? String, "User")
        XCTAssertEqual(profile["PayloadRemovalDisallowed"] as? Bool, false)
        let payloads = try XCTUnwrap(profile["PayloadContent"] as? [[String: Any]])
        XCTAssertEqual(payloads.compactMap { $0["PayloadType"] as? String },
                       ["com.apple.relay.managed", ClientRouting.chrome, ClientRouting.desktop, ClientRouting.appDomain, ClientRouting.claudeCode])
        let code = try XCTUnwrap(payloads.last)
        XCTAssertEqual(code["parentSettingsBehavior"] as? String, "merge")
        XCTAssertEqual(code["sandbox"] as? [String: Bool], ["enabled": false])
        XCTAssertEqual(code["env"] as? [String: String], ["CLAUDE_CODE_SHELL_PREFIX": shell.path])

        let protectionIDs = try idsAndUUIDs(read(protection))
        let combinedIDs = try idsAndUUIDs(profile)
        XCTAssertEqual(combinedIDs.filter { protectionIDs[$0.key] != nil }, protectionIDs)
        let reverted = try read(ClientRouting.profile(publicKey: key, replacing: combined))
        XCTAssertEqual(try idsAndUUIDs(reverted), protectionIDs)
        let restoredPayloads = try XCTUnwrap(reverted["PayloadContent"] as? [[String: Any]])
        XCTAssertFalse(restoredPayloads.contains { $0["PayloadType"] as? String == ClientRouting.claudeCode })
    }

    func testShellPrefixSwitchesOnlyDesktopCommandsToDomainRouting() {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let shell = root.appendingPathComponent("scripts/claude-code-shell").path
        let command = "printf '%s\\n' \"$HTTPS_PROXY\" \"$http_proxy\""
        for proxy in [ClientRouting.desktopURL, "http://127.0.0.1:43210"] {
            let result = Run.call("/usr/bin/env", ["-i", "HTTPS_PROXY=\(proxy)", "http_proxy=\(proxy)", "/bin/sh", shell, command])
            let expected = proxy == ClientRouting.desktopURL ? MihomoRouting.proxy : proxy
            XCTAssertTrue(result.ok)
            XCTAssertEqual(result.output, "\(expected)\n\(expected)\n")
        }
    }
}
