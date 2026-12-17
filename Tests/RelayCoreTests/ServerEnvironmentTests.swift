import Foundation
import XCTest
@testable import RelayCore

final class ServerEnvironmentTests: XCTestCase {
    func testGeoIPParsingAndCountryDefaults() {
        let ipinfo = Data(#"{"ip":"203.0.113.10","country":"DE","timezone":"Europe/Berlin"}"#.utf8)
        let parsedInfo = ServerLocaleDetector.parseIPInfo(ipinfo)
        XCTAssertEqual(parsedInfo?.countryCode, "DE")
        XCTAssertEqual(parsedInfo?.timezone, "Europe/Berlin")
        XCTAssertEqual(parsedInfo?.language, "de-DE")
        XCTAssertEqual(parsedInfo?.posixLocale, "de_DE.UTF-8")
        XCTAssertEqual(parsedInfo?.appleLocale, "de_DE")

        let ipwhois = Data(#"{"success":true,"country_code":"US","timezone":{"id":"America/New_York"}}"#.utf8)
        let parsedWhois = ServerLocaleDetector.parseIPWhois(ipwhois)
        XCTAssertEqual(parsedWhois?.countryCode, "US")
        XCTAssertEqual(parsedWhois?.timezone, "America/New_York")
        XCTAssertEqual(parsedWhois?.language, "en-US")
        XCTAssertEqual(parsedWhois?.posixLocale, "en_US.UTF-8")

        let failedWhois = Data(#"{"success":false,"country_code":"US"}"#.utf8)
        XCTAssertNil(ServerLocaleDetector.parseIPWhois(failedWhois))
    }

    func testInputValidationRejectsInjections() {
        XCTAssertTrue(InputRules.timezone("America/New_York"))
        XCTAssertFalse(InputRules.timezone("../etc/passwd"))
        XCTAssertFalse(InputRules.timezone("Europe/Berlin\nrm -rf"))
        XCTAssertTrue(InputRules.languageTag("en-US"))
        XCTAssertFalse(InputRules.languageTag("en US;id"))
        XCTAssertTrue(InputRules.posixLocale("de_DE.UTF-8"))
        XCTAssertFalse(InputRules.posixLocale("de_DE.UTF-8\0"))
        XCTAssertTrue(InputRules.userAgent(PrivacySettings.defaultUserAgent))
        XCTAssertFalse(InputRules.userAgent("Bad\nAgent"))
    }

    func testLegacyProfilesJSONDecodesWithDefaultPrivacyAndNilLocale() throws {
        let legacyJSON = Data("""
        {
          "activeID": "s1",
          "servers": [
            {
              "id": "s1",
              "name": "Legacy",
              "host": "203.0.113.5",
              "username": "root",
              "sshPort": 22,
              "services": ["claude"]
            }
          ]
        }
        """.utf8)
        let decoded = try JSONDecoder().decode(Profiles.self, from: legacyJSON)
        XCTAssertTrue(decoded.valid)
        XCTAssertNil(decoded.active?.locale)
        XCTAssertEqual(decoded.privacy, PrivacySettings())
    }

    func testClientLaunchConfigBuildsEnvAndElectronArgsPerService() {
        let claudeServer = Profile(id: "c1", name: "NYC", host: "203.0.113.1", username: "root",
                                   services: [.claude],
                                   locale: ServerLocale.from(countryCode: "US", timezone: "America/New_York"))
        let agyServer = Profile(id: "a1", name: "FRA", host: "203.0.113.2", username: "root",
                                services: [.antigravity],
                                locale: ServerLocale.from(countryCode: "DE", timezone: "Europe/Berlin"))
        let profiles = Profiles(activeID: claudeServer.id, servers: [claudeServer, agyServer], geminiID: agyServer.id)

        let claudeEnv = ClientLaunchConfig.environment(for: .claude, proxyURL: Ports.proxy,
                                                       profiles: profiles, includeLocalhostBypass: false)
        XCTAssertEqual(claudeEnv["HTTPS_PROXY"], Ports.proxy)
        XCTAssertEqual(claudeEnv["NO_PROXY"], "")
        XCTAssertEqual(claudeEnv["NODE_USE_ENV_PROXY"], "1")
        XCTAssertEqual(claudeEnv["TZ"], "America/New_York")
        XCTAssertEqual(claudeEnv["LANG"], "en_US.UTF-8")
        XCTAssertEqual(claudeEnv["LC_ALL"], "en_US.UTF-8")
        XCTAssertEqual(claudeEnv["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"], "1")
        XCTAssertEqual(claudeEnv["DISABLE_TELEMETRY"], "1")
        XCTAssertEqual(claudeEnv["DISABLE_ERROR_REPORTING"], "1")

        let agyEnv = ClientLaunchConfig.environment(for: .antigravity, proxyURL: Ports.geminiProxy,
                                                    profiles: profiles, includeLocalhostBypass: true)
        XCTAssertEqual(agyEnv["TZ"], "Europe/Berlin")
        XCTAssertEqual(agyEnv["LANG"], "de_DE.UTF-8")
        XCTAssertEqual(agyEnv["NO_PROXY"], "localhost,127.0.0.1,::1")
        XCTAssertNil(agyEnv["DISABLE_TELEMETRY"])

        let agyArgs = ClientLaunchConfig.electronArguments(for: .antigravity, proxyURL: Ports.geminiProxy, profiles: profiles)
        XCTAssertTrue(agyArgs.contains("--proxy-server=\(Ports.geminiProxy)"))
        XCTAssertTrue(agyArgs.contains("--disable-quic"))
        XCTAssertTrue(agyArgs.contains("--force-webrtc-ip-handling-policy=disable_non_proxied_udp"))
        XCTAssertTrue(agyArgs.contains("--lang=de-DE"))
        XCTAssertTrue(agyArgs.contains("-AppleLanguages"))
        XCTAssertTrue(agyArgs.contains("(de-DE)"))
        XCTAssertTrue(agyArgs.contains("-AppleLocale"))
        XCTAssertTrue(agyArgs.contains("de_DE"))
        XCTAssertTrue(agyArgs.contains("--user-agent=\(PrivacySettings.defaultUserAgent)"))
    }

    func testConfigureCodeSyncsAndClearsManagedEnvironmentKeys() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("relaydesk-env-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = Paths(home: dir, root: dir.appendingPathComponent("RelayDesk"))
        try FileManager.default.createDirectory(at: paths.claudeConfig.deletingLastPathComponent(), withIntermediateDirectories: true)
        let server = Profile(id: "s1", name: "London", host: "203.0.113.8", username: "root",
                             services: [.claude],
                             locale: ServerLocale.from(countryCode: "GB", timezone: "Europe/London"))
        var profiles = Profiles(activeID: server.id, servers: [server])
        try ProfileStore(paths).save(profiles)
        try Data(#"{"env":{"CUSTOM_VAR":"keep-me"}}"#.utf8).write(to: paths.claudeConfig)

        try Routing.configureCode(paths)
        var doc = try JSONSerialization.jsonObject(with: Data(contentsOf: paths.claudeConfig)) as? [String: Any]
        var env = doc?["env"] as? [String: String]
        XCTAssertEqual(env?["CUSTOM_VAR"], "keep-me")
        XCTAssertEqual(env?["TZ"], "Europe/London")
        XCTAssertEqual(env?["LANG"], "en_GB.UTF-8")
        XCTAssertEqual(env?["DISABLE_TELEMETRY"], "1")

        profiles.privacy.syncServerLocale = false
        profiles.privacy.disableClaudeTelemetry = false
        try ProfileStore(paths).save(profiles)
        try Routing.configureCode(paths)
        doc = try JSONSerialization.jsonObject(with: Data(contentsOf: paths.claudeConfig)) as? [String: Any]
        env = doc?["env"] as? [String: String]
        XCTAssertEqual(env?["CUSTOM_VAR"], "keep-me")
        XCTAssertEqual(env?["HTTPS_PROXY"], Ports.proxy)
        XCTAssertNil(env?["TZ"])
        XCTAssertNil(env?["DISABLE_TELEMETRY"])
    }
}
