import Foundation
import Darwin
import RelayCore

struct ProcessStamp: Hashable, Codable {
    let pid: pid_t
    let born: UInt64

    static func lookup(_ pid: pid_t) -> PauseCandidate? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard pid > 1, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_uid == getuid(), info.pbi_ruid == getuid() else { return nil }
        let stamp = Self(pid: pid, born: info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec)
        return PauseCandidate(id: stamp, parent: pid_t(info.pbi_ppid), stopped: info.pbi_status == SSTOP)
    }

    static func snapshot() -> [PauseCandidate] {
        let capacity = Int(proc_listallpids(nil, 0)) + 128
        var pids = [pid_t](repeating: 0, count: capacity)
        let count = proc_listallpids(&pids, Int32(capacity * MemoryLayout<pid_t>.stride))
        return pids.prefix(max(0, Int(count))).compactMap(lookup)
    }

    func signal(_ value: Int32) -> Bool {
        guard let current = Self.lookup(pid), current.id == self,
              value != SIGSTOP || !current.stopped else { return false }
        return kill(pid, value) == 0
    }

    var executable: String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buffer, 4096) > 0 else { return nil }
        return String(cString: buffer)
    }

    var commandLine: String? {
        guard let current = Self.lookup(pid), current.id == self else { return nil }
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size: size_t = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4, size <= 1024 * 1024 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size >= 4 else { return nil }
        let argc = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        guard argc > 0, argc < 4096 else { return nil }
        var index = MemoryLayout<Int32>.size
        while index < size && buffer[index] != 0 { index += 1 }
        while index < size && buffer[index] == 0 { index += 1 }
        var args: [String] = []
        var parsed = 0
        while index < size && parsed < Int(argc) {
            let start = index
            while index < size && buffer[index] != 0 { index += 1 }
            if index > start {
                args.append(String(decoding: buffer[start..<index], as: UTF8.self))
            }
            parsed += 1
            index += 1
        }
        return args.isEmpty ? nil : args.joined(separator: " ")
    }


    static func bundleRoot(_ path: String) -> String? {
        guard let boundary = path.range(of: ".app/Contents/") else { return nil }
        return String(path[..<boundary.upperBound])
    }

    static func canFollow(_ path: String, from root: String?) -> Bool {
        guard let child = bundleRoot(path) else { return true }
        if root == child { return true }
        if root != nil, child.contains("/Library/Application Support/") { return true }
        return false
    }
}

struct PauseCandidate {
    let id: ProcessStamp
    let parent: pid_t
    let stopped: Bool
}

// No PIDs, addresses or command lines go over the worker pipe.
struct PauseRequest: Codable, Equatable, Sendable {
    let target: AppTarget
    let hold: Bool
    let children: Bool
    var holdOnCrash: Bool = false

    init(target: AppTarget, hold: Bool, children: Bool, holdOnCrash: Bool = false) {
        self.target = target
        self.hold = hold
        self.children = children
        self.holdOnCrash = holdOnCrash
    }

    private enum CodingKeys: String, CodingKey {
        case target, hold, children, holdOnCrash
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        target = try c.decode(AppTarget.self, forKey: .target)
        hold = try c.decode(Bool.self, forKey: .hold)
        children = try c.decode(Bool.self, forKey: .children)
        holdOnCrash = try c.decodeIfPresent(Bool.self, forKey: .holdOnCrash) ?? false
    }

    static func message(_ requests: [Self]) throws -> Data {
        try JSONEncoder().encode(requests) + Data([10])
    }
}

struct PauseLeaseEntry: Codable, Equatable, Hashable {
    let stamp: ProcessStamp
    let owner: String?
}

enum PauseLeaseStore {
    static var defaultURL: URL {
        Paths().root.appendingPathComponent("pause-watchdog.json")
    }

    static func save(_ entries: [PauseLeaseEntry], to url: URL) {
        guard !entries.isEmpty else {
            clear(at: url)
            return
        }
        if let data = try? JSONEncoder().encode(entries) {
            try? Run.atomic(data, at: url, permissions: 0o600)
        }
    }

