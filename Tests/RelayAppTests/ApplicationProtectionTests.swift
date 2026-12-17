import XCTest
import RelayCore
@testable import RelayApp

final class ApplicationProtectionTests: XCTestCase {
    let now = ContinuousClock.now
    let ip = "203.0.113.1"

    private func proof(_ service: ProxyService, _ actual: String? = "203.0.113.1", online: Bool = true) -> RouteProof {
        let sample = Snapshot(agentRunning: true, listener: true, probe: Probe(proxyResponded: true, ip: actual,
                              milliseconds: 5), routes: Routes(), health: .connected)
        return RouteProof(service, snapshot: sample, expected: ip, online: online, since: now)
    }

    func testRestrictedSetCannotOverrideMismatchAndExpiredProof() throws {
        var rule = ProtectionRule(target: AppTarget(id: "example.editor", name: "Editor", team: nil),
                                  service: .antigravity, enabled: true)
        XCTAssertEqual(rule.evaluate(proof(.antigravity), at: now), .allowed)
        XCTAssertEqual(rule.evaluate(proof(.bb), at: now), .unavailable)
        XCTAssertEqual(rule.evaluate(proof(.antigravity), at: now.advanced(by: .seconds(28))), .unavailable)
        XCTAssertEqual(rule.evaluate(proof(.antigravity, online: false), at: now), .unavailable)
        rule.pins = try ProtectionRule.parsePins("2001:db8::1, 2001:db8:0::1\n203.0.113.99")
        XCTAssertEqual(rule.pins.count, 2)
        XCTAssertEqual(rule.evaluate(proof(.antigravity)), .unlisted)
        XCTAssertEqual(rule.evaluate(proof(.antigravity, "203.0.113.99")), .rejected)
        rule.pins = try ProtectionRule.parsePins("203.0.113.0/24")
        XCTAssertEqual(rule.evaluate(proof(.antigravity)), .allowed)
        rule.allowedCountries = try ProtectionRule.parseCountries("de, nl")
        XCTAssertEqual(rule.evaluate(proof(.antigravity)), .wrongCountry)
        let allowedCountryProof = RouteProof(.antigravity,
                                             snapshot: Snapshot(agentRunning: true, listener: true,
                                                                probe: Probe(proxyResponded: true, ip: "203.0.113.42", milliseconds: 5),
                                                                routes: Routes(), health: .connected),
                                             expected: "203.0.113.42", online: true, since: now, countryCode: "NL")
        XCTAssertEqual(rule.evaluate(allowedCountryProof), .allowed)
        XCTAssertThrowsError(try ProtectionRule.parsePins("0.0.0.0/0"))
        XCTAssertThrowsError(try ProtectionRule.parsePins("192.0.2.1:8080"))
    }

