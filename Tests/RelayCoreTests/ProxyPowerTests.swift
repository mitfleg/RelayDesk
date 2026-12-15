import Foundation
import XCTest
@testable import RelayCore

final class ProxyPowerTests: XCTestCase {
    func testSuspendsAndRestoresAllServiceTunnelsTogether() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let paths = Paths(home: directory)
        try Run.atomic(Data(), at: paths.plist(false))
        try Run.atomic(Data(), at: paths.geminiPlist)
        try Run.atomic(Data(), at: paths.bbPlist)
        let driver = TestPowerDriver()
        driver.loadedJobs = [Paths.tunnelLabel, Paths.geminiTunnelLabel, Paths.bbTunnelLabel]
        let server = Profile(name: "All", host: "203.0.113.1", username: "root", services: Set(ProxyService.allCases))
        let profiles = Profiles(activeID: server.id, servers: [server], geminiID: server.id, bbID: server.id)
        let power = ProxyPower(paths: paths, driver: driver)
        try power.suspend(profiles)
        XCTAssertTrue(driver.loadedJobs.isEmpty)
        XCTAssertEqual(driver.disabledJobs, [Paths.tunnelLabel, Paths.geminiTunnelLabel, Paths.bbTunnelLabel])
        try power.resume(profiles)
        XCTAssertEqual(driver.loadedJobs, [Paths.tunnelLabel, Paths.geminiTunnelLabel, Paths.bbTunnelLabel])
        XCTAssertTrue(driver.disabledJobs.isEmpty)
    }

    func testRemembersSuspensionAndRestoresImportedServices() throws {
        let driver = TestPowerDriver()
        try withServices(driver: driver) { paths, profiles in
            let power = ProxyPower(paths: paths, driver: driver)
            try power.suspend(profiles)
            XCTAssertTrue(power.isSuspended)
            XCTAssertEqual(driver.loadedJobs, ["unrelated"])
            XCTAssertEqual(driver.disabledJobs, [Paths.legacyTunnelLabel, Paths.legacyPACLabel])

            let reopened = ProxyPower(paths: paths, driver: driver)
            try reopened.enforceSuspension()
            try reopened.resume(profiles)
            XCTAssertFalse(reopened.isSuspended)
            XCTAssertEqual(driver.loadedJobs, [Paths.legacyTunnelLabel, Paths.legacyPACLabel, "unrelated"])
            XCTAssertTrue(driver.disabledJobs.isEmpty)
        }
    }

    func testFailedStopRestoresPreviouslyRunningServices() throws {
        let driver = TestPowerDriver()
        try withServices(driver: driver) { paths, profiles in
            let power = ProxyPower(paths: paths, driver: driver)
            driver.failToStop = Paths.legacyPACLabel
            XCTAssertThrowsError(try power.suspend(profiles))
            XCTAssertFalse(power.isSuspended)
            XCTAssertEqual(driver.loadedJobs, [Paths.legacyTunnelLabel, Paths.legacyPACLabel, "unrelated"])
            XCTAssertTrue(driver.disabledJobs.isEmpty)
        }
    }

    func testPreviouslyDisabledPACStaysDisabled() throws {
        let driver = TestPowerDriver()
        try withServices(driver: driver) { paths, profiles in
            driver.loadedJobs.remove(Paths.legacyPACLabel)
            driver.disabledJobs.insert(Paths.legacyPACLabel)
            let power = ProxyPower(paths: paths, driver: driver)
            try power.suspend(profiles)
            try power.resume(profiles)
            XCTAssertEqual(driver.loadedJobs, [Paths.legacyTunnelLabel, "unrelated"])
            XCTAssertEqual(driver.disabledJobs, [Paths.legacyPACLabel])
        }
    }

    func testSuspensionWithRealLaunchd() throws {
        guard ProcessInfo.processInfo.environment["RELAYDESK_RUN_POWER_TEST"] == "1" else {
            throw XCTSkip("Run with RELAYDESK_RUN_POWER_TEST=1 to use an isolated LaunchAgent.")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("relaydesk-power-" + UUID().uuidString)
        let paths = Paths(home: directory)
        let label = "app.relaydesk.test.power." + UUID().uuidString.lowercased()
        let driver = ScopedPowerDriver(label: label)
        defer {
            try? driver.stop(Paths.tunnelLabel)
            try? driver.setEnabled(true, label: Paths.tunnelLabel)
            try? FileManager.default.removeItem(at: directory)
        }
        let plist: [String: Any] = ["Label": label, "ProgramArguments": ["/bin/sleep", "300"],
                                    "RunAtLoad": true, "KeepAlive": true]
        let file = paths.plist(false)
        try Run.atomic(PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0), at: file)
        try driver.boot(Paths.tunnelLabel, file: file)
        XCTAssertFalse(driver.loaded(Paths.geminiTunnelLabel))
        XCTAssertFalse(driver.loaded(Paths.bbTunnelLabel))
        let profile = Profile(name: "Test", host: "203.0.113.1", username: "root")
        let profiles = Profiles(activeID: profile.id, servers: [profile])

        try ProxyPower(paths: paths, driver: driver).suspend(profiles)
        XCTAssertFalse(driver.loaded(Paths.tunnelLabel))
        XCTAssertTrue(try driver.disabledLabels().contains(Paths.tunnelLabel))

        let reopened = ProxyPower(paths: paths, driver: driver)
        XCTAssertTrue(reopened.isSuspended)
        try reopened.enforceSuspension()
        XCTAssertFalse(driver.loaded(Paths.tunnelLabel))
        try reopened.resume(profiles)
        XCTAssertTrue(driver.loaded(Paths.tunnelLabel))
        XCTAssertFalse(try driver.disabledLabels().contains(Paths.tunnelLabel))
        XCTAssertFalse(reopened.isSuspended)
    }

    private func withServices(driver: TestPowerDriver, work: (Paths, Profiles) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = Paths(home: dir)
        for label in [Paths.legacyTunnelLabel, Paths.legacyPACLabel] {
            let url = dir.appendingPathComponent("Library/LaunchAgents/\(label).plist")
            try Run.atomic(Data(), at: url)
            driver.loadedJobs.insert(label)
        }
        driver.loadedJobs.insert("unrelated")
        let profile = Profile(name: "Test", host: "203.0.113.1", username: "root")
        try work(paths, Profiles(activeID: profile.id, servers: [profile], legacyTunnel: true))
    }
}

