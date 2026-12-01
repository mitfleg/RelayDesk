import XCTest
import RelayCore
@testable import RelayApp

@MainActor
private final class TestGateway: BrowserRouteService {
    let publicKey = Data([8, 4])
    let token = "test-gateway"
    var isRunning = true
    var checked: [String: String] = [:]
}

final class ManualBrowserCheckTests: XCTestCase {
    @MainActor func testButtonLaunchesClosedBrowsersAndReportsPartialFailureWithoutLosingHistory() async throws {
        let suite = "RelayDesk.tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "clientProtectionRequested")
        let model = ClientProtection(paths: Paths(), demo: false, defaults: defaults)
        let gateway = TestGateway()
        model.router = { gateway }
        model.profileApplied = { _ in true }
        var installed = Set([ClientRouting.chrome, ClientRouting.safari])
        var launches: [String] = []
        model.browserWorkspace = BrowserWorkspace(target: { bundle, manual in
            guard manual, installed.contains(bundle) else { return nil }
            return .init(url: URL(fileURLWithPath: "/test/" + bundle), pid: nil)
        }, open: { url, app, activate in
            XCTAssertTrue(activate)
            XCTAssertTrue(model.checkingBrowsers)
            let client = url.pathComponents[1]
            XCTAssertEqual(model.attempts[client], .opening)
            launches.append(client)
            gateway.checked[client] = url.lastPathComponent
            return (app.lastPathComponent, 42)
        })
        model.start()
        defer { model.stopMonitoring() }
        for _ in 0..<150 where !model.installed { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(model.installed)
        XCTAssertTrue(launches.isEmpty)
        await model.verifyBrowsers()
        XCTAssertEqual(launches, ["chrome", "safari"])
        XCTAssertEqual(model.checkSummary, "Chrome и Safari проверены. Результаты сохранены.")
        let safari = try XCTUnwrap(model.confirmations?.dates["safari"])
        installed.remove(ClientRouting.safari)
        await model.verifyBrowsers()
        XCTAssertEqual(launches, ["chrome", "safari", "chrome"])
        XCTAssertEqual(model.attempts["safari"], .failed("браузер не установлен."))
        XCTAssertEqual(model.confirmations?.dates["safari"], safari)
        XCTAssertTrue(model.checkSummary?.contains("1 из 2") == true)
        XCTAssertFalse(model.checkingBrowsers)
    }
}