    func testCustomCLIRuleAndCommandRunnerOptions() throws {
        let cli = try AppTarget.customCLI(name: "Codex", binaryName: "codex", executablePath: nil, argumentSubstring: nil)
        XCTAssertTrue(cli.isCLI)
        XCTAssertEqual(cli.cliBinary, "codex")
        XCTAssertThrowsError(try AppTarget.customCLI(name: "Bad", binaryName: "launchd", executablePath: nil, argumentSubstring: nil))

        let parsed = try ProtectedCommandRunner.parseRunOptions(["--service", "antigravity", "--no-sandbox", "--quiet", "--", "codex", "-p", "hi"])
        XCTAssertEqual(parsed.service, .antigravity)
        XCTAssertFalse(parsed.sandboxed)
        XCTAssertTrue(parsed.quiet)
        XCTAssertEqual(parsed.command, ["codex", "-p", "hi"])
        XCTAssertThrowsError(try ProtectedCommandRunner.parseRunOptions(["--service", "unknown", "--", "ls"]))

        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("relaydesk-runner-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let isolatedPaths = Paths(home: tempRoot, root: tempRoot)
        let exitCode = ProtectedCommandRunner.run(["--", "true"], appExecutable: "/nonexistent/RelayDesk", paths: isolatedPaths)
        XCTAssertEqual(exitCode, ProtectedCommandRunner.exitUnavailable)
    }

    func testLocalExtensionServerRejectsDNSRebindingAndForeignOrigins() {
        let valid = "GET /v1/status HTTP/1.1\r\nHost: 127.0.0.1:\(LocalExtensionServer.port)\r\nOrigin: chrome-extension://abcdef\r\n\r\n"
        XCTAssertEqual(LocalExtensionServer.validateHTTPRequest(valid)?.method, "GET")

        let firefox = "GET /v1/status HTTP/1.1\r\nHost: 127.0.0.1:\(LocalExtensionServer.port)\r\nOrigin: moz-extension://1234\r\n\r\n"
        XCTAssertEqual(LocalExtensionServer.validateHTTPRequest(firefox)?.method, "GET")

        let rebindHost = "GET /v1/status HTTP/1.1\r\nHost: evil.example:47891\r\n\r\n"
        XCTAssertNil(LocalExtensionServer.validateHTTPRequest(rebindHost))

        let webOrigin = "GET /v1/status HTTP/1.1\r\nHost: 127.0.0.1:\(LocalExtensionServer.port)\r\nOrigin: https://evil.example\r\n\r\n"
        XCTAssertNil(LocalExtensionServer.validateHTTPRequest(webOrigin))

        let wrongPath = "GET /v1/secrets HTTP/1.1\r\nHost: 127.0.0.1:\(LocalExtensionServer.port)\r\n\r\n"
        XCTAssertNil(LocalExtensionServer.validateHTTPRequest(wrongPath))
    }

    @MainActor func testIsolationWorkspaceValidationAndCommandGeneration() throws {
        let home = FileManager.default.homeDirectoryForCurrentUser
        XCTAssertThrowsError(try IsolationManager.validateWorkspace(URL(fileURLWithPath: "/"), home: home))
        XCTAssertThrowsError(try IsolationManager.validateWorkspace(home, home: home))
        XCTAssertThrowsError(try IsolationManager.validateWorkspace(home.appendingPathComponent(".ssh"), home: home))
        XCTAssertThrowsError(try IsolationManager.validateWorkspace(home.appendingPathComponent("Library/Application Support"), home: home))

        let projectDir = FileManager.default.temporaryDirectory.appendingPathComponent("relaydesk-proj-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: projectDir) }
        let validated = try IsolationManager.validateWorkspace(projectDir, home: home)
        XCTAssertEqual(validated.path, projectDir.resolvingSymlinksInPath().standardizedFileURL.path)

        let manager = IsolationManager(demo: true)
        manager.selectedAgent = .codex
        manager.selectedRuntime = .appleContainer
        manager.selectWorkspace(projectDir)
        XCTAssertEqual(manager.workspaceURL?.path, validated.path)
        XCTAssertTrue(manager.networkEnabled)
        manager.networkEnabled = false
        XCTAssertFalse(manager.networkEnabled)
    }

    func testLauncherRequiresAnOwnedGatewayOnSelectedRoute() throws {
        let suite = "relaydesk.test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let rule = ProtectionRule(target: AppTarget(id: "test.client", name: "Client", team: nil),
                                  service: .bb, enabled: true)
        let executable = try XCTUnwrap(ProcessStamp.lookup(getpid())?.id.executable)
        func resolve() throws -> AppBinding? { try AppBinding.resolve(rule.id, executable: executable, defaults: defaults) }
        XCTAssertNil(try resolve())
        defaults.set(try JSONEncoder().encode([rule]), forKey: ProtectionRule.storageKey)
        XCTAssertThrowsError(try resolve())
        func publish(_ service: ProxyService) throws {
            let binding = AppBinding(service: service, endpoint: GuardEndpoint(port: 54321))
            defaults.set(try JSONEncoder().encode(binding), forKey: AppBinding.key(rule.id))
        }
        try publish(.antigravity)
        XCTAssertThrowsError(try resolve())
        try publish(.bb)
        XCTAssertEqual(try resolve()?.endpoint.port, 54321)
        XCTAssertThrowsError(try AppBinding.resolve(rule.id, executable: "/bin/false", defaults: defaults))
    }

    @MainActor func testRuleGatewayClosesOnWrongIPAndReopensWithoutTouchingOtherRules() async throws {
        guard ProcessInfo.processInfo.environment["RELAYDESK_RUN_LIVE_TRACE"] == "1" else {
            throw XCTSkip("Requires a running RelayDesk proxy.")
        }
        let suite = "relaydesk.test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        var plan: [PauseRequest] = []
        let manager = ApplicationProtection(demo: false, defaults: defaults, applyPause: { plan = $0 })
        defer {
            manager.stop()
            defaults.removePersistentDomain(forName: suite)
        }
        let target = AppTarget(id: "app.relaydesk.test." + UUID().uuidString, name: "Test", team: nil)
        var rule = ProtectionRule(target: target, service: .claude, enabled: true)
        manager.save(rule)
        manager.record(proof(.claude))
        manager.start()
        for _ in 0..<100 where manager.ports[target.id] == nil { try await Task.sleep(for: .milliseconds(20)) }
        let port = try XCTUnwrap(manager.ports[target.id])
        let endpoint = GuardEndpoint(port: port)
        func reachable() async -> Bool { await Task.detached { endpoint.verifyRoute() }.value }
        let up = await reachable()
        XCTAssertTrue(up)
        manager.invalidate([.bb])
        XCTAssertEqual(manager.states[target.id], .allowed)
        rule.pins = ["203.0.113.99"]
        manager.save(rule)
        let closed = await reachable()
        XCTAssertFalse(closed)
        XCTAssertEqual(plan.first?.hold, true)
        rule.pins = [ip]
        manager.save(rule)
        let restored = await reachable()
        XCTAssertTrue(restored)
        XCTAssertEqual(plan.first?.hold, false)
        XCTAssertEqual(manager.ports[target.id], port)
    }

    @MainActor func testMigrationRemovalAndSelectiveInvalidation() throws {
        let suite = "relaydesk.test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "pauseClaudeOnLoss")
        let manager = ApplicationProtection(demo: false, defaults: defaults)
        XCTAssertEqual(manager.rules.filter(\.enabled).count, 2)
        let custom = ProtectionRule(target: AppTarget(id: "example.app", name: "Example", team: nil),
                                    service: .bb, enabled: true)
        manager.save(custom)
        manager.record(proof(.claude))
        manager.record(proof(.bb))
        manager.invalidate([.claude])
        XCTAssertEqual(manager.states[custom.id], .allowed)
        XCTAssertEqual(manager.states[ClientRouting.desktop], .unavailable)
        manager.record(proof(.bb, "203.0.113.99"))
        XCTAssertEqual(manager.states[custom.id], .rejected)
        manager.remove(manager.rules[0])
        let restored = ApplicationProtection(demo: false, defaults: defaults)
        XCTAssertEqual(restored.rules, manager.rules)
        XCTAssertFalse(restored.rules.contains { $0.id == ClientRouting.desktop })
        manager.save(custom)
        XCTAssertEqual(manager.rules.filter { $0.id == custom.id }.count, 1)
        manager.invalidate()
        XCTAssertEqual(manager.states[custom.id], .unavailable)
    }

    @MainActor func testSelectedBundleAndPresetMatchInstalledAppsWhenPresent() throws {
        let presets = ProtectionRule.initial(legacyPause: false)
        XCTAssertFalse(presets.contains { $0.enabled })
        for name in ["Antigravity", "bb", "Claude"] {
            let url = URL(fileURLWithPath: "/Applications/\(name).app")
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let target = try AppTarget.selected(url)
            let preset = try XCTUnwrap(presets.first { $0.id == target.id })
            XCTAssertEqual(preset.target.team, target.team)
            XCTAssertTrue(preset.target.trusted(at: url))
        }
        XCTAssertThrowsError(try AppTarget.selected(URL(fileURLWithPath: "/bin/sleep")))
    }

    @MainActor func testHardenedCLIMatchingCustomCLIAndWorkspaceValidation() throws {
        // Hardened customCLI rejects system/RelayDesk binaries
        XCTAssertThrowsError(try AppTarget.customCLI(name: "Curl", binaryName: "curl", executablePath: nil, argumentSubstring: nil))
        XCTAssertThrowsError(try AppTarget.customCLI(name: "Mihomo", binaryName: "mihomo", executablePath: nil, argumentSubstring: nil))
        XCTAssertThrowsError(try AppTarget.customCLI(name: "SSH", binaryName: nil, executablePath: "/usr/bin/ssh", argumentSubstring: nil))

        // Node/Bun CLI matching by script basename or package path
        let codex = try XCTUnwrap(AppPresetCatalog.all.first { $0.id == "cli.codex" }?.target)
        let current = try XCTUnwrap(ProcessStamp.lookup(getpid()))
        XCTAssertFalse(codex.matches(current.id, path: "/opt/homebrew/bin/node")) // cmdline of xctest does not invoke codex
        XCTAssertTrue(codex.id == "cli.codex")

        // Workspace validation rejects hidden home folders, backup folder, and injection characters
        let home = FileManager.default.homeDirectoryForCurrentUser
        XCTAssertThrowsError(try IsolationManager.validateWorkspace(home.appendingPathComponent(".claude"), home: home))
        XCTAssertThrowsError(try IsolationManager.validateWorkspace(home.appendingPathComponent("RelayDesk Backup"), home: home))
        XCTAssertThrowsError(try IsolationManager.validateWorkspace(URL(fileURLWithPath: "/tmp/proj,bind=evil"), home: home))
        XCTAssertThrowsError(try IsolationManager.validateWorkspace(URL(fileURLWithPath: "/tmp/proj:ro"), home: home))
    }
}