    static func save(_ stamps: [ProcessStamp], to url: URL) {
        save(stamps.map { PauseLeaseEntry(stamp: $0, owner: nil) }, to: url)
    }

    static func loadAndClear(from url: URL) -> [PauseLeaseEntry] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        defer { clear(at: url) }
        guard let data = try? Data(contentsOf: url) else { return [] }
        if let entries = try? JSONDecoder().decode([PauseLeaseEntry].self, from: data) {
            return entries
        }
        if let legacy = try? JSONDecoder().decode([ProcessStamp].self, from: data) {
            return legacy.map { PauseLeaseEntry(stamp: $0, owner: nil) }
        }
        return []
    }

    static func clear(at url: URL) {
        try? FileManager.default.removeItem(at: url)
    }
}

struct PauseSet {
    private(set) var owned = Set<ProcessStamp>()
    private var owners: [ProcessStamp: String] = [:]
    private var previousTargets: [AppTarget] = []
    private var cache: [ProcessStamp: (String, String?)] = [:]

    mutating func adoptStopped(_ entries: [PauseLeaseEntry],
                               lookup: (pid_t) -> PauseCandidate? = ProcessStamp.lookup) {
        for entry in entries {
            guard let row = lookup(entry.stamp.pid), row.id == entry.stamp, row.stopped else { continue }
            owned.insert(entry.stamp)
            if let owner = entry.owner, !owner.isEmpty {
                owners[entry.stamp] = owner
            }
        }
    }

    mutating func adoptStopped(_ stamps: [ProcessStamp],
                               lookup: (pid_t) -> PauseCandidate? = ProcessStamp.lookup) {
        adoptStopped(stamps.map { PauseLeaseEntry(stamp: $0, owner: nil) }, lookup: lookup)
    }

    func entriesToPreserveOnCrash(for requests: [PauseRequest]) -> [PauseLeaseEntry] {
        let keepOwnerIDs = Set(requests.filter { $0.hold && $0.holdOnCrash }.map(\.target.id))
        guard !keepOwnerIDs.isEmpty else { return [] }
        return owned.compactMap { stamp in
            guard let owner = owners[stamp], keepOwnerIDs.contains(owner) else { return nil }
            return PauseLeaseEntry(stamp: stamp, owner: owner)
        }
    }

    func stampsToPreserveOnCrash(for requests: [PauseRequest]) -> [ProcessStamp] {
        entriesToPreserveOnCrash(for: requests).map(\.stamp)
    }

    mutating func releaseExcept(_ preserved: Set<ProcessStamp>,
                                send: (ProcessStamp) -> Bool = { $0.signal(SIGCONT) }) {
        for id in owned where !preserved.contains(id) {
            _ = send(id)
        }
        owned = owned.intersection(preserved)
        owners = owners.filter { preserved.contains($0.key) }
        cache.removeAll()
    }

