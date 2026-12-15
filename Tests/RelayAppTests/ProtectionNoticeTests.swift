import XCTest
import RelayCore
@testable import RelayApp

final class ProtectionNoticeTests: XCTestCase {
    @MainActor func testOutagesOfAntigravityAndBBAreTimedIndependentlyOfClaude() {
        let session = Session(demo: true)
        func notices(_ seconds: TimeInterval) -> [Session.OutageNotice] {
            session.outageNotices(at: Date(timeIntervalSince1970: seconds))
        }
        session.geminiSnapshot?.health = .degraded
        XCTAssertEqual(notices(0), [])
        session.bbSnapshot?.health = .disconnected
        XCTAssertEqual(notices(50), [])
        XCTAssertEqual(notices(60), [.unavailable(.antigravity)])
        XCTAssertEqual(notices(100), [])
        session.geminiSnapshot?.health = .connected
        XCTAssertEqual(notices(110), [.recovered(.antigravity), .unavailable(.bb)])
        session.profiles.bbID = nil
        XCTAssertEqual(notices(120), [])
    }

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
