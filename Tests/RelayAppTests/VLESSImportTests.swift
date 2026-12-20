import XCTest
import RelayCore
@testable import RelayApp

final class VLESSImportTests: XCTestCase {
    @MainActor func testPinSurvivesImportAndCannotCarryOverToNewLinks() {
        let setup = Setup(session: Session(demo: true))
        let base = "vless://00000000-0000-4000-8000-000000000001@203.0.113.8:443?security=tls"
        let pin = String(repeating: "ab", count: 32)
        setup.upstreamURI = base + "&pcs=" + pin
        setup.applyUpstreamURI()
        XCTAssertEqual(setup.certificateSHA256, pin)
        XCTAssertTrue(setup.upstreamTLS)
        XCTAssertNil(setup.directInterface)
        setup.upstreamURI = base + "&pcs=invalid"
        setup.applyUpstreamURI(silentOnIncomplete: true)
        setup.submit()
        XCTAssertNotNil(setup.failure)
        setup.upstreamURI = base
        setup.applyUpstreamURI()
        XCTAssertNil(setup.certificateSHA256)
        XCTAssertNil(setup.failure)
    }
}