    mutating func scan(_ rows: [PauseCandidate], excluding parent: pid_t, requests: [PauseRequest],
                       excludeParentChildren: Bool = false,
                       match: (ProcessStamp, String, [AppTarget]) -> String? = PauseSet.match,
                       path: (ProcessStamp) -> String? = { $0.executable },
                       send: (ProcessStamp, Int32) -> Bool = { $0.signal($1) }) -> Int {
        let byPID = Dictionary(rows.map { ($0.id.pid, $0) }, uniquingKeysWith: { a, _ in a })
        var excluded: Set<pid_t> = [getpid()]
        var cursor = parent
        while let row = byPID[cursor], excluded.insert(cursor).inserted { cursor = row.parent }
        if excludeParentChildren && parent > 1 {
            for row in rows where row.parent == parent {
                excluded.insert(row.id.pid)
            }
        }
        let orderedRequests = requests.sorted { $0.hold && !$1.hold }
        let targets = orderedRequests.map(\.target)
        if previousTargets != targets {
            previousTargets = targets
            cache.removeAll()
        }
        let rules = Dictionary(orderedRequests.map { ($0.target.id, $0) }, uniquingKeysWith: { a, _ in a })
        let live = Set(rows.map(\.id))
        cache = cache.filter { live.contains($0.key) }
        let ownAppPrefix = Bundle.main.bundleURL.resolvingSymlinksInPath().path + "/"
        let ownDataPrefix = Paths().root.resolvingSymlinksInPath().path + "/"
        let ownExe = Bundle.main.executableURL?.resolvingSymlinksInPath().path
        let children = Dictionary(grouping: rows, by: \.parent)
        var roots: [ProcessStamp: String] = [:]
        for row in rows where !excluded.contains(row.id.pid) {
            guard let executable = path(row.id) else { continue }
            if executable == ownExe || executable.hasPrefix(ownAppPrefix) || executable.hasPrefix(ownDataPrefix) {
                excluded.insert(row.id.pid)
                continue
            }
            if cache[row.id]?.0 != executable {
                cache[row.id] = (executable, match(row.id, executable, targets))
            }
            if let id = cache[row.id]?.1 { roots[row.id] = id }
        }

        // Explicit assignments are boundaries even if that application's route is healthy.
        // Transfer ownership without a CONT/STOP gap when a rule is edited.
        var wanted: [ProcessStamp: String] = [:]
        var failures = 0

        func expandTree(from seeds: [(ProcessStamp, String)]) {
            for (seed, owner) in seeds {
                guard let rule = rules[owner], rule.hold else { continue }
                let bundle = ProcessStamp.bundleRoot(cache[seed]?.0 ?? "")
                var queue = [seed]
                while let id = queue.popLast() {
                    guard wanted[id] == nil, !excluded.contains(id.pid), let row = byPID[id.pid] else { continue }
                    wanted[id] = owner
                    if !row.stopped {
                        if send(id, SIGSTOP) { owned.insert(id) } else { failures += 1 }
                    }
                    guard rule.children else { continue }
                    for child in children[id.pid] ?? [] where roots[child.id] == nil {
                        guard let executable = cache[child.id]?.0, ProcessStamp.canFollow(executable, from: bundle) else { continue }
                        queue.append(child.id)
                    }
                }
            }
        }

        expandTree(from: Array(roots))

        var orphanSeeds: [(ProcessStamp, String)] = []
        for id in owned where wanted[id] == nil {
            if let previous = owners[id], let rule = rules[previous], rule.hold, rule.children,
               live.contains(id), roots[id] == nil, !excluded.contains(id.pid), byPID[id.pid]?.parent == 1 {
                orphanSeeds.append((id, previous))
            }
        }
        expandTree(from: orphanSeeds)

        for id in owned where wanted[id] == nil {
            if !live.contains(id) && ProcessStamp.lookup(id.pid)?.id != id { owned.remove(id); continue }
            if send(id, SIGCONT) { owned.remove(id) } else { failures += 1 }
        }
        owners = wanted
        return failures
    }

    static func match(_ stamp: ProcessStamp, _ path: String, _ targets: [AppTarget]) -> String? {
        for target in targets {
            if !target.isCLI && !path.contains(".app/Contents/MacOS/") { continue }
            if target.matches(stamp, path: path) { return target.id }
        }
        return nil
    }

