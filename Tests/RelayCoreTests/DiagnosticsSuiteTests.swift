import XCTest
@testable import RelayCore

final class DiagnosticsSuiteTests: XCTestCase {
    func testAIRouteMatrixClassification() {
        let traceTarget = AIRouteMatrix.targets[0] // claude.ai trace
        let okTrace = CommandResult(status: 0, output: "h=claude.ai\nip=203.0.113.42\nRD:200:200", timedOut: false)
        XCTAssertEqual(AIRouteMatrix.classify(target: traceTarget, result: okTrace, millis: 180, expectedIP: "203.0.113.42").status,
                       .verified(ms: 180))
        XCTAssertEqual(AIRouteMatrix.classify(target: traceTarget, result: okTrace, millis: 1750, expectedIP: "203.0.113.42").status,
                       .slow(ms: 1750))

        let mismatchTrace = CommandResult(status: 0, output: "ip=198.51.100.7\nRD:200:200", timedOut: false)
        XCTAssertEqual(AIRouteMatrix.classify(target: traceTarget, result: mismatchTrace, millis: 100, expectedIP: "203.0.113.42").status,
                       .ipMismatch)

        let openAITarget = AIRouteMatrix.targets[3] // api.openai.com auth challenge
        let unauthOK = CommandResult(status: 0, output: "error\nRD:200:401", timedOut: false)
        XCTAssertEqual(AIRouteMatrix.classify(target: openAITarget, result: unauthOK, millis: 240, expectedIP: "203.0.113.42").status,
                       .reachable(ms: 240))

        let geoBlocked = CommandResult(status: 0, output: "forbidden\nRD:200:403", timedOut: false)
        XCTAssertEqual(AIRouteMatrix.classify(target: openAITarget, result: geoBlocked, millis: 90, expectedIP: "203.0.113.42").status,
                       .geoBlockedOrDenied(httpCode: 403))

        let failed = CommandResult(status: 28, output: "RD:000:000", timedOut: true)
        XCTAssertEqual(AIRouteMatrix.classify(target: openAITarget, result: failed, millis: 7000, expectedIP: "203.0.113.42").status,
                       .unreachable)
    }

    func testIPReputationListParsingAndMatching() {
        let feed = """
        ; Spamhaus DROP List
        # Comment line
        198.51.100.0/24 ; SBL12345
        203.0.113.77 # single host
        invalid-entry
        """
        let rules = IPReputationChecker.parseFeed(feed)
        XCTAssertEqual(rules.count, 2)
        XCTAssertTrue(rules.contains { $0.contains("198.51.100.42") })
        XCTAssertTrue(rules.contains { $0.contains("203.0.113.77") })
        XCTAssertFalse(rules.contains { $0.contains("203.0.113.78") })
    }

    func testTimezoneEvaluation() {
        XCTAssertEqual(TimezoneCheck.evaluate(system: "Europe/Berlin", serverTimezone: "europe/berlin").status,
                       .matched(system: "Europe/Berlin"))
        XCTAssertEqual(TimezoneCheck.evaluate(system: "Asia/Irkutsk", serverTimezone: "Europe/Amsterdam").status,
                       .mismatch(system: "Asia/Irkutsk", server: "Europe/Amsterdam"))
        XCTAssertEqual(TimezoneCheck.evaluate(system: "UTC", serverTimezone: nil).status, .unknown)
    }
}
