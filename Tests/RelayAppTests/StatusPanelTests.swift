import XCTest
@testable import RelayApp

final class StatusPanelTests: XCTestCase {
    @MainActor func testPanelStaysBelowMenuAndInsideDisplayAtEitherEdge() {
        let size = NSSize(width: 414, height: 520)
        for display in [NSRect(x: 0, y: 50, width: 1440, height: 820),
                        NSRect(x: -1024, y: -180, width: 1024, height: 640)] {
            for iconX in [display.minX, display.midX, display.maxX - 24] {
                let icon = NSRect(x: iconX, y: display.maxY, width: 24, height: 30)
                let panel = StatusPanel.placement(anchor: icon, visible: display, preferred: size)
                XCTAssertTrue(display.contains(panel))
                XCTAssertEqual(panel.size, size)
                XCTAssertLessThan(panel.maxY, icon.minY)
            }
        }
    }

    @MainActor func testSmallDisplayWithHiddenMenu() {
        let display = NSRect(x: 500, y: -300, width: 400, height: 450)
        let icon = NSRect(x: 840, y: display.maxY - 24, width: 24, height: 24)
        let panel = StatusPanel.placement(anchor: icon, visible: display, preferred: NSSize(width: 414, height: 520))
        XCTAssertTrue(display.contains(panel))
        XCTAssertLessThanOrEqual(panel.maxY, icon.minY)
    }
}