    mutating func release(send: (ProcessStamp) -> Bool = { $0.signal(SIGCONT) }) {
        for id in owned { _ = send(id) }
        owned.removeAll()
        owners.removeAll()
        cache.removeAll()
    }
}
// One worker owns all STOP/CONT pairs. Losing the app closes stdin even on a crash.
// Never accept a PID or executable name from the command line.
enum PauseWorker {
    static let flag = "--hold-applications"
    static func run() -> Never {
        let parent = getppid()
        var path = [CChar](repeating: 0, count: 4096)
        guard parent > 1, getuid() != 0, proc_pidpath(parent, &path, 4096) > 0,
              URL(fileURLWithPath: String(cString: path)).resolvingSymlinksInPath() ==
                Bundle.main.executableURL?.resolvingSymlinksInPath() else { exit(2) }
        signal(SIGPIPE, SIG_IGN)
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)
        signal(SIGHUP, SIG_IGN)
        serve(parent: parent, control: STDIN_FILENO, report: STDOUT_FILENO, leaseStoreURL: PauseLeaseStore.defaultURL, excludeParentChildren: true)
        exit(0)
    }


    static func serve(parent: pid_t, control: Int32, report: Int32,
                      leaseStoreURL: URL? = nil,
                      excludeParentChildren: Bool = false,
                      snapshot: () -> [PauseCandidate] = ProcessStamp.snapshot,
                      match: (ProcessStamp, String, [AppTarget]) -> String? = PauseSet.match) {
        var lease = PauseSet()
        if let leaseStoreURL {
            lease.adoptStopped(PauseLeaseStore.loadAndClear(from: leaseStoreURL))
        }
        var plan: [PauseRequest] = []
        var receivedPlan = false
        defer {
            let preserved = lease.entriesToPreserveOnCrash(for: plan)
            if let leaseStoreURL, !preserved.isEmpty {
                PauseLeaseStore.save(preserved, to: leaseStoreURL)
                lease.releaseExcept(Set(preserved.map(\.stamp)))
            } else {
                if let leaseStoreURL { PauseLeaseStore.clear(at: leaseStoreURL) }
                lease.release()
            }
        }
        var input = pollfd(fd: control, events: Int16(POLLIN), revents: 0)
        var last: UInt8?
        var bytes = [UInt8](repeating: 0, count: 8192), pending = Data()

        func drainControl(blockingTimeout: Int32) -> Bool {
            let result = poll(&input, 1, blockingTimeout)
            if result < 0 && errno == EINTR { return true }
            if result < 0 { return false }
            if result > 0 {
                let readCount = read(control, &bytes, bytes.count)
                guard readCount > 0 else { return false }
                pending.append(contentsOf: bytes.prefix(readCount))
                guard pending.count <= 4 * 1024 * 1024 else { return false }
                while let end = pending.firstIndex(of: 10) {
                    guard let decoded = try? JSONDecoder().decode([PauseRequest].self, from: pending[..<end]) else { return false }
                    plan = decoded
                    receivedPlan = true
                    pending.removeSubrange(...end)
                }
                last = nil
            }
            return true
        }

        while getppid() == parent {
            guard drainControl(blockingTimeout: plan.isEmpty ? -1 : 75) else { break }
            if receivedPlan && plan.isEmpty {
                lease.release()
                var zero: UInt8 = 0
                if last != 0 {
                    if write(report, &zero, 1) != 1 { break }
                    last = 0
                }
                continue
            }
            guard !plan.isEmpty else { continue }
            let failures = autoreleasepool {
                lease.scan(snapshot(), excluding: parent, requests: plan, excludeParentChildren: excludeParentChildren, match: match)
            }
            var count: UInt8 = failures == 0 ? UInt8(min(254, lease.owned.count)) : 255
            if count != last {
                guard write(report, &count, 1) == 1 else { break }
                last = count
            }
        }
        // Drain any final command written just before the parent closed or exited.
        while poll(&input, 1, 0) > 0 {
            let readCount = read(control, &bytes, bytes.count)
            guard readCount > 0 else { break }
            pending.append(contentsOf: bytes.prefix(readCount))
            guard pending.count <= 4 * 1024 * 1024 else { break }
            while let end = pending.firstIndex(of: 10) {
                guard let decoded = try? JSONDecoder().decode([PauseRequest].self, from: pending[..<end]) else { break }
                plan = decoded
                receivedPlan = true
                pending.removeSubrange(...end)
            }
        }
        if receivedPlan && plan.isEmpty {
            lease.release()
        }
    }
}

