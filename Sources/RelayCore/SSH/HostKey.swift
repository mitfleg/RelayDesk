import Foundation
import CryptoKit

public struct HostKey: Equatable, Sendable {
    public let blob: String
    public var fingerprint: String {
        let bytes = Data(base64Encoded: blob) ?? Data()
        return "SHA256:" + Data(SHA256.hash(data: bytes)).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }
    static let alias = "relaydesk-target"
    var record: String { "\(Self.alias) ssh-ed25519 \(blob)\n" }
    public init(blob: String) throws {
        guard Self.validBlob(blob) else { throw RelayError("Сервер вернул некорректный ключ Ed25519.") }
        self.blob = blob
    }
    static func validBlob(_ blob: String) -> Bool {
        guard let d = Data(base64Encoded: blob), d.count == 51, d.base64EncodedString() == blob else { return false }
        return d.prefix(19) == Data([0, 0, 0, 11] + Array("ssh-ed25519".utf8) + [0, 0, 0, 32])
    }
    public static func scan(_ profile: Profile) throws -> HostKey {
        guard profile.valid else { throw RelayError("Проверьте параметры SSH-подключения.") }
        let result = Run.call("/usr/bin/ssh-keyscan", ["-T", "6", "-p", String(profile.sshPort), "-t", "ed25519", profile.host], timeout: 10)
        let keys = Set(result.output.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            let f = line.split(whereSeparator: \.isWhitespace)
            guard f.count == 3, f[1] == "ssh-ed25519", !f[0].hasPrefix("#") else { return nil }
            return String(f[2])
        })
        guard keys.count == 1, let key = keys.first else {
            throw RelayError(keys.isEmpty ? "Сервер не прислал ключ SSH. Проверьте адрес, порт, сеть и поддержку Ed25519." :
                                 "По этому адресу получены разные ключи SSH. Укажите адрес одного VPS.")
        }
        return try HostKey(blob: key)
    }
    static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    func install(in paths: Paths) throws -> URL {
        let file = paths.pins.appendingPathComponent(Self.digest(blob))
        let expected = Data(record.utf8)
        if (try? Data(contentsOf: file)) != expected { try Run.atomic(expected, at: file) }
        return file
    }
}
