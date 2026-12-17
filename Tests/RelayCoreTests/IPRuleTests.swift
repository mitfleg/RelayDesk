import XCTest
@testable import RelayCore

final class IPRuleTests: XCTestCase {
    func testParsesExactIPAndCIDRAndRejectsZeroPrefix() throws {
        let cidr4 = try IPRule.parse("203.0.113.42/24")
        XCTAssertEqual(cidr4.canonical, "203.0.113.0/24")
        XCTAssertTrue(cidr4.contains("203.0.113.1"))
        XCTAssertTrue(cidr4.contains("203.0.113.254"))
        XCTAssertFalse(cidr4.contains("203.0.114.1"))

        let exact4 = try IPRule.parse("198.51.100.7")
        XCTAssertEqual(exact4.canonical, "198.51.100.7")
        XCTAssertTrue(exact4.contains("198.51.100.7"))
        XCTAssertFalse(exact4.contains("198.51.100.8"))

        let cidr6 = try IPRule.parse("2001:db8:abcd:0012::1/64")
        XCTAssertEqual(cidr6.canonical, "2001:db8:abcd:12::/64")
        XCTAssertTrue(cidr6.contains("2001:db8:abcd:12::ff"))
        XCTAssertFalse(cidr6.contains("2001:db8:abcd:13::1"))

        XCTAssertThrowsError(try IPRule.parse("0.0.0.0/0"))
        XCTAssertThrowsError(try IPRule.parse("::/0"))
        XCTAssertThrowsError(try IPRule.parse("192.0.2.1:8080"))
        XCTAssertThrowsError(try IPRule.parse("203.0.113.1/33"))
    }

    func testParsesAndDeduplicatesCountryCodes() throws {
        let list = try IPRule.parseCountries("de, NL, nl  fi;us")
        XCTAssertEqual(list, ["DE", "NL", "FI", "US"])
        XCTAssertThrowsError(try IPRule.parseCountries("DEU"))
        XCTAssertThrowsError(try IPRule.parseCountries("1A"))
    }

    func testNormalizesIPv4MappedIPv6AndEnforcesBounds() throws {
        let mappedSubnet = try IPRule.parse("::ffff:203.0.113.0/120")
        XCTAssertEqual(mappedSubnet.family, .ipv4)
        XCTAssertTrue(mappedSubnet.contains("203.0.113.42"))
        XCTAssertTrue(mappedSubnet.contains("::ffff:203.0.113.99"))
        XCTAssertFalse(mappedSubnet.contains("203.0.114.1"))

        let v4Subnet = try IPRule.parse("198.51.100.0/24")
        XCTAssertTrue(v4Subnet.contains("::ffff:198.51.100.7"))

        XCTAssertThrowsError(try IPRule.parse("::ffff:203.0.113.0/64"))
        XCTAssertThrowsError(try IPRule.parse("::ffff:0.0.0.0/96"))
    }
}
