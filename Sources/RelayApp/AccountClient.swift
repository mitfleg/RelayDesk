import Foundation
import Security
import RelayCore

struct Pairing: Decodable {
    let ticket: String
    let code: String
    let secret: String
}

struct DeviceKey: Codable, Equatable {
    let ticket: String
    let secret: String
    var label: String { String(ticket.suffix(6)) }
}

struct AccountSnapshot: Decodable {
    let login: String
    let grants: [Subscription]
}

struct Subscription: Decodable, Identifiable {
    enum Status: String, Decodable { case ready, repair }
    let id: String
    let plan: String
    let code: String
    let until: Int64
    let status: Status
    let revision: String?
    let link: String?
    var expires: Date { Date(timeIntervalSince1970: Double(until) / 1000) }
    var title: String {
        let country = Locale(identifier: "ru").localizedString(forRegionCode: code.uppercased()) ?? code.uppercased()
        return (plan == "plus" ? "Plus" : "Private") + " · " + country
    }
}

enum DeviceError: Error { case revoked, unavailable, keychain, invalid }

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct AccountClient {
    // Both destinations are fixed at build time. Incoming links cannot select a server.
    static let publicSite = Bundle.main.object(forInfoDictionaryKey:"RelayDeskSiteBuild") as? Bool == true
    static let cabinet = URL(string: publicSite ? "https://mitfleg.com/relaydesk/account" : "http://127.0.0.1:4173/account")!
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForResource = 12
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()
    private let endpoint: URL
    init(cabinet: URL = Self.cabinet) {
        precondition((cabinet.host == "127.0.0.1" && cabinet.scheme == "http") ||
                     (Self.publicSite && cabinet == Self.cabinet))
        endpoint = cabinet.deletingLastPathComponent().appendingPathComponent("api/device")
    }

    private func post(_ action: String, key: DeviceKey? = nil, known: [String:String] = [:]) async throws -> Data? {
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("macOS", forHTTPHeaderField: "X-RelayDesk-Client")
        if let key { request.setValue("Bearer " + key.secret, forHTTPHeaderField: "Authorization") }
        request.httpBody = try JSONSerialization.data(withJSONObject: ["action": action, "known": known])
        let (data, response) = try await Self.session.data(for: request)
        guard let response = response as? HTTPURLResponse, response.url == endpoint,
              response.mimeType == "application/json", data.count < 1_048_576 else { throw DeviceError.unavailable }
        if response.statusCode == 401, (try? JSONDecoder().decode([String:String].self, from: data))?["error"] == "expired_device" {
            throw DeviceError.revoked
        }
        if response.statusCode == 202 && action == "sync" { return nil }
        guard response.statusCode == 200 else { throw DeviceError.unavailable }
        return data
    }
    func begin() async throws -> Pairing {
        guard let data = try await post("begin") else { throw DeviceError.invalid }
        let pair = try JSONDecoder().decode(Pairing.self, from: data)
        guard pair.code.count == 6, pair.code.allSatisfy(\.isNumber),
              pair.ticket.count == 32, pair.ticket.allSatisfy(\.isHexDigit),
              pair.secret.count == 64, pair.secret.allSatisfy(\.isHexDigit) else { throw DeviceError.invalid }
        return pair
    }
    func sync(_ key: DeviceKey, known: [String:String]) async throws -> AccountSnapshot? {
        guard let data = try await post("sync", key: key, known: known) else { return nil }
        let result = try JSONDecoder().decode(AccountSnapshot.self, from: data)
        guard !result.login.isEmpty, Set(result.grants.map(\.id)).count == result.grants.count,
              result.grants.allSatisfy({ g in
                  g.id.count == 16 && g.id.allSatisfy(\.isHexDigit) && ["plus","private"].contains(g.plan) &&
                  g.code.count == 2 && (g.status == .repair || (g.revision?.count == 64 &&
                    (g.link != nil || known[g.id] == g.revision)))
              }) else { throw DeviceError.invalid }
        return result
    }
    func disconnect(_ key: DeviceKey) async throws { _ = try await post("disconnect", key: key) }
}

enum DeviceKeychain {
    private static var query: [String:Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: AccountClient.publicSite ? "app.relaydesk.cabinet.site" : "app.relaydesk.cabinet.local",
         kSecAttrAccount as String: "macOS-device"]
    }
    static func read() throws -> DeviceKey? {
        var q = query
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw DeviceError.keychain }
        return try JSONDecoder().decode(DeviceKey.self, from: data)
    }
    static func save(_ key: DeviceKey) throws {
        var q = query
        q[kSecValueData as String] = try JSONEncoder().encode(key)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(q as CFDictionary, nil) == errSecSuccess else { throw DeviceError.keychain }
    }
    static func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw DeviceError.keychain }
    }
}
