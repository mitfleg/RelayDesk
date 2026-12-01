import Foundation
import Security

public enum Askpass {
    private static let service = "app.relaydesk.mac.bootstrap"
    private static let variable = "RELAYDESK_ASKPASS_SESSION"

    private static func query(_ id: String? = nil) -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        if let id { q[kSecAttrAccount as String] = id }
        return q
    }
    static func withPassword<T>(_ password: String, _ operation: ([String: String]) throws -> T) throws -> T {
        guard InputRules.secret(password), let helper = Bundle.main.executablePath else {
            throw RelayError("Введите корректный пароль SSH.")
        }
        let id = UUID().uuidString
        var item = query(id)
        item[kSecValueData as String] = Data(password.utf8)
        item[kSecAttrLabel as String] = "Временный пароль SSH для RelayDesk"
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw RelayError("Не удалось сохранить временный пароль в Связке ключей (\(status)).") }
        defer { SecItemDelete(query(id) as CFDictionary) }
        return try operation([variable: id, "SSH_ASKPASS": helper, "SSH_ASKPASS_REQUIRE": "force", "DISPLAY": ":0"])
    }
    public static func cleanup() { SecItemDelete(query() as CFDictionary) }
    public static func handleInvocation() -> Int32? {
        guard let id = ProcessInfo.processInfo.environment[variable] else { return nil }
        guard UUID(uuidString: id) != nil, CommandLine.arguments.count == 2,
              CommandLine.arguments[1].trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("'s password:") else { return 1 }
        var q = query(id); q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess, var data = result as? Data else { return 1 }
        data.append(10); FileHandle.standardOutput.write(data)
        return 0
    }
}
