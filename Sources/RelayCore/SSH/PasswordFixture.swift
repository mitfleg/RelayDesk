#if DEBUG
import Foundation

public enum PasswordFixture {
    public static func check(port: Int, pin: String, password: String) throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("relaydesk-auth-test-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let p = Profile(name: "Fixture", host: "127.0.0.1", username: "relay-fixture", sshPort: port, hostPin: pin)
        let r = try SSH(paths: Paths(home: home)).command(p, auth: .password(password), script: "printf 'RD:FIXTURE\\n'")
        try SSH.checked(r, "Пароль SSH")
        guard r.output.contains("RD:FIXTURE") else { throw RelayError("Тестовый сервер не подтвердил вход по паролю.") }
    }
}
#endif
