import AppKit
import Combine
import RelayCore

@MainActor
final class ApplicationProtection: ObservableObject {
    @Published private(set) var rules: [ProtectionRule]
    @Published private(set) var states: [String: ProtectionRule.State] = [:]
    @Published private(set) var ports: [String: UInt16] = [:]
    @Published private(set) var quitCountdowns: [String: Int] = [:]
    @Published private(set) var diagnostic: (service: ProxyService, result: LeakCheck)?
    @Published private(set) var checking: ProxyService?
    @Published private(set) var aiMatrix: (service: ProxyService, entries: [AIRouteEntry])?
    @Published private(set) var checkingMatrix = false
    @Published private(set) var reputation: (service: ProxyService, report: IPReputationReport)?
    @Published private(set) var checkingReputation = false
    @Published private(set) var verified = Set<ProxyService>()
    private var diagnosticID: UUID?
    private var matrixID: UUID?
    private var reputationID: UUID?
    @Published var error: String?
    let pause = PauseSupervisor()
    private let applyPause: ([PauseRequest]) -> Void
    var changed: (() -> Void)?
    private let defaults: UserDefaults
    private let demo: Bool
    private var running = false
    private var proofs: [ProxyService: RouteProof] = [:]
    private var expiry: [ProxyService: Task<Void, Never>] = [:]
    private var quitTimers: [String: (id: UUID, task: Task<Void, Never>)] = [:]
    private var gateways: [String: (id: UUID, route: ProxyService, gateway: GuardGateway)] = [:]
    private var launchObserver: NSObjectProtocol?
    private var pauseFailureCancellable: AnyCancellable?

    init(demo: Bool, defaults: UserDefaults = .standard, applyPause: (([PauseRequest]) -> Void)? = nil) {
        self.defaults = defaults
        self.demo = demo
        self.applyPause = applyPause ?? pause.update
        if !demo, let data = defaults.data(forKey: ProtectionRule.storageKey) {
            do {
                let stored = try JSONDecoder().decode([ProtectionRule].self, from: data)
                guard Set(stored.map(\.id)).count == stored.count,
                      stored.allSatisfy({ !$0.id.isEmpty && $0.pins.allSatisfy({ (try? IPRule.parse($0)) != nil }) && $0.allowedCountries.allSatisfy(InputRules.countryCode) }) else {
                    throw RelayError("Некорректные правила")
                }
                rules = stored
            } catch {
                rules = []
                self.error = "Не удалось загрузить правила автопаузы. Защита приложений не запущена."
            }
        } else {
            rules = ProtectionRule.initial(legacyPause: !demo && defaults.bool(forKey: "pauseClaudeOnLoss"))
        }
        pauseFailureCancellable = pause.$failed.dropFirst().sink { [weak self] failed in
            guard let self, failed else { return }
            self.error = "Служба автопаузы завершилась или не смогла остановить процесс."
        }
        reconcile()
    }

    var enabled: Bool { rules.contains(where: \.enabled) }
    func monitors(_ service: ProxyService) -> Bool { rules.contains { $0.enabled && $0.service == service } }

    func save(_ rule: ProtectionRule) {
        guard rule.pins.allSatisfy({ (try? IPRule.parse($0)) != nil }),
              rule.allowedCountries.allSatisfy(InputRules.countryCode),
              !rule.id.isEmpty else { return }
        if let existing = rules.first(where: { $0.id == rule.id }), existing.outageAction != rule.outageAction {
            cancelQuitTimer(for: rule.id)
        }
        var result = rules
        if let index = result.firstIndex(where: { $0.id == rule.id }) { result[index] = rule }
        else { result.append(rule) }
        replace(result)
    }

    func remove(_ rule: ProtectionRule) { replace(rules.filter { $0.id != rule.id }) }

    private func replace(_ list: [ProtectionRule]) {
        guard !demo, rules != list else { return }
        do {
            defaults.set(try JSONEncoder().encode(list), forKey: ProtectionRule.storageKey)
            rules = list
            reconcile()
            changed?()
        } catch { self.error = "Не удалось сохранить правила." }
    }

