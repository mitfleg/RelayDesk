import XCTest
import RelayCore
@testable import RelayApp

final class SOCKSImportTests: XCTestCase {
    @MainActor func testPastePopulatesSOCKSAndRejectsAnIncompleteReplacement() {
        let setup = Setup(session: Session(demo: true))
        setup.selectMode(.external)
        setup.upstreamURI = "192.0.2.5:8000:demo:example"
        setup.applyUpstreamURI(silentOnIncomplete: true)
        XCTAssertEqual(setup.upstreamProto, .socks5)
        XCTAssertEqual(setup.host, "192.0.2.5")
        XCTAssertEqual(setup.port, "8000")
        XCTAssertEqual(setup.user, "demo")
        XCTAssertEqual(setup.upstreamSecret, "example")
        XCTAssertFalse(setup.upstreamTLS)
        XCTAssertFalse(setup.name.isEmpty)
        setup.upstreamURI = "192.0.2.6:8000:demo:"
        setup.applyUpstreamURI(silentOnIncomplete: true)
        setup.submit()
        XCTAssertNotNil(setup.failure)
        XCTAssertFalse(setup.waiting)
    }
}
