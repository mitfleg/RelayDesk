import XCTest
import Darwin
import RelayCore
@testable import RelayApp

final class ApplicationPauseTests: XCTestCase {
    let a = AppTarget(id: "test.a", name: "One", team: nil)
    let b = AppTarget(id: "test.b", name: "Two", team: nil)
    var blocked: [PauseRequest] { [.init(target: a, hold: true, children: true)] }

    func testOneWorkerTransfersHoldsWithoutResumingUnrelatedApps() throws {
        let rows = (1...4).map { i in
            PauseCandidate(id: ProcessStamp(pid: 800000 + Int32(i), born: UInt64(i)),
                           parent: i == 1 ? 1 : 800001, stopped: false)
        }
        var lease = PauseSet()
        var signals: [Int32] = []
        func apply(_ holdA: Bool, _ holdB: Bool, children: Bool = true) {
            let requests = [PauseRequest(target: a, hold: holdA, children: children),
                            PauseRequest(target: b, hold: holdB, children: true)]
            let input = rows.map { PauseCandidate(id: $0.id, parent: $0.parent, stopped: lease.owned.contains($0.id)) }
            signals.removeAll()
            let result = lease.scan(input, excluding: 0, requests: requests, match: { id, _, _ in
                id == rows[0].id ? "test.a" : id == rows[1].id ? "test.b" : nil
            }, path: { _ in "/bin/test" }, send: { id, signal in
                signals.append(signal == SIGSTOP ? id.pid : -id.pid)
                return true
            })
            XCTAssertEqual(result, 0)
        }
        apply(true, false)
        XCTAssertEqual(Set(signals), [800001, 800003, 800004])
        apply(true, true)
        XCTAssertEqual(signals, [800002])
        apply(true, true, children: false)
        XCTAssertEqual(Set(signals), [-800003, -800004])
        apply(false, true)
        XCTAssertEqual(signals, [-800001])
        apply(false, false)
        XCTAssertEqual(signals, [-800002])
    }

    func testTwoRealProcessesRecoverIndependently() throws {
        let tasks = [Process(), Process()]
        defer {
            for task in tasks where task.isRunning {
                _ = kill(task.processIdentifier, SIGCONT)
                task.terminate()
                task.waitUntilExit()
            }
        }
        for task in tasks {
            task.executableURL = URL(fileURLWithPath: "/bin/sleep")
            task.arguments = ["30"]
            try task.run()
        }
        let pids = tasks.map(\.processIdentifier)
        var lease = PauseSet()
        defer { lease.release() }
        func apply(_ first: Bool, _ second: Bool) {
            let requests = [PauseRequest(target: a, hold: first, children: true),
                            PauseRequest(target: b, hold: second, children: true)]
            _ = lease.scan(pids.compactMap(ProcessStamp.lookup), excluding: getpid(), requests: requests,
                           match: { id, _, _ in id.pid == pids.first ? "test.a" : "test.b" })
            for _ in 0..<100 {
                if pids.compactMap({ ProcessStamp.lookup($0)?.stopped }) == [first, second] { return }
                usleep(10000)
            }
            XCTFail("Unexpected STOP/CONT state")
        }
        apply(true, false)
        apply(true, true)
        apply(false, true)
        apply(false, false)
    }