private struct ScopedPowerDriver: PowerAgentDriver {
    let label: String
    private let driver = Launchd()

    func disabledLabels() throws -> Set<String> {
        try driver.disabledLabels().contains(label) ? [Paths.tunnelLabel] : []
    }
    func setEnabled(_ enabled: Bool, label ignored: String) throws { try driver.setEnabled(enabled, label: label) }
    func loaded(_ requested: String) -> Bool { requested == Paths.tunnelLabel && driver.loaded(label) }
    func boot(_ ignored: String, file: URL) throws { try driver.boot(label, file: file) }
    func stop(_ ignored: String) throws { try driver.stop(label) }
    func restart(_ ignored: String, file: URL) throws { try driver.restart(label, file: file) }
}

private final class TestPowerDriver: PowerAgentDriver, @unchecked Sendable {
    var loadedJobs = Set<String>()
    var disabledJobs = Set<String>()
    var failToStop: String?

    func disabledLabels() throws -> Set<String> { disabledJobs }
    func setEnabled(_ enabled: Bool, label: String) throws {
        if enabled { disabledJobs.remove(label) }
        else { disabledJobs.insert(label) }
    }
    func loaded(_ label: String) -> Bool { loadedJobs.contains(label) }
    func boot(_ label: String, file: URL) throws {
        guard !disabledJobs.contains(label) else { throw RelayError("Service is disabled") }
        loadedJobs.insert(label)
    }
    func stop(_ label: String) throws {
        if failToStop == label { throw RelayError("Could not stop service") }
        loadedJobs.remove(label)
    }
    func restart(_ label: String, file: URL) throws {
        try stop(label)
        try boot(label, file: file)
    }
}
