import XCTest
import RelayCore
@testable import RelayApp

final class ClientConfirmationTests: XCTestCase {
    @MainActor func testClosedAppsAndRelayDeskRestartKeepDatesForSameProfileOnly() throws {
        let suite = "RelayDesk.tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func model() -> ClientProtection { ClientProtection(paths: Paths(), demo: true, defaults: defaults) }
        let scope = ClientRouting.verificationScope(publicKey: Data([1]))
        let newScope = ClientRouting.verificationScope(publicKey: Data([2]))
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let first = model()
        first.loadConfirmations(for: scope)
        for client in ["chrome", "safari", "desktop"] { first.recordConfirmation(client, for: scope, at: date) }
        first.stopMonitoring()
        let restarted = model()
        restarted.loadConfirmations(for: scope)
        XCTAssertFalse(restarted.installed)
        XCTAssertEqual(restarted.confirmations?.dates, ["desktop": date, "safari": date, "chrome": date])
        restarted.loadConfirmations(for: newScope)
        restarted.recordConfirmation("desktop", for: scope)
        XCTAssertEqual(restarted.confirmations?.dates, [:])
        restarted.recordConfirmation("chrome", for: newScope, at: date)
        restarted.clearConfirmations()
        let reenabled = model()
        reenabled.loadConfirmations(for: newScope)
        XCTAssertEqual(reenabled.confirmations?.dates, [:])
    }
}
