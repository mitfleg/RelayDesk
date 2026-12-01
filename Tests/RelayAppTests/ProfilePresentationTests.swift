import XCTest
import RelayCore
@testable import RelayApp

final class ProfilePresentationTests: XCTestCase {
    @MainActor func testProfileAlertHasSettingsBehindItAndRetryOnlyOpensSettings() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let bytes = Data("fixture".utf8)
        var opened: [URL] = []
        var allowOpen = true
        let model = ClientProtection(paths: Paths(home: dir, root: dir), demo: true) { url in
            opened.append(url)
            if url.isFileURL { XCTAssertEqual(try? Data(contentsOf: url), bytes) }
            return allowOpen
        }
        let file = dir.appendingPathComponent("RelayDesk-Claude.mobileconfig")
        try model.presentProfile(bytes)
        XCTAssertEqual(opened, [ClientProtection.profileSettingsURL, file])
        XCTAssertNil(model.installerError)
        XCTAssertFalse(model.installed)
        allowOpen = false
        model.openProfileSettings()
        XCTAssertTrue(model.installerError?.contains(ClientProtection.profileSettingsPath) == true)
        allowOpen = true
        model.openProfileSettings()
        XCTAssertNil(model.installerError)
        XCTAssertEqual(Array(opened.suffix(2)), [ClientProtection.profileSettingsURL, ClientProtection.profileSettingsURL])
    }
}
