import Foundation
import XCTest
@testable import RelayCore

final class DebianVPSTests: XCTestCase {
    func testInstallAndRepeatOnDisposableDebian() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let rawPort = environment["RELAYDESK_DEBIAN_PORT"],
              let port = Int(rawPort), let key = environment["RELAYDESK_DEBIAN_KEY"] else {
            throw XCTSkip("Run Tests/Fixtures/DebianVPS/check.zsh with Docker available.")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("relaydesk-debian-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }

        let paths = Paths(home: directory)
        let provisioner = Provisioner(paths)
        let auth = Authentication.key(key)
        let ssh = SSH(paths: paths)
        var server = Profile(name: "Debian fixture", host: "127.0.0.1", username: "root", sshPort: port)
        server.hostPin = try HostKey.scan(server).blob
        let initial = try provisioner.inspect(server, auth: auth, sudo: nil) { _ in }
        XCTAssertFalse(initial.existing)

        let (profile, probe) = try provisioner.provision(server, auth: auth, sudo: nil,
            inspection: initial, replaceExisting: false) { stage in print("Debian fixture: \(stage.rawValue)") }
        XCTAssertNotNil(probe.ip)
        XCTAssertEqual(profile.egressIP, probe.ip)

        func state() throws -> [String] {
            let result = try ssh.command(server, auth: auth, script: """
                set -eu
                stat -c '%i' /etc/tinyproxy/tinyproxy.conf
                cat /run/relaydesk-test-tinyproxy.pid
                grep -Fc ' RelayDesk' "$HOME/.ssh/authorized_keys"
                """)
            XCTAssertTrue(result.ok, result.output)
            return result.output.split(whereSeparator: \.isNewline).map(String.init)
        }

        let installed = try state()
        XCTAssertEqual(installed.count, 3)
        XCTAssertEqual(installed.last, "1")

        let current = try provisioner.inspect(server, auth: auth, sudo: nil) { _ in }
        XCTAssertTrue(current.existing)
        XCTAssertFalse(current.unmanaged)
        let (repeated, secondProbe) = try provisioner.provision(server, auth: auth, sudo: nil,
            inspection: current, replaceExisting: false) { _ in }
        XCTAssertEqual(repeated, profile)
        XCTAssertEqual(secondProbe.ip, probe.ip)
        XCTAssertEqual(try state(), installed, "Repeat must not replace config, restart Tinyproxy or duplicate the key.")
        let forced = try ssh.command(profile, auth: .key(try XCTUnwrap(profile.identityFile)), script: "printf 'unexpected-shell'")
        XCTAssertFalse(forced.ok)
        XCTAssertFalse(forced.output.contains("unexpected-shell"))
    }

    func testSwitchAndRollbackWithRealLaunchd() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let primaryPort = environment["RELAYDESK_DEBIAN_PORT"].flatMap(Int.init),
              let secondaryPort = environment["RELAYDESK_DEBIAN_ALT_PORT"].flatMap(Int.init),
              let key = environment["RELAYDESK_DEBIAN_KEY"] else {
            throw XCTSkip("Run Tests/Fixtures/DebianVPS/check.zsh with Docker available.")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("relaydesk-switch-" + UUID().uuidString)
        let livePort = try SSH.temporaryPort()
        let agent = FixtureLaunchd(label: "app.relaydesk.test.\(UUID().uuidString.lowercased())",
                                  file: directory.appendingPathComponent("test-launchd.plist"))
        defer {
            try? agent.stop("")
            try? FileManager.default.removeItem(at: directory)
        }
        let paths = Paths(home: directory)
        let provisioner = Provisioner(paths)
        let auth = Authentication.key(key)

        func configure(_ name: String, port: Int) throws -> Profile {
            var p = Profile(name: name, host: "127.0.0.1", username: "root", sshPort: port)
            p.hostPin = try HostKey.scan(p).blob
            let inspection = try provisioner.inspect(p, auth: auth, sudo: nil) { _ in }
            return try provisioner.provision(p, auth: auth, sudo: nil,
                                            inspection: inspection, replaceExisting: false) { _ in }.0
        }

        let primary = try configure("Primary fixture", port: primaryPort)
        let secondary = try configure("Secondary fixture", port: secondaryPort)
        XCTAssertNotEqual(primary.hostPin, secondary.hostPin)
        let store = ProfileStore(paths)
        let preflight: @Sendable (Profile) throws -> String = {
            try XCTUnwrap(provisioner.test($0).ip)
        }
        let confirm: @Sendable (Profile) throws -> Void = { p in
            for _ in 0..<12 {
                let probe = Probe.measure(port: livePort, timeout: 3, expectedIP: p.egressIP)
                if Launchd().running(agent.label), (try? probe.require(p.egressIP)) != nil { return }
                Thread.sleep(forTimeInterval: 0.4)
            }
            throw RelayError("The fixture LaunchAgent did not expose a verified proxy.")
        }
        let controller = TunnelController(store: store, driver: agent, localPort: livePort,
                                          preflight: preflight, confirm: confirm)
        let initial = Profiles(servers: [primary, secondary], backupID: secondary.id)
        var first = initial; first.activeID = primary.id
        try controller.change(from: initial, to: first)

        let ssh = SSH(paths: paths)
        let stopPrimary = try ssh.command(primary, auth: auth, script: "systemctl stop tinyproxy.service")
        XCTAssertTrue(stopPrimary.ok, stopPrimary.output)
        let failure = Probe.measure(port: livePort, timeout: 3)
        XCTAssertFalse(failure.proxyResponded)
        let snapshot = Snapshot(agentRunning: true, listener: true, probe: failure, routes: Routes(), health: .degraded)
        var failover = FailoverPolicy()
        XCTAssertNil(failover.candidate(in: first, after: snapshot, at: 0, networkAvailable: true))
        let reserve = try XCTUnwrap(failover.candidate(in: first, after: snapshot,
                                                       at: FailoverPolicy.outageSeconds, networkAvailable: true))
        var second = first; second.activeID = reserve.id
        try controller.change(from: first, to: second)
        XCTAssertEqual(try store.load(), second)
        let secondaryPlist = try Data(contentsOf: paths.plist(false))
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: secondaryPlist, format: nil) as? [String: Any])
        let arguments = try XCTUnwrap(plist["ProgramArguments"] as? [String])
        let sshPortOption = try XCTUnwrap(arguments.firstIndex(of: "-p"))
        XCTAssertEqual(arguments[sshPortOption + 1], String(secondaryPort))