    func testNativeClaudeSignatureWithoutStartingAUserSession() throws {
        guard let executable = ProcessInfo.processInfo.environment["RELAYDESK_TEST_CLAUDE"] else {
            throw XCTSkip("Set RELAYDESK_TEST_CLAUDE to the signed native Claude Code executable.")
        }
        // Inspect only a newly spawned suspended copy. No user code or login runs.
        var attributes: posix_spawnattr_t?
        XCTAssertEqual(posix_spawnattr_init(&attributes), 0)
        defer { posix_spawnattr_destroy(&attributes) }
        XCTAssertEqual(posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_START_SUSPENDED)), 0)
        let args = [strdup(executable), strdup("--version"), nil]
        defer { args.forEach { free($0) } }
        var pid: pid_t = 0
        let error = posix_spawn(&pid, executable, nil, &attributes, args, [nil])
        guard error == 0, pid > 1 else { return XCTFail("Unable to spawn native CLI (\(error))") }
        defer {
            _ = kill(pid, SIGKILL)
            _ = waitpid(pid, nil, 0)
        }
        let row = try XCTUnwrap(ProcessStamp.lookup(pid))
        let targets = ProtectionRule.initial(legacyPause: false).map(\.target)
        XCTAssertEqual(PauseSet.match(row.id, try XCTUnwrap(row.id.executable), targets), "com.anthropic.claude-code")
        XCTAssertTrue(ProcessStamp.snapshot().contains(where: { $0.id == row.id }))
    }

    func testOtherAppsAreNotPartOfTheSelectedTree() {
        XCTAssertFalse(ProcessStamp.canFollow("/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", from: "/Applications/Claude.app/Contents/"))
        XCTAssertFalse(ProcessStamp.canFollow("/System/Applications/Safari.app/Contents/MacOS/Safari", from: "/Applications/Claude.app/Contents/"))
        XCTAssertTrue(ProcessStamp.canFollow("/Applications/Claude.app/Contents/Frameworks/Claude Helper.app/Contents/MacOS/Claude Helper", from: "/Applications/Claude.app/Contents/"))
        XCTAssertTrue(ProcessStamp.canFollow("/usr/bin/git", from: "/Applications/Claude.app/Contents/"))
    }

    func testOnlySelectedTreeResumesAndPreviousStopsSurvive() {
        let root = ProcessStamp(pid: 900001, born: 1)
        let child = ProcessStamp(pid: 900002, born: 2)
        let stopped = ProcessStamp(pid: 900003, born: 3)
        let other = ProcessStamp(pid: 900004, born: 4)
        let rows = [PauseCandidate(id: root, parent: 1, stopped: false),
                    PauseCandidate(id: child, parent: root.pid, stopped: false),
                    PauseCandidate(id: stopped, parent: child.pid, stopped: true),
                    PauseCandidate(id: other, parent: 1, stopped: false)]
        var paused = [ProcessStamp](), resumed = [ProcessStamp]()
        var lease = PauseSet()
        XCTAssertEqual(lease.scan(rows, excluding: 0, requests: blocked, match: { id, _, _ in id == root ? "test.a" : nil }, path: { _ in "/bin/fixture" }, send: { id, _ in paused.append(id); return true }), 0)
        XCTAssertEqual(paused, [root, child])
        lease.release { resumed.append($0); return true }
        XCTAssertEqual(Set(resumed), [root, child])
        XCTAssertTrue(lease.owned.isEmpty)
    }

    func testReusedPIDAndFailedStopAreNeverResumed() {
        let first = ProcessStamp(pid: 900001, born: 1)
        let second = ProcessStamp(pid: first.pid, born: 2)
        var lease = PauseSet()
        _ = lease.scan([.init(id: first, parent: 1, stopped: false)], excluding: 0, requests: blocked, match: { _, _, _ in "test.a" }, path: { _ in "/bin/test" }, send: { _, _ in true })
        XCTAssertEqual(lease.scan([.init(id: second, parent: 1, stopped: false)], excluding: 0,
                                  requests: blocked, match: { _, _, _ in "test.a" }, path: { _ in "/bin/test" }, send: { _, _ in false }), 1)
        lease.release { _ in XCTFail("No owned processes"); return true }
    }

    func testWorkerAndParentChainExcluded() {
        let rows = [PauseCandidate(id: .init(pid: 900002, born: 1), parent: 900001, stopped: false),
                    PauseCandidate(id: .init(pid: 900001, born: 1), parent: 1, stopped: false)]
        var lease = PauseSet()
        _ = lease.scan(rows, excluding: 900002, requests: blocked, match: { _, _, _ in "test.a" }, path: { _ in "/bin/test" }, send: { _, _ in XCTFail(); return false })
        XCTAssertTrue(lease.owned.isEmpty)
    }

    func testRealStopResumeAndBirthCheckOnDisposableProcess() throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sleep")
        task.arguments = ["20"]
        try task.run()
        let pid = task.processIdentifier
        defer {
            if task.isRunning {
                _ = kill(pid, SIGCONT)
                task.terminate()
            }
            task.waitUntilExit()
        }
        let row = try XCTUnwrap(ProcessStamp.lookup(pid))
        XCTAssertNil(PauseSet.match(row.id, try XCTUnwrap(row.id.executable), ProtectionRule.initial(legacyPause: false).map(\.target)))
        XCTAssertFalse(ProcessStamp(pid: pid, born: row.id.born + 1).signal(SIGSTOP))
        var lease = PauseSet()
        XCTAssertEqual(lease.scan([row], excluding: getpid(), requests: blocked, match: { id, _, _ in id == row.id ? "test.a" : nil }), 0)
        func waitForStop(_ desired: Bool) -> Bool {
            for _ in 0..<100 {
                if ProcessStamp.lookup(pid)?.stopped == desired { return true }
                usleep(10000)
            }
            return false
        }
        XCTAssertTrue(waitForStop(true))
        lease.release()
        XCTAssertTrue(waitForStop(false))

        let control = Pipe(), report = Pipe()
        let ended = expectation(description: "Lost parent pipe releases stopped processes")
        DispatchQueue.global().async {
            PauseWorker.serve(parent: getppid(), control: control.fileHandleForReading.fileDescriptor,
                              report: report.fileHandleForWriting.fileDescriptor,
                              snapshot: { [ProcessStamp.lookup(pid)].compactMap { $0 } },
                              match: { id, _, _ in id == row.id ? "test.a" : nil })
            ended.fulfill()
        }
        let handle = control.fileHandleForWriting
        try handle.write(contentsOf: PauseRequest.message(blocked))
        XCTAssertTrue(waitForStop(true))
        try handle.write(contentsOf: PauseRequest.message([]))
        XCTAssertTrue(waitForStop(false))
        try handle.write(contentsOf: PauseRequest.message(blocked))
        XCTAssertTrue(waitForStop(true))
        try handle.close()
        wait(for: [ended], timeout: 2)
        XCTAssertTrue(waitForStop(false))
    }

    func testCrashWatchdogPreservesHoldOnCrashAndAdoptsStoppedProcesses() throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sleep")
        task.arguments = ["20"]
        try task.run()
        let pid = task.processIdentifier
        defer {
            if task.isRunning {
                _ = kill(pid, SIGCONT)
                task.terminate()
            }
            task.waitUntilExit()
        }
        let row = try XCTUnwrap(ProcessStamp.lookup(pid))
        let leaseURL = FileManager.default.temporaryDirectory.appendingPathComponent("pause-watchdog-\(UUID().uuidString).json")
        defer { PauseLeaseStore.clear(at: leaseURL) }

        let control = Pipe(), report = Pipe()
        let ended = expectation(description: "Crash preserves holdOnCrash processes")
        DispatchQueue.global().async {
            PauseWorker.serve(parent: getppid(), control: control.fileHandleForReading.fileDescriptor,
                              report: report.fileHandleForWriting.fileDescriptor,
                              leaseStoreURL: leaseURL,
                              snapshot: { [ProcessStamp.lookup(pid)].compactMap { $0 } },
                              match: { id, _, _ in id == row.id ? "test.a" : nil })
            ended.fulfill()
        }
        let holdCrashRequest = [PauseRequest(target: a, hold: true, children: true, holdOnCrash: true)]
        try control.fileHandleForWriting.write(contentsOf: PauseRequest.message(holdCrashRequest))
        var stopped = false
        for _ in 0..<100 {
            if ProcessStamp.lookup(pid)?.stopped == true { stopped = true; break }
            usleep(10000)
        }
        XCTAssertTrue(stopped)
        // Simulate sudden parent crash (pipe closed without sending empty plan).
        try control.fileHandleForWriting.close()
        wait(for: [ended], timeout: 2)
        XCTAssertEqual(ProcessStamp.lookup(pid)?.stopped, true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: leaseURL.path))

        // Clean restart adopts stopped stamp and releases cleanly on empty plan.
        var resumedLease = PauseSet()
        resumedLease.adoptStopped(PauseLeaseStore.loadAndClear(from: leaseURL))
        XCTAssertTrue(resumedLease.owned.contains(row.id))
        resumedLease.release()
        XCTAssertEqual(ProcessStamp.lookup(pid)?.stopped, false)
    }

    func testHoldPriorityAndOrphanGrandchildBFS() throws {
        let orphanParent = ProcessStamp(pid: 910001, born: 1)
        let grandChild = ProcessStamp(pid: 910002, born: 2)
        let overlap = ProcessStamp(pid: 910003, born: 3)

        var lease = PauseSet()
        let firstReq = [PauseRequest(target: a, hold: true, children: true)]
        // Initially overlap is owned by `a`, orphanParent is owned by `a` with parent == 1 (reparented).
        let row1 = [
            PauseCandidate(id: orphanParent, parent: 1, stopped: false),
            PauseCandidate(id: grandChild, parent: orphanParent.pid, stopped: false),
            PauseCandidate(id: overlap, parent: 1, stopped: false),
        ]
        var stopped: [Int32] = []
        _ = lease.scan(row1, excluding: 0, requests: firstReq, match: { id, _, _ in
            if id == orphanParent || id == overlap { return "test.a" }
            return nil
        }, path: { _ in "/bin/test" }, send: { id, sig in
            if sig == SIGSTOP { stopped.append(id.pid) }
            return true
        })
        XCTAssertEqual(Set(stopped), [910001, 910002, 910003])

        // Overlap rule `b` (hold: false) appears before `a` (hold: true); hold == true must still win.
        // orphanParent is already stopped and no longer matches `roots` directly, reparented to PID 1.
        // grandChild must remain owned via orphan BFS without SIGCONT.
        let overlappedReq = [
            PauseRequest(target: b, hold: false, children: true),
            PauseRequest(target: a, hold: true, children: true),
        ]
        let row2 = [
            PauseCandidate(id: orphanParent, parent: 1, stopped: true),
            PauseCandidate(id: grandChild, parent: orphanParent.pid, stopped: true),
            PauseCandidate(id: overlap, parent: 1, stopped: true),
        ]
        var resumed: [Int32] = []
        _ = lease.scan(row2, excluding: 0, requests: overlappedReq, match: { id, _, targets in
            if id == overlap { return targets.first?.id }
            return nil
        }, path: { _ in "/bin/test" }, send: { id, sig in
            if sig == SIGCONT { resumed.append(id.pid) }
            return true
        })
        XCTAssertTrue(resumed.isEmpty)
        XCTAssertEqual(lease.owned, [orphanParent, grandChild, overlap])
    }
}
