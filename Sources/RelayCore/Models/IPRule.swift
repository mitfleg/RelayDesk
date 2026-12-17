import Foundation
import Darwin

public struct IPRule: Codable, Equatable, Hashable, Sendable {
    public enum Family: String, Codable, Equatable, Hashable, Sendable {
        case ipv4, ipv6
    }

    public let family: Family
    public let network: String
    public let prefixLength: Int
    public let canonical: String

    private let v4Network: UInt32
    private let v6High: UInt64
    private let v6Low: UInt64

    private enum CodingKeys: String, CodingKey {
        case family, network, prefixLength, canonical
    }

    public init(family: Family, network: String, prefixLength: Int, canonical: String) {
        self.family = family
        self.network = network
        self.prefixLength = prefixLength
        self.canonical = canonical
        let (v4, hi, lo) = Self.precomputeBinary(family: family, network: network, prefixLength: prefixLength)
        self.v4Network = v4
        self.v6High = hi
        self.v6Low = lo
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let family = try c.decode(Family.self, forKey: .family)
        let network = try c.decode(String.self, forKey: .network)
        let prefixLength = try c.decode(Int.self, forKey: .prefixLength)
        let canonical = try c.decode(String.self, forKey: .canonical)
        self.init(family: family, network: network, prefixLength: prefixLength, canonical: canonical)
    }

    private static func precomputeBinary(family: Family, network: String, prefixLength: Int) -> (UInt32, UInt64, UInt64) {
        switch family {
        case .ipv4:
            var addr = in_addr()
            guard network.withCString({ inet_pton(AF_INET, $0, &addr) }) == 1 else { return (0, 0, 0) }
            let masked = maskIPv4(UInt32(bigEndian: addr.s_addr), prefix: prefixLength)
            return (masked, 0, 0)
        case .ipv6:
            var addr = in6_addr()
            guard network.withCString({ inet_pton(AF_INET6, $0, &addr) }) == 1 else { return (0, 0, 0) }
            let masked = maskIPv6(addr, prefix: prefixLength)
            let (hi, lo) = splitIPv6(masked)
            return (0, hi, lo)
        }
    }

    public static func parse(_ rawToken: String) throws -> IPRule {
        let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, !token.contains("\0") else {
            throw RelayError("Укажите корректный IPv4, IPv6 или CIDR-подсеть.")
        }

        if let slash = token.firstIndex(of: "/") {
            let addrPart = String(token[..<slash])
            let prefixPart = String(token[token.index(after: slash)...])
            guard !addrPart.isEmpty, !prefixPart.isEmpty, !prefixPart.contains("/"),
                  let prefix = Int(prefixPart) else {
                throw RelayError("Некорректный формат CIDR: \(token). Пример: 203.0.113.0/24")
            }
            return try buildRule(address: addrPart, prefix: prefix, isCIDR: true)
        }

        guard InputRules.ip(token) else {
            throw RelayError("Проверьте список IPv4, IPv6 и CIDR. Укажите адреса без портов.")
        }
        return try buildRule(address: token, prefix: nil, isCIDR: false)
    }

    private static func buildRule(address: String, prefix: Int?, isCIDR: Bool) throws -> IPRule {
        var v4 = in_addr()
        if address.withCString({ inet_pton(AF_INET, $0, &v4) }) == 1 {
            return try buildIPv4Rule(hostOrderAddress: UInt32(bigEndian: v4.s_addr), prefix: prefix, isCIDR: isCIDR)
        }

        var v6 = in6_addr()
        if address.withCString({ inet_pton(AF_INET6, $0, &v6) }) == 1 {
            if let mappedV4 = extractIPv4Mapped(v6) {
                if let prefix {
                    guard prefix >= 96 else {
                        throw RelayError("IPv4-совместимый префикс ::ffff:... должен быть от /96 до /128.")
                    }
                    return try buildIPv4Rule(hostOrderAddress: mappedV4, prefix: prefix - 96, isCIDR: isCIDR)
                }
                return try buildIPv4Rule(hostOrderAddress: mappedV4, prefix: nil, isCIDR: false)
            }
            let len = prefix ?? 128
            guard (1...128).contains(len) else {
                throw RelayError("Префикс IPv6 CIDR должен быть от /1 до /128 (::/0 запрещён).")
            }
            var masked = maskIPv6(v6, prefix: len)
            var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            guard inet_ntop(AF_INET6, &masked, &buf, socklen_t(INET6_ADDRSTRLEN)) != nil else {
                throw RelayError("Не удалось обработать IPv6 адрес.")
            }
            let net = String(cString: buf)
            let canonical = isCIDR && len < 128 ? "\(net)/\(len)" : net
            return IPRule(family: .ipv6, network: net, prefixLength: len, canonical: canonical)
        }

        throw RelayError("Проверьте список IPv4, IPv6 и CIDR. Укажите адреса без портов.")
    }

