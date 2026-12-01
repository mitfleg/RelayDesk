import XCTest
import Foundation
@testable import RelayCore

final class LocalSSHTests: XCTestCase {
    // Starts a separate unprivileged loopback sshd. Never uses ~/.ssh or any saved VPS.
    func testRealSSHAcceptsOnlyTheConfirmedKey() throws {
        guard ProcessInfo.processInfo.environment["RELAYDESK_RUN_LOCAL_SSH_TEST"] == "1" else {
            throw XCTSkip("Run with RELAYDESK_RUN_LOCAL_SSH_TEST=1 to start an isolated loopback sshd.")
        }
        let fixture = FileManager.default.temporaryDirectory.appendingPathComponent("relaydesk-ssh-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: fixture) }
        let paths = Paths(home: fixture)
        func newKey(_ name: String) throws -> URL {
            let key = fixture.appendingPathComponent(name)
            let result = Run.call("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-f", key.path], timeout: 6)
            guard result.ok else { throw RelayError("Fixture key generation failed.") }
            return key
        }
        let server = try newKey("server"), intruder = try newKey("different"), client = try newKey("client")
        let port = try SSH.temporaryPort()
        let config = fixture.appendingPathComponent("sshd_config")
        let content = """
        ListenAddress 127.0.0.1
        Port \(port)
        HostKey "\(server.path)"
        PidFile "\(fixture.appendingPathComponent("sshd.pid").path)"
        AuthorizedKeysFile "\(client.path).pub"
        StrictModes yes
        UsePAM no
        PasswordAuthentication no
        PubkeyAuthentication yes
        KbdInteractiveAuthentication no
        AllowUsers \(NSUserName())
        """
        try Run.atomic(Data(content.utf8), at: config)
        let optionCheck = Run.call("/usr/sbin/sshd", ["-t", "-f", config.path])
        XCTAssertTrue(optionCheck.ok, optionCheck.output)
        guard optionCheck.ok else { return }
        let service = Process()
        service.executableURL = URL(fileURLWithPath: "/usr/sbin/sshd")
        service.arguments = ["-D", "-e", "-f", config.path]
        let log = Pipe()
        service.standardOutput = FileHandle.nullDevice; service.standardError = log
        try service.run()
        defer {
            if service.isRunning { service.terminate() }
            service.waitUntilExit()
            // Prints only the isolated fixture's errors in case of failure.
            let errorText = String(decoding: log.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            if errorText.contains("fatal:") { print(errorText) }
        }
        var p = Profile(name: "Local test", host: "127.0.0.1", username: NSUserName(), sshPort: port)
        let key = try XCTUnwrap((0..<5).lazy.compactMap { _ -> HostKey? in
            Thread.sleep(forTimeInterval: 0.15)
            return try? HostKey.scan(p)
        }.first)
        let fingerprint = Run.call("/usr/bin/ssh-keygen", ["-lf", server.path + ".pub"])
        XCTAssertTrue(fingerprint.output.contains(key.fingerprint))
        p.hostPin = key.blob
        let ssh = SSH(paths: paths)
        let auth = Authentication.key(client.path)
        let valid = try ssh.command(p, auth: auth, script: "printf 'LOCAL-OK\\n'")
        XCTAssertTrue(valid.ok, valid.output)
        XCTAssertTrue(valid.output.contains("LOCAL-OK"))

        let decoded = try String(contentsOfFile: intruder.path + ".pub", encoding: .utf8)
        p.hostPin = String(decoded.split(separator: " ")[1])
        let rejected = try ssh.command(p, auth: auth, script: "printf 'SHOULD-NOT-RUN\\n'")
        XCTAssertFalse(rejected.ok)
        XCTAssertTrue(rejected.output.contains("Host key verification failed"), rejected.output)
        XCTAssertFalse(rejected.output.contains("SHOULD-NOT-RUN"))
    }
}