@MainActor
final class PauseSupervisor: ObservableObject {
    @Published private(set) var holding = false
    @Published private(set) var count = 0
    @Published private(set) var failed = false
    private var process: Process?
    private var control: FileHandle?

    private var plan: [PauseRequest] = []
    private let writes = DispatchQueue(label: "app.relaydesk.pause.control")
    private final class AckRegistry: @unchecked Sendable {
        private let lock = NSLock()
        private var waiters: [DispatchSemaphore] = []

        func register() -> DispatchSemaphore {
            let sem = DispatchSemaphore(value: 0)
            lock.lock()
            waiters.append(sem)
            lock.unlock()
            return sem
        }

        func remove(_ sem: DispatchSemaphore) {
            lock.lock()
            waiters.removeAll { $0 === sem }
            lock.unlock()
        }

        func signalAll() {
            lock.lock()
            let current = waiters
            waiters.removeAll()
            lock.unlock()
            current.forEach { $0.signal() }
        }
    }
    private let acks = AckRegistry()

    func update(_ requests: [PauseRequest]) {
        let next = requests.contains(where: \.hold) ? requests : []
        guard plan != next || failed && process == nil else { return }
        plan = next
        holding = !next.isEmpty
        count = 0
        failed = false
        do {
            if holding && process == nil { try start() }
            guard let control else { return }
            let data = try PauseRequest.message(next)
            writes.async { [weak self] in
                do { try control.write(contentsOf: data) }
                catch {
                    Task { @MainActor in
                        guard let self, self.control === control else { return }
                        self.stop()
                        self.failed = true
                    }
                }
            }
        } catch {
            stop()
            failed = true
        }
    }

    func flushHoldSynchronously(_ requests: [PauseRequest]) {
        let next = requests.contains(where: \.hold) ? requests : []
        guard !next.isEmpty else { return }
        plan = next
        holding = true
        failed = false
        do {
            if process == nil { try start() }
            guard let control else { return }
            let data = try PauseRequest.message(next)
            let ack = acks.register()
            writes.sync {
                try? control.write(contentsOf: data)
            }
            if ack.wait(timeout: .now() + .milliseconds(1200)) == .timedOut {
                acks.remove(ack)
            }
        } catch {
            failed = true
        }
    }

    private func start() throws {
        let child = Process(), input = Pipe(), output = Pipe()
        child.executableURL = Bundle.main.executableURL
        child.arguments = [PauseWorker.flag]
        child.standardInput = input
        child.standardOutput = output
        let writer = input.fileHandleForWriting
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        let acks = self.acks
        output.fileHandleForReading.readabilityHandler = { [weak self, weak child] handle in
            let available = handle.availableData
            guard let byte = available.last else { handle.readabilityHandler = nil; return }
            acks.signalAll()
            Task { @MainActor in
                guard let self, let child, self.process === child, self.holding else { return }
                self.failed = byte == 255
                self.count = byte == 255 ? 0 : Int(byte)
            }
        }
        child.terminationHandler = { [weak self] child in
            Task { @MainActor in
                guard let self, self.process === child else { return }
                let interrupted = self.holding
                self.stop()
                self.failed = interrupted
            }
        }
        try child.run()
        control = writer
        process = child
    }

    func stop() {
        plan = []
        acks.signalAll()

        let oldProcess = process
        if let writer = control {
            let clear = try? PauseRequest.message([])
            writes.sync {
                if let clear { try? writer.write(contentsOf: clear) }
                try? writer.close()
            }
        }
        control = nil
        process = nil
        if let oldProcess, oldProcess.isRunning {
            let deadline = ProcessInfo.processInfo.systemUptime + 0.8
            while oldProcess.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
                Thread.sleep(forTimeInterval: 0.03)
            }
            if oldProcess.isRunning {
                oldProcess.terminate()
            }
        }
        holding = false
        failed = false
        count = 0
    }
}