        try controller.reconnect(second)
        try confirm(secondary)

        let startPrimary = try ssh.command(primary, auth: auth, script: "systemctl start tinyproxy.service")
        XCTAssertTrue(startPrimary.ok, startPrimary.output)
        let forcedFailure = TunnelController(store: store, driver: agent, localPort: livePort,
                                             preflight: preflight, confirm: { p in
            try confirm(p)
            if p.id == primary.id { throw RelayError("Simulated failure after cutover") }
        })
        XCTAssertThrowsError(try forcedFailure.change(from: second, to: first)) {
            XCTAssertTrue($0.localizedDescription.contains("восстановлено и проверено"))
        }
        XCTAssertEqual(try store.load(), second)
        XCTAssertEqual(try Data(contentsOf: paths.plist(false)), secondaryPlist)
        try confirm(secondary)
    }
}

private struct FixtureLaunchd: AgentDriver {
    let label: String
    let file: URL
    private let driver = Launchd()
    func loaded(_ ignored: String) -> Bool { driver.loaded(label) }
    func stop(_ ignored: String) throws { try driver.stop(label) }
    func boot(_ ignored: String, file source: URL) throws {
        let raw = try Data(contentsOf: source)
        var plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: raw, format: nil) as? [String: Any])
        plist["Label"] = label
        try Run.atomic(PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0), at: file)
        try driver.boot(label, file: file)
    }
    func restart(_ ignored: String, file source: URL) throws {
        if driver.loaded(label) { try driver.restart(label, file: file) }
        else { try boot(ignored, file: source) }
    }
}