    private static func buildIPv4Rule(hostOrderAddress: UInt32, prefix: Int?, isCIDR: Bool) throws -> IPRule {
        let len = prefix ?? 32
        guard (1...32).contains(len) else {
            throw RelayError("Префикс IPv4 CIDR должен быть от /1 до /32 (0.0.0.0/0 запрещён).")
        }
        let masked = maskIPv4(hostOrderAddress, prefix: len)
        var out = in_addr(s_addr: masked.bigEndian)
        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &out, &buf, socklen_t(INET_ADDRSTRLEN)) != nil else {
            throw RelayError("Не удалось обработать IPv4 адрес.")
        }
        let net = String(cString: buf)
        let canonical = isCIDR && len < 32 ? "\(net)/\(len)" : net
        return IPRule(family: .ipv4, network: net, prefixLength: len, canonical: canonical)
    }

    public func contains(_ ip: String) -> Bool {
        switch family {
        case .ipv4:
            var candidateV4 = in_addr()
            if ip.withCString({ inet_pton(AF_INET, $0, &candidateV4) }) == 1 {
                let lhs = Self.maskIPv4(UInt32(bigEndian: candidateV4.s_addr), prefix: prefixLength)
                return lhs == v4Network
            }
            var candidateV6 = in6_addr()
            if ip.withCString({ inet_pton(AF_INET6, $0, &candidateV6) }) == 1,
               let mappedV4 = Self.extractIPv4Mapped(candidateV6) {
                let lhs = Self.maskIPv4(mappedV4, prefix: prefixLength)
                return lhs == v4Network
            }
            return false
        case .ipv6:
            var candidate = in6_addr()
            guard ip.withCString({ inet_pton(AF_INET6, $0, &candidate) }) == 1,
                  Self.extractIPv4Mapped(candidate) == nil else {
                return false
            }
            let masked = Self.maskIPv6(candidate, prefix: prefixLength)
            let (hi, lo) = Self.splitIPv6(masked)
            return hi == v6High && lo == v6Low
        }
    }

    public static func parseCountries(_ text: String) throws -> [String] {
        var result: [String] = []
        for raw in text.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == ";" }) {
            let code = String(raw).trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard InputRules.countryCode(code) else {
                throw RelayError("Некорректный код страны «\(raw)». Используйте 2 латинские буквы ISO, например DE, NL.")
            }
            if !result.contains(code) { result.append(code) }
        }
        return result
    }

    private static func extractIPv4Mapped(_ value: in6_addr) -> UInt32? {
        withUnsafeBytes(of: value) { bytes in
            guard bytes.count == 16 else { return nil }
            for i in 0..<10 where bytes[i] != 0 { return nil }
            guard bytes[10] == 0xFF, bytes[11] == 0xFF else { return nil }
            return (UInt32(bytes[12]) << 24)
                | (UInt32(bytes[13]) << 16)
                | (UInt32(bytes[14]) << 8)
                | UInt32(bytes[15])
        }
    }

    private static func splitIPv6(_ value: in6_addr) -> (UInt64, UInt64) {
        withUnsafeBytes(of: value) { bytes in
            var hi: UInt64 = 0
            var lo: UInt64 = 0
            for i in 0..<8 { hi = (hi << 8) | UInt64(bytes[i]) }
            for i in 8..<16 { lo = (lo << 8) | UInt64(bytes[i]) }
            return (hi, lo)
        }
    }

    private static func maskIPv4(_ value: UInt32, prefix: Int) -> UInt32 {
        guard prefix > 0 else { return 0 }
        let mask: UInt32 = prefix >= 32 ? UInt32.max : (UInt32.max << (32 - prefix))
        return value & mask
    }

    private static func maskIPv6(_ value: in6_addr, prefix: Int) -> in6_addr {
        var bytes = withUnsafeBytes(of: value) { Array($0) }
        var remaining = prefix
        for i in 0..<16 {
            if remaining >= 8 {
                remaining -= 8
            } else if remaining > 0 {
                let mask = UInt8(0xFF << (8 - remaining))
                bytes[i] &= mask
                remaining = 0
            } else {
                bytes[i] = 0
            }
        }
        var out = in6_addr()
        _ = withUnsafeMutableBytes(of: &out) { bytes.copyBytes(to: $0) }
        return out
    }
}
