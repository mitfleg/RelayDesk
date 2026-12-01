import XCTest
@testable import RelayApp

final class ProtectionNoticeTests: XCTestCase {
    func testConnectedProxyCannotHideDisabledOrIncompleteProtection() {
        XCTAssertEqual(ProtectionNotice(requested: false, routing: .ready, gateway: .allowed), .off)
        XCTAssertEqual(ProtectionNotice(requested: true, routing: .checking, gateway: .allowed), .checking)
        XCTAssertEqual(ProtectionNotice(requested: true, routing: .needsProfile, gateway: .allowed), .needsProfile)
        XCTAssertEqual(ProtectionNotice(requested: true, routing: .unavailable, gateway: .allowed), .unavailable)
        XCTAssertNil(ProtectionNotice(requested: true, routing: .ready, gateway: .allowed))
    }

    func testActiveProfileReportsBlockedAndRecoversAfterIPVerification() {
        XCTAssertEqual(ProtectionNotice(requested: true, routing: .ready, gateway: .unverified), .blocked)
        XCTAssertEqual(ProtectionNotice(requested: true, routing: .ready, gateway: .unknownIP), .blocked)
        XCTAssertEqual(ProtectionNotice(requested: true, routing: .ready, gateway: .unavailable), .unavailable)
        XCTAssertNil(ProtectionNotice(requested: true, routing: .ready, gateway: .allowed))
    }
}