    func start() {
        guard !demo else { return }
        running = true
        if defaults.data(forKey: ProtectionRule.storageKey) == nil, let data = try? JSONEncoder().encode(rules) {
            defaults.set(data, forKey: ProtectionRule.storageKey)
        }
        if launchObserver == nil {
            launchObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.running else { return }
                    let blocked = self.rules.filter { $0.enabled && self.states[$0.id] != .allowed }
                    if !blocked.isEmpty {
                        self.pause.flushHoldSynchronously(blocked.map {
                            PauseRequest(target: $0.target, hold: true, children: $0.includeChildren, holdOnCrash: $0.holdOnCrash)
                        })
                    }
                }
            }
        }
        if !enabled {
            var orphaned = PauseSet()
            orphaned.adoptStopped(PauseLeaseStore.loadAndClear(from: PauseLeaseStore.defaultURL))
            orphaned.release()
        }
        reconcile()
    }

    func stop() {
        running = false
        if let launchObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(launchObserver)
            self.launchObserver = nil
        }
        clearDiagnostic()
        expiry.values.forEach { $0.cancel() }
        expiry.removeAll()
        quitTimers.values.forEach { $0.task.cancel() }
        quitTimers.removeAll()
        quitCountdowns.removeAll()
        proofs.removeAll()
        reconcile()
        pause.stop()
        var orphaned = PauseSet()
        orphaned.adoptStopped(PauseLeaseStore.loadAndClear(from: PauseLeaseStore.defaultURL))
        orphaned.release()
    }

    func prepareForSleep() {
        guard running else { return }
        clearDiagnostic()
        expiry.values.forEach { $0.cancel() }
        expiry.removeAll()
        quitTimers.keys.forEach { cancelQuitTimer(for: $0) }
        proofs.removeAll()
        verified = []
        for entry in gateways.values {
            entry.gateway.revoke()
        }
        let next = Dictionary(uniqueKeysWithValues: rules.map { ($0.id, $0.evaluate(nil, at: .now)) })
        if next != states { states = next }
        let active = rules.filter(\.enabled)
        if !active.isEmpty {
            pause.flushHoldSynchronously(active.map {
                PauseRequest(target: $0.target, hold: true, children: $0.includeChildren, holdOnCrash: $0.holdOnCrash)
            })
        }
    }

    func invalidate(_ services: Set<ProxyService> = Set(ProxyService.allCases)) {
        if let route = checking ?? diagnostic?.service, services.contains(route) { clearDiagnostic() }
        for route in services {
            expiry.removeValue(forKey: route)?.cancel()
            proofs.removeValue(forKey: route)
        }
        reconcile()
    }

    func record(_ proof: RouteProof) {
        let route = proof.service
        if proof.verdict != .allowed, (checking ?? diagnostic?.service) == route { clearDiagnostic() }
        expiry.removeValue(forKey: route)?.cancel()
        proofs[route] = proof
        if running && proof.until > .now {
            expiry[route] = Task { [weak self] in
                do { try await Task.sleep(until: proof.until, clock: .continuous) } catch { return }
                guard !Task.isCancelled, self?.proofs[route]?.until == proof.until else { return }
                self?.invalidate([route])
            }
        }
        reconcile()
    }

    private func reconcile() {
        let now = ContinuousClock.now
        let validRoutes = Set(proofs.compactMap { $0.value.until > now && $0.value.verdict == .allowed ? $0.key : nil })
        if validRoutes != verified { verified = validRoutes }
        let next = Dictionary(uniqueKeysWithValues: rules.map { ($0.id, $0.evaluate(proofs[$0.service], at: now)) })
        if next != states { states = next }
        let active = running ? rules.filter(\.enabled) : []
        for (key, entry) in gateways where !active.contains(where: { $0.id == key && $0.service == entry.route }) {
            entry.gateway.revoke()
            entry.gateway.stop()
            gateways.removeValue(forKey: key)
            defaults.removeObject(forKey: AppBinding.key(key))
            ports.removeValue(forKey: key)
        }
        let activeIDs = Set(active.map(\.id))
        for key in quitTimers.keys where !activeIDs.contains(key) {
            cancelQuitTimer(for: key)
        }
        guard running else { return }
        for rule in active {
            if gateways[rule.id] == nil { startGateway(rule) }
            if next[rule.id] == .allowed, let until = proofs[rule.service]?.until {
                gateways[rule.id]?.gateway.allow(until: until)
                cancelQuitTimer(for: rule.id)
            } else {
                gateways[rule.id]?.gateway.revoke()
                scheduleQuitTimerIfNeeded(for: rule)
            }
        }
        applyPause(active.map {
            PauseRequest(target: $0.target, hold: next[$0.id] != .allowed, children: $0.includeChildren, holdOnCrash: $0.holdOnCrash)
        })
    }

    private func cancelQuitTimer(for ruleID: String) {
        quitTimers.removeValue(forKey: ruleID)?.task.cancel()
        if quitCountdowns[ruleID] != nil { quitCountdowns.removeValue(forKey: ruleID) }
    }

    private func scheduleQuitTimerIfNeeded(for rule: ProtectionRule) {
        guard let totalSeconds = rule.outageAction.quitSeconds, totalSeconds > 0 else {
            cancelQuitTimer(for: rule.id)
            return
        }
        guard quitTimers[rule.id] == nil else { return }
        quitCountdowns[rule.id] = totalSeconds
        let ruleID = rule.id
        let timerID = UUID()
        let task = Task { [weak self] in
            var remaining = totalSeconds
            while remaining > 0 {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, !Task.isCancelled, self.running,
                      self.quitTimers[ruleID]?.id == timerID,
                      let currentRule = self.rules.first(where: { $0.id == ruleID }),
                      currentRule.enabled, self.states[ruleID] != .allowed else { return }
                remaining -= 1
                self.quitCountdowns[ruleID] = remaining
            }
            guard let self, !Task.isCancelled, self.running,
                  self.quitTimers[ruleID]?.id == timerID,
                  let currentRule = self.rules.first(where: { $0.id == ruleID }),
                  currentRule.enabled, self.states[ruleID] != .allowed else { return }
            self.quitCountdowns.removeValue(forKey: ruleID)
            self.quitTimers.removeValue(forKey: ruleID)
            await self.terminateMatchedProcesses(for: currentRule)
        }
        quitTimers[ruleID] = (timerID, task)
    }

    private func terminateMatchedProcesses(for rule: ProtectionRule) async {
        // Kill stopped targets and their descendant subtrees directly with SIGKILL from SSTOP
        // so they never get a resumed window in which to send traffic after an outage timeout.
        await Task.detached(priority: .utility) {
            let rows = ProcessStamp.snapshot()
            let byPID = Dictionary(rows.map { ($0.id.pid, $0) }, uniquingKeysWith: { a, _ in a })
            let children = Dictionary(grouping: rows, by: \.parent)
            var matchedRoots: [(ProcessStamp, String?)] = []
            for row in rows {
                guard let path = row.id.executable else { continue }
                if PauseSet.match(row.id, path, [rule.target]) != nil {
                    matchedRoots.append((row.id, ProcessStamp.bundleRoot(path)))
                }
            }
            var toKill: [ProcessStamp] = []
            var seen = Set<ProcessStamp>()
            for (root, bundle) in matchedRoots {
                var queue = [root]
                while let stamp = queue.popLast() {
                    guard seen.insert(stamp).inserted, byPID[stamp.pid] != nil else { continue }
                    toKill.append(stamp)
                    if rule.includeChildren {
                        for child in children[stamp.pid] ?? [] {
                            if let childPath = child.id.executable, ProcessStamp.canFollow(childPath, from: bundle) {
                                queue.append(child.id)
                            }
                        }
                    }
                }
            }
            for stamp in toKill.reversed() {
                _ = stamp.signal(SIGKILL)
            }
        }.value
        if !rule.target.isCLI {
            for bundleID in [rule.id] + rule.target.alternateBundleIDs {
                for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) {
                    app.forceTerminate()
                }
            }
        }
    }

    private func clearDiagnostic() {
        checking = nil
        diagnostic = nil
        diagnosticID = nil
        checkingMatrix = false
        matrixID = nil
        aiMatrix = nil
        checkingReputation = false
        reputationID = nil
        reputation = nil
    }

    func diagnose(_ service: ProxyService, using guardModel: ClaudeGuard, serverTimezone: String? = nil) {
        guard running, checking == nil, verified.contains(service), let expected = proofs[service]?.address else { return }
        let port = service == .claude && guardModel.enabled ? guardModel.diagnosticPort : UInt16(service.port)
        guard let port else { return }
        let id = UUID()
        diagnosticID = id
        checking = service
        diagnostic = nil
        Task {
            let result = await LeakCheck.measure(expected: expected, gateway: port, service: service, serverTimezone: serverTimezone)
            guard diagnosticID == id else { return }
            if service == .claude { guardModel.acceptDiagnostic(result.route) }
            if result.route.verdict == .unknownIP { invalidate([service]) }
            checking = nil
            diagnostic = (service, result)
        }
    }

    func checkAIRoutes(_ service: ProxyService, using guardModel: ClaudeGuard) {
        guard running, !checkingMatrix, verified.contains(service), let expected = proofs[service]?.address else { return }
        let port = service == .claude && guardModel.enabled ? guardModel.diagnosticPort : UInt16(service.port)
        guard let port else { return }
        let id = UUID()
        matrixID = id
        checkingMatrix = true
        Task {
            let entries = await AIRouteMatrix.measureAll(expectedIP: expected, port: Int(port))
            guard self.matrixID == id, self.running else { return }
            checkingMatrix = false
            aiMatrix = (service, entries)
        }
    }

    func checkIPReputation(_ service: ProxyService, using guardModel: ClaudeGuard) {
        guard running, !checkingReputation, verified.contains(service), let expected = proofs[service]?.address else { return }
        let port = service == .claude && guardModel.enabled ? guardModel.diagnosticPort : UInt16(service.port)
        guard let port else { return }
        let id = UUID()
        reputationID = id
        checkingReputation = true
        Task {
            let report = await IPReputationChecker.check(ip: expected, port: Int(port))
            guard self.reputationID == id, self.running else { return }
            checkingReputation = false
            reputation = (service, report)
        }
    }

    private func startGateway(_ rule: ProtectionRule) {
        let token = UUID(), key = rule.id
        let gateway = GuardGateway(upstreamPort: UInt16(rule.service.port)) { [weak self] event in
            Task { @MainActor in
                guard let self, self.gateways[key]?.id == token else { return }
                switch event {
                case .ready(let port):
                    let binding = AppBinding(service: rule.service, endpoint: GuardEndpoint(port: port))
                    self.defaults.set(try? JSONEncoder().encode(binding), forKey: AppBinding.key(key))
                    self.ports[key] = port
                case .unavailable:
                    self.defaults.removeObject(forKey: AppBinding.key(key))
                    self.ports.removeValue(forKey: key)
                    self.gateways.removeValue(forKey: key)?.gateway.stop()
                    self.error = "Не удалось открыть локальный прокси для \(rule.target.name)."
                case .expired: self.reconcile()
                case .blocked: break
                }
            }
        }
        gateways[key] = (token, rule.service, gateway)
        gateway.start()
    }

    func open(_ rule: ProtectionRule, profiles: Profiles) async {
        guard running, rules.contains(rule), let port = ports[rule.id],
              rule.evaluate(proofs[rule.service]) == .allowed,
              let expected = profiles.active(for: rule.service)?.egressIP,
              let observed = proofs[rule.service]?.address, InputRules.sameIP(expected, observed) else {
            error = "Дождитесь проверки IP выбранного маршрута."
            return
        }
        guard let app = rule.target.application,
              await Task.detached(priority: .userInitiated, operation: { rule.target.trusted(at: app) }).value else {
            error = "Приложение не найдено или его подпись изменилась. Выберите приложение заново."
            return
        }
        guard running, rules.contains(rule), ports[rule.id] == port, rule.evaluate(proofs[rule.service]) == .allowed else {
            error = "Маршрут изменился во время проверки приложения."
            return
        }
        if ClientRouting.managed("egressProxyUrl", rule.id) as? String == ClientRouting.desktopURL,
           rule.service != .claude {
            error = "У приложения закреплён прокси профилем macOS. Сначала измените профиль или выберите маршрут Claude."
            return
        }
        guard NSRunningApplication.runningApplications(withBundleIdentifier: rule.id).isEmpty else {
            error = "Чтобы применить прокси, закройте \(rule.target.name) и запустите через правило."
            return
        }
        let frameworks = app.appendingPathComponent("Contents/Frameworks")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: frameworks.path)) ?? []
        let isChromiumOrElectron = names.contains(where: {
            $0 == "Electron Framework.framework" || ($0.hasSuffix(" Framework.framework") && $0.contains("Chrom"))
        })
        let coveredByClientRouting = rule.service == .claude &&
            [ClientRouting.desktop, ClientRouting.chrome, ClientRouting.safari].contains(rule.id)
        guard isChromiumOrElectron || coveredByClientRouting else {
            error = "\(rule.target.name) не использует Chromium/Electron и может игнорировать переменные прокси. Используйте автопаузу при ручном запуске."
            return
        }
        let proxy = "http://127.0.0.1:\(port)"
        let config = NSWorkspace.OpenConfiguration()
        config.environment = ClientLaunchConfig.environment(for: rule.service, proxyURL: proxy,
                                                            profiles: profiles, includeLocalhostBypass: false)
        if isChromiumOrElectron {
            config.arguments = ClientLaunchConfig.electronArguments(for: rule.service, proxyURL: proxy, profiles: profiles)
        }
        do { _ = try await NSWorkspace.shared.openApplication(at: app, configuration: config) }
        catch { self.error = "Не удалось запустить \(rule.target.name)." }
    }
}
