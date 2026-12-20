import XCTest
@testable import RelayApp

final class ClaudeWindowTests: XCTestCase {
    func testOnlyRecognisedClaudeTitlesCount() throws {
        guard #available(macOS 14, *) else { throw XCTSkip("Requires macOS 14") }
        for title in ["Claude", " Claude.ai ", "Log in to Claude", "Войти или создать аккаунт | Claude.ai",
                      "Log in or sign up | Claude.ai"] {
            XCTAssertTrue(ClaudeWindow.verifiedTitle(title, path: "/login"))
        }
        XCTAssertFalse(ClaudeWindow.verifiedTitle("Claude", path: "/unsupported-country"))
        for title in ["", "Just a moment...", "Access denied – Claude", "Claude | Unsupported region",
                      "Verify you are human", "Claude is unavailable"] {
            XCTAssertFalse(ClaudeWindow.verifiedTitle(title, path: "/login"))
        }
    }
}
