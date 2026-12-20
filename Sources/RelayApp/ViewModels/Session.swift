import AppKit
import SwiftUI
import Network
import UserNotifications
import ServiceManagement
import Combine
import OSLog
import RelayCore

enum ProtectionNotice: Equatable {
    case off, needsProfile, checking, unavailable, blocked

    init?(requested: Bool, routing: ClientProtection.RoutingState, gateway: ClaudeGuard.Status) {
        if !requested { self = .off; return }
        if gateway == .unavailable { self = .unavailable; return }
        switch routing {
        case .needsProfile, .conflictingPolicy: self = .needsProfile
        case .checking: self = .checking
        case .unavailable: self = .unavailable
        case .ready:
            if gateway == .allowed { return nil }
            self = gateway == .unknownIP || gateway == .unverified ? .blocked : .checking
        }
    }

    var title: String {
        switch self {
        case .off: return "Профиль защиты Claude выключен"
        case .needsProfile: return "Профиль защиты Claude не применён"
        case .checking: return "Проверяем защиту Claude"
        case .unavailable: return "Шлюз защиты Claude недоступен"
        case .blocked: return "Доступ к Claude заблокирован"
        }
    }

    var buttonTitle: String {
        switch self {
        case .off, .needsProfile: return "Настроить защиту"
        default: return "Подробнее"
        }
    }
}

enum Theme: String, CaseIterable, Identifiable {
    case system = "System", dark = "Dark", light = "Light"
    var id: Self { self }
    var title: String {
        switch self { case .system: return "Системное"; case .dark: return "Тёмное"; case .light: return "Светлое" }
    }

    var scheme: ColorScheme? { self == .system ? nil : self == .dark ? .dark : .light }
    var appearance: NSAppearance? { self == .system ? nil : NSAppearance(named: self == .dark ? .darkAqua : .aqua) }
}

@MainActor
final class Session: ObservableObject {
    let account = AccountConnection()
    let paths: Paths
    let store: ProfileStore
    let tunnel: TunnelController
    let power: ProxyPower
    let provisioner: Provisioner
    let claudeGuard: ClaudeGuard
    let applicationProtection: ApplicationProtection
    let isolationManager: IsolationManager
    lazy var extensionServer: LocalExtensionServer = LocalExtensionServer(demo: demo) { [weak self] in
        guard let self else {
            return .init(version: "2.5.0", guardEnabled: false, claudeAllowed: false, routes: [:], protectedDomains: ClientRouting.domains)
        }
        let claudeRuleBlocked = self.applicationProtection.rules.contains { rule in
            rule.enabled && rule.service == .claude && self.applicationProtection.states[rule.id] != .allowed
        }
        let guardOn = self.claudeGuard.enabled || self.applicationProtection.monitors(.claude)
        let claudeOK: Bool
        if self.claudeGuard.enabled {
            claudeOK = self.claudeGuard.status == .allowed && !claudeRuleBlocked
        } else {
            claudeOK = self.health(for: .claude) == .connected && !claudeRuleBlocked
        }
        let routeStates: [String: Bool] = [
            "claude": self.health(for: .claude) == .connected,
            "antigravity": self.health(for: .antigravity) == .connected,
            "bb": self.health(for: .bb) == .connected,
        ]
        return .init(version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.5.0",
                     guardEnabled: guardOn,
                     claudeAllowed: claudeOK,
                     routes: routeStates,
                     protectedDomains: self.profiles.privacy.protectedDomains,
                     account: self.account.companion)
    }
    let demo: Bool
    @Published var profiles = Profiles()
    @Published var snapshot: Snapshot?
    @Published var geminiSnapshot: Snapshot?
    @Published var bbSnapshot: Snapshot?
    @Published var activity: String?
    @Published private(set) var changing = Set<ProxyService>()
    @Published private(set) var history = RouteHistory()
    private var reconnecting: Bool { changing.contains(.claude) }
    @Published var refreshing = false
    @Published var error: String?
    @Published var detail: String?
    @Published var blocked = false
    @Published var checks: [String: String] = [:]
    @Published var theme: Theme = .system
    @Published var notify = false
    @Published var screenShareMode: Bool = false {
        didSet {
            if !demo { UserDefaults.standard.set(screenShareMode, forKey: "screenShareMode") }
        }
    }
    @Published var autoBackupEnabled: Bool = false {
        didSet {
            if !demo { UserDefaults.standard.set(autoBackupEnabled, forKey: "autoBackupEnabled") }
        }
    }
    @Published var backupIncludeConversations: Bool = false {
        didSet {
            if !demo { UserDefaults.standard.set(backupIncludeConversations, forKey: "backupIncludeConversations") }
        }
    }
    @Published private(set) var lastBackupSummary: BackupSummary?
    @Published private(set) var notificationAccess: UNAuthorizationStatus?
    @Published private(set) var suspended = false
    @Published var loginStatus = false
    @Published private(set) var protectionNotice: ProtectionNotice?
    private var protectionObserver: AnyCancellable?
    private var started = false
    private var shuttingDown = false
    private var routeEpoch = 0
    private struct Outage {
        let serverID: String
        let since: Date
        var notified = false
    }
    private var outages: [ProxyService: Outage] = [:]
    private let network = NWPathMonitor()
    private var networkAvailable = false
    private var failover = FailoverPolicy()
    private var geminiFailover = FailoverPolicy()
    private var bbFailover = FailoverPolicy()
    private var tunnelRecovery = TunnelRecoveryPolicy()
    private var geminiRecovery = TunnelRecoveryPolicy()
    private var bbRecovery = TunnelRecoveryPolicy()
    private var timer: Timer?
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var localeDetectionsInFlight: Set<String> = []
    private var localeRetryAfter: [String: ContinuousClock.Instant] = [:]
    var styleChanged: (() -> Void)?
    var statusChanged: (() -> Void)?

    init(paths: Paths = Paths(), demo: Bool = false) {
        self.paths = paths; self.demo = demo
        store = ProfileStore(paths); tunnel = TunnelController(store: store); provisioner = Provisioner(paths)
        power = ProxyPower(paths: paths)
        claudeGuard = ClaudeGuard(paths: paths, demo: demo)
        applicationProtection = ApplicationProtection(demo: demo)
        isolationManager = IsolationManager(paths: paths, demo: demo)
        claudeGuard.strictMonitoring = applicationProtection.monitors(.claude)
        claudeGuard.domainsProvider = { [weak self] in
            self?.profiles.privacy.protectedDomains ?? ClientRouting.domains
        }
        if demo {
            let a = Profile(id: "sample-a", name: "Франкфурт", host: "203.0.113.42", username: "admin",
                            egressIP: "203.0.113.42", services: [.claude, .antigravity],
                            locale: ServerLocale.from(countryCode: "DE", timezone: "Europe/Berlin"))
            let b = Profile(id: "sample-b", name: "Хельсинки", host: "198.51.100.24", username: "relay",
                            egressIP: "198.51.100.24", services: [.claude, .antigravity, .bb],
                            locale: ServerLocale.from(countryCode: "FI", timezone: "Europe/Helsinki"))
            let sg = Profile(id: "sample-sg", name: "Сингапур", host: "203.0.113.85", username: "relay",
                             egressIP: "203.0.113.85", services: [.antigravity, .bb],
                             locale: ServerLocale.from(countryCode: "SG", timezone: "Asia/Singapore"))
            let nl = Profile(id: "sample-nl", name: "Амстердам", host: "192.0.2.106", username: "relay",
                             egressIP: "192.0.2.106", services: [.antigravity, .bb],
                             locale: ServerLocale.from(countryCode: "NL", timezone: "Europe/Amsterdam"))
            profiles = Profiles(activeID: a.id, servers: [sg, a, b, nl], backupID: b.id,
                                geminiID: sg.id, geminiBackupID: nl.id, bbID: b.id, bbBackupID: sg.id)
            snapshot = Snapshot(agentRunning: true, listener: true,
                probe: Probe(proxyResponded: true, ip: a.egressIP, milliseconds: 126, detail: "HTTPS через локальный прокси"),
                routes: Routes(codeConfigured: true), health: .connected)
            geminiSnapshot = Snapshot(agentRunning: true, listener: true,
                probe: Probe(proxyResponded: true, ip: sg.egressIP, milliseconds: 132, detail: "HTTPS через локальный прокси"),
                routes: Routes(codeConfigured: true), health: .connected)
            bbSnapshot = Snapshot(agentRunning: true, listener: true,
                probe: Probe(proxyResponded: true, ip: b.egressIP, milliseconds: 98, detail: "HTTPS через локальный прокси"),
                routes: Routes(codeConfigured: true), health: .connected)
            for service in ProxyService.displayOrder.reversed() {
                guard var sample = snapshot(for: service), let id = profiles.activeID(for: service) else { continue }
                let base = sample.probe.milliseconds ?? 0
                for offset in [0, 3, 1, 4, -1, 2, 1, 5, 0, 2, 0, 1, 8, 3, 1, -2, 1, 4, 3, 0] {
                    sample.probe.milliseconds = base + offset
                    history.sample(service, snapshot: sample, serverID: id)
                }
            }
        } else {
            theme = Theme(rawValue: UserDefaults.standard.string(forKey: "theme") ?? "") ?? .dark
            notify = UserDefaults.standard.bool(forKey: "notify")
            screenShareMode = UserDefaults.standard.bool(forKey: "screenShareMode")
            autoBackupEnabled = UserDefaults.standard.bool(forKey: "autoBackupEnabled")
            backupIncludeConversations = UserDefaults.standard.bool(forKey: "backupIncludeConversations")
            loginStatus = SMAppService.mainApp.status == .enabled
            suspended = power.isSuspended
        }
        applicationProtection.changed = { [weak self] in
            guard let self, self.started else { return }
            self.claudeGuard.strictMonitoring = self.applicationProtection.monitors(.claude)
            self.scheduleMonitoring()
            self.statusChanged?()
            self.refresh()
        }
        claudeGuard.onDenied = { [weak self] in self?.applicationProtection.invalidate([.claude]) }
        claudeGuard.clients.requirementsChanged = { [weak self] in
            guard let self, self.started else { return }
            if self.claudeGuard.enabled { self.claudeGuard.startIfEnabled() } else { self.claudeGuard.stop() }
            self.invalidateGuardRoute()
            self.scheduleMonitoring()
            self.refresh()
        }
        claudeGuard.onStart = { [weak self] in
            self?.invalidateGuardRoute()
            self?.refresh()
        }
        let clients = claudeGuard.clients
        protectionObserver = clients.$requested.combineLatest(clients.$routingState, claudeGuard.$status)
            .map(ProtectionNotice.init)
            .removeDuplicates()
            .sink { [weak self] notice in
                guard let self else { return }
                if self.started, self.profiles.active != nil, notice != .checking {
                    self.history.record(notice == nil ? .protection : .warning,
                                        notice?.title ?? "Защита Claude включена", for: .claude)
                }
                self.protectionNotice = notice
                self.statusChanged?()
            }
    }

    var health: Health {
        if changing.contains(.claude) { return .reconnecting }
        if suspended { return .paused }
        return snapshot?.health ?? (blocked ? .degraded : .checking)
    }
    var geminiHealth: Health {
        if changing.contains(.antigravity) { return .reconnecting }
        if suspended { return .paused }
        return geminiSnapshot?.health ?? .checking
    }
    var bbHealth: Health {
        if changing.contains(.bb) { return .reconnecting }
        if suspended { return .paused }
        return bbSnapshot?.health ?? .checking
    }
    func health(for service: ProxyService) -> Health {
        switch service {
        case .claude: return health
        case .antigravity: return geminiHealth
        case .bb: return bbHealth
        }
    }
    func snapshot(for service: ProxyService) -> Snapshot? {
        switch service {
        case .claude: return snapshot
        case .antigravity: return geminiSnapshot
        case .bb: return bbSnapshot
        }
    }
    var overallHealth: Health {
        if !changing.isEmpty { return .reconnecting }
        if suspended { return .paused }
        if blocked { return .degraded }
        var activeStates: [Health] = []
        if profiles.active != nil { activeStates.append(health) }
        if profiles.gemini != nil { activeStates.append(geminiHealth) }
        if profiles.bb != nil { activeStates.append(bbHealth) }
        guard !activeStates.isEmpty else { return snapshot?.health ?? .idle }
        for state: Health in [.disconnected, .degraded, .reconnecting, .checking, .connected] {
            if activeStates.contains(state) { return state }
        }
        return .idle
    }

    func start() {
        guard !demo else { statusChanged?(); return }
        guard activity == nil else { return }
        error = nil; activity = "Загружаем профили"
        Task {
            do {
                let store = self.store, tunnel = self.tunnel, power = self.power
                let newInstall = !FileManager.default.fileExists(atPath: store.paths.db.path)
                profiles = try await Task.detached(priority: .utility) {
                    try tunnel.recover()
                    return try store.load()
                }.value
                blocked = false
                started = true
                suspended = power.isSuspended
                if suspended {
                    do { try await Task.detached(priority: .utility) { try power.enforceSuspension() }.value }
                    catch { self.error = error.localizedDescription }
                }
                if newInstall && profiles.legacyTunnel == true {
                    detail = "Импортировали действующий прокси. Настройки SSH и PAC сохранены."
                }
                if timer == nil {
                    network.pathUpdateHandler = { [weak self] path in
                        let available = path.status == .satisfied
                        Task { @MainActor in
                            guard let self else { return }
                            if self.networkAvailable != available {
                                self.resetNetworkChecks()
                                self.isolationManager.invalidate()
                                // Discard any monitor result started while the network was offline.
                                if available { self.routeEpoch += 1 }
                            }
                            self.networkAvailable = available
                            RelayLog.lifecycle.notice("Network path updated; online=\(available)")
                            if !available || self.applicationProtection.enabled {
                                self.applicationProtection.invalidate()
                                self.isolationManager.invalidate()
                                self.routeEpoch += 1
                            }
                            if !available || self.claudeGuard.watchesPath {
                                self.invalidateGuardRoute()
                            }
                            self.refresh()
                        }
                    }
                    network.start(queue: DispatchQueue(label: "app.relaydesk.network"))
                    sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification,
                        object: nil, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated {
                            guard let self else { return }
                            self.routeEpoch += 1
                            self.resetNetworkChecks()
                            self.invalidateGuardRoute()
                            self.applicationProtection.prepareForSleep()
                            self.isolationManager.invalidate()
                            RelayLog.lifecycle.notice("Mac entering sleep; protection gateways revoked and processes paused")
                        }
                    }
                    wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                        object: nil, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated {
                            self?.resetNetworkChecks()
                            self?.applicationProtection.invalidate()
                            self?.isolationManager.invalidate()
                            self?.invalidateGuardRoute()
                            self?.account.refresh()
                            self?.refresh()
                        }
                    }
                    scheduleMonitoring()
                    applicationProtection.start()
                    isolationManager.start()
                    claudeGuard.startIfEnabled()
                    extensionServer.start()
                    runAutoBackupIfDue()
                }
            } catch { self.error = error.localizedDescription; blocked = true }
            activity = nil
            if started && !blocked { account.start(self) }
            statusChanged?()
            refreshNotificationAccess()
            refresh()
        }
    }

    private func resetNetworkChecks() {
        failover = FailoverPolicy()
        geminiFailover = FailoverPolicy()
        bbFailover = FailoverPolicy()
        tunnelRecovery.clearFailure()
        geminiRecovery.clearFailure()
        bbRecovery.clearFailure()
    }

    func refresh() {
        guard !demo, started, !refreshing, !blocked, !suspended, !shuttingDown else { return }
        refreshing = true
        let db = profiles, paths = self.paths
        let epoch = routeEpoch
        let probeStart = ContinuousClock.now
        Task {
            // Release the old poll before starting its replacement, including after wake.
            var retry = false
            defer {
                refreshing = false
                if retry { refresh() }
            }
            // Consume each route as soon as its own probe finishes. A slow or
            // changing service must not defer protection on the other routes.
            let measuring = ProxyService.allCases.filter { !changing.contains($0) && ($0 == .claude || db.active(for: $0) != nil) }
            let traceIP = db.active?.egressIP.flatMap { ip in
                networkAvailable && claudeGuard.needsTrace(for: ip, at: probeStart) ? ip : nil
            }
            await withTaskGroup(of: (ProxyService, Snapshot, RouteTrace?).self) { group in
                for service in measuring {
                    group.addTask(priority: .utility) {
                        let sample = Monitor.measure(service, profiles: db, paths: paths)
                        var trace: RouteTrace?
                        if service == .claude, let traceIP, !Task.isCancelled,
                           GuardVerdict.check(sample, expectedIP: traceIP) == .allowed {
                            trace = await RouteTrace.measure(expected: traceIP)
                        }
                        return (service, sample, trace)
                    }
                }
                for await (service, sample, trace) in group {
                    guard db == profiles, epoch == routeEpoch, !suspended, !shuttingDown else {
                        group.cancelAll()
                        retry = true
                        continue
                    }
                    guard !changing.contains(service) else { continue }
                    logTransition(service: service, previous: snapshot(for: service), current: sample)
                    var permitted = networkAvailable
                    switch service {
                    case .claude:
                        snapshot = sample
                        claudeGuard.update(with: sample, profiles: db, collectedSince: probeStart,
                                           online: networkAvailable, trace: trace)
                        if claudeGuard.enabled && claudeGuard.status != .allowed { permitted = false }
                    case .antigravity: geminiSnapshot = sample
                    case .bb: bbSnapshot = sample
                    }
                    let activeProfile = db.active(for: service)
                    let proof = RouteProof(service, snapshot: sample,
                        expected: activeProfile?.egressIP, online: permitted,
                        since: probeStart, countryCode: activeProfile?.locale?.countryCode)
                    applicationProtection.record(proof)
                    isolationManager.updateProof(proof)
                    statusChanged?()
                }
            }
            guard db == profiles, epoch == routeEpoch, !suspended, !shuttingDown else {
                retry = true
                return
            }
            evaluateNotifications()
            if measuring.contains(.claude), let snapshot { checkRecovery(after: snapshot) }
            if measuring.contains(.antigravity), let geminiSnapshot { checkGeminiRecovery(after: geminiSnapshot) }
            if measuring.contains(.bb), let bbSnapshot { checkBBRecovery(after: bbSnapshot) }
            ensureServerLocales(measuring.map { ($0, snapshot(for: $0)) })
        }
    }

    private func ensureServerLocales(_ measurements: [(ProxyService, Snapshot?)]) {
        guard !demo, !suspended, activity == nil else { return }
        let now = ContinuousClock.now
        for (service, snap) in measurements {
            guard snap?.health == .connected,
                  let active = profiles.active(for: service),
                  active.locale == nil,
                  !localeDetectionsInFlight.contains(active.id) else { continue }
            if let retryAt = localeRetryAfter[active.id], now < retryAt { continue }
            localeDetectionsInFlight.insert(active.id)
            localeRetryAfter[active.id] = now.advanced(by: .seconds(600))
            let serverID = active.id
            let expectedIP = active.egressIP
            let expectedHost = active.host
            let port = service.port
            Task {
                let detected = await Task.detached(priority: .utility) {
                    ServerLocaleDetector.detect(port: port, timeout: 6)
                }.value
                self.localeDetectionsInFlight.remove(serverID)
                guard let detected, !self.demo, !self.shuttingDown, self.activity == nil,
                      let idx = self.profiles.servers.firstIndex(where: { $0.id == serverID }),
                      self.profiles.servers[idx].locale == nil,
                      self.profiles.servers[idx].host == expectedHost,
                      self.profiles.servers[idx].egressIP == expectedIP else {
                    self.localeRetryAfter[serverID] = ContinuousClock.now.advanced(by: .seconds(90))
                    return
                }
                self.localeRetryAfter.removeValue(forKey: serverID)
                var updated = self.profiles
                updated.servers[idx].locale = detected
                guard updated.valid else { return }
                let store = self.store
                try? await Task.detached(priority: .utility) { try store.save(updated) }.value
                if let currentIdx = self.profiles.servers.firstIndex(where: { $0.id == serverID }),
                   self.profiles.servers[currentIdx].locale == nil {
                    self.profiles.servers[currentIdx].locale = detected
                }
            }
        }
    }

    private func logTransition(service: ProxyService, previous: Snapshot?, current: Snapshot) {
        guard !changing.contains(service), let id = profiles.activeID(for: service) else { return }
        history.sample(service, snapshot: current, serverID: id)
        let label = service.title
        guard previous?.health != current.health || previous?.probe.detail != current.probe.detail ||
              previous?.probe.proxyResponded != current.probe.proxyResponded ||
              previous?.agentRunning != current.agentRunning || previous?.listener != current.listener else { return }
        let hasIP = current.probe.ip != nil
        RelayLog.lifecycle.notice("\(label, privacy: .public) health=\(current.health.rawValue, privacy: .public) ssh=\(current.agentRunning) listener=\(current.listener) connect=\(current.probe.proxyResponded) ipReceived=\(hasIP) · \(current.probe.detail, privacy: .public)")
    }

    private func scheduleMonitoring() {
        timer?.invalidate()
        let guarding = claudeGuard.enabled || applicationProtection.enabled
        let interval: TimeInterval = guarding ? 5 : 15
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        timer?.tolerance = guarding ? 0.5 : 2
    }

    func setClaudeGuard(_ value: Bool) {
        guard !demo, started else { return }
        claudeGuard.setEnabled(value)
        invalidateGuardRoute()
        scheduleMonitoring()
        refresh()
    }

    private func invalidateGuardRoute() {
        routeEpoch += 1
        claudeGuard.revoke()
    }

    func change(_ proposed: Profiles, success: String, allowWhileSuspended: Bool = false) async throws {
        guard !demo else { throw RelayError("В тестовом режиме используются демонстрационные профили.") }
        guard !suspended || allowWhileSuspended else { throw RelayError("Сначала включите прокси.") }
        var to = proposed
        for service in ProxyService.allCases {
            if let id = to.backupID(for: service), !to.availableBackups(for: service).contains(where: { $0.id == id }) {
                to.setBackupID(nil, for: service)
            }
        }
        let from = profiles, tunnel = self.tunnel
        guard !blocked, from.valid, to.valid else { throw RelayError("Профили недоступны.") }
        let changed = Self.changedServices(from: from, to: to)
        for server in to.servers {
            if let old = from.servers.first(where: { $0.id == server.id }),
               old.host != server.host || old.egressIP != server.egressIP || old.upstream != server.upstream {
                localeRetryAfter.removeValue(forKey: server.id)
            }
        }
        if suspended {
            let destination = to
            try await Task.detached(priority: .utility) { try tunnel.updateStoppedPlists(from: from, to: destination) }.value
            profiles = to
            detail = success
            statusChanged?()
            return
        }
        beginChanging(changed)
        defer { finishChanging() }
        let destination = to
        let saved = try await Task.detached(priority: .utility) { try tunnel.change(from: from, to: destination) }.value
        profiles = saved
        detail = success
        for service in ProxyService.allCases {
            if changed.contains(service) {
                history.record(.change, "\(service.title) · маршрут изменён", for: service)
            } else if from.backupID(for: service) != to.backupID(for: service) {
                history.record(.change, "\(service.title) · резерв изменён", for: service)
            }
        }
    }

    func selecting(_ server: Profile, for service: ProxyService) -> Profiles {
        var next = profiles
        next.setActiveID(server.id, for: service)
        if profiles.backupID(for: service) == server.id {
            next.setBackupID(profiles.activeID(for: service), for: service)
        }
        return next
    }

    func select(_ server: Profile, for service: ProxyService) {
        guard available, server.supports(service), profiles.servers.contains(server),
              profiles.activeID(for: service) != server.id else { return }
        let next = selecting(server, for: service)
        perform("Подключаем \(server.name) для \(service.title)") {
            try await self.change(next, success: "«\(server.name)» подключён для \(service.title).")
        }
    }

    func setBackup(_ id: String?, for service: ProxyService = .claude) {
        guard id != profiles.backupID(for: service) else { return }
        guard id == nil || profiles.availableBackups(for: service).contains(where: { $0.id == id }) else { return }
        var next = profiles
        next.setBackupID(id, for: service)
        let title = service == .claude ? "резервное подключение" : "резерв \(service.title)"
        perform("Сохраняем \(title)") {
            let msg: String
            if service == .claude {
                msg = id == nil ? "Автопереключение выключено." : "Резервный VPS сохранён."
            } else {
                msg = id == nil ? "Резерв \(service.title) выключен." : "Резерв \(service.title) сохранён."
            }
            try await self.change(next, success: msg)
            switch service {
            case .claude: self.failover = FailoverPolicy()
            case .antigravity: self.geminiFailover = FailoverPolicy()
            case .bb: self.bbFailover = FailoverPolicy()
            }
        }
    }

    func setGeminiBackup(_ id: String?) { setBackup(id, for: .antigravity) }
    func setBBBackup(_ id: String?) { setBackup(id, for: .bb) }

    private func checkRecovery(after result: Snapshot) {
        // Keep observing all routes even while a different service is recovering.
        let canStart = activity == nil
        let now = ProcessInfo.processInfo.systemUptime
        if let backup = failover.candidate(in: profiles, after: result, at: now,
                                           networkAvailable: networkAvailable, allowAttempt: canStart) {
            var next = profiles
            next.activeID = backup.id
            perform("Проверяем резервный VPS") {
                try await self.change(next, success: "Подключились к резервному VPS «\(backup.name)».")
                if self.notify && (self.notificationAccess == .authorized || self.notificationAccess == .provisional) {
                    self.sendNotification("Подключён резервный VPS", "RelayDesk переключил прокси после длительного сбоя.")
                }
            }
            return
        }
        if tunnelRecovery.shouldAttempt(for: profiles.active, after: result, at: now,
                                        networkAvailable: networkAvailable, allowAttempt: canStart) {
            recoverStalledTunnel(for: .claude)
        }
    }

    private func checkGeminiRecovery(after result: Snapshot) {
        checkSecondaryRecovery(service: .antigravity, after: result, failover: &geminiFailover, recovery: &geminiRecovery)
    }

    private func checkBBRecovery(after result: Snapshot) {
        checkSecondaryRecovery(service: .bb, after: result, failover: &bbFailover, recovery: &bbRecovery)
    }

    private func checkSecondaryRecovery(service: ProxyService, after result: Snapshot,
                                        failover: inout FailoverPolicy,
                                        recovery: inout TunnelRecoveryPolicy) {
        guard service != .claude else { return }
        let canStart = activity == nil
        let now = ProcessInfo.processInfo.systemUptime
        if let backup = failover.candidate(in: profiles, after: result, at: now,
                                           networkAvailable: networkAvailable, service: service, allowAttempt: canStart) {
            var next = profiles
            next.setActiveID(backup.id, for: service)
            perform("Проверяем резерв \(service.title)") {
                try await self.change(next, success: "\(service.title) переключён на резерв «\(backup.name)».")
            }
            return
        }
        if recovery.shouldAttempt(for: profiles.active(for: service), after: result, at: now,
                                  networkAvailable: networkAvailable, allowAttempt: canStart) {
            recoverStalledTunnel(for: service)
        }
    }

    private func recoverStalledTunnel(for service: ProxyService) {
        let db = profiles, epoch = routeEpoch, tunnel = self.tunnel
        perform("Восстанавливаем туннель \(service.title)") {
            RelayLog.lifecycle.notice("Automatic \(service.title, privacy: .public) tunnel recovery started")
            var stage = "preflight"
            do {
                let stillStalled = try await Task.detached(priority: .utility) {
                    try tunnel.prepareRecovery(db, for: service)
                }.value
                guard stillStalled, self.networkAvailable, self.routeEpoch == epoch, self.profiles == db,
                      let latest = self.snapshot(for: service), TunnelRecoveryPolicy.needsRecovery(latest) else {
                    RelayLog.lifecycle.notice("Automatic \(service.title, privacy: .public) tunnel recovery cancelled after recheck")
                    return
                }

                stage = "restart"
                try await self.restart(service, profiles: db)
                self.detail = "Туннель \(service.title) восстановлен. Исходящий IP подтверждён."
                RelayLog.lifecycle.notice("Automatic \(service.title, privacy: .public) tunnel recovery verified the active egress")
            } catch {
                RelayLog.lifecycle.error("Automatic \(service.title, privacy: .public) tunnel recovery failed at \(stage, privacy: .public)")
                throw RelayError("Восстановление туннеля \(service.title): \(error.localizedDescription)")
            }
        }
    }

    func remove(_ server: Profile, replacement: Profile?) {
        guard server.account == nil else { return }
        var next = profiles
        next.servers.removeAll { $0.id == server.id }
        for service in ProxyService.allCases {
            if next.activeID(for: service) == server.id {
                let candidate = replacement?.supports(service) == true ? replacement?.id : nil
                next.setActiveID(candidate, for: service)
            }
            if next.backupID(for: service) == server.id {
                next.setBackupID(nil, for: service)
            }
        }
        perform("Удаляем «\(server.name)»") {
            try await self.change(next, success: "Сервер «\(server.name)» удалён с этого Mac.")
            UpstreamSecretStore.remove(for: server.id, paths: self.paths)
        }
    }

    func test(_ server: Profile) {
        guard !demo else { return }
        perform("Проверяем «\(server.name)»") {
            do {
                let check = self.provisioner
                let (r, detectedLocale) = try await Task.detached(priority: .utility) {
                    try check.detectLocale(server)
                }.value
                var suffix = ""
                if let detectedLocale {
                    if let idx = self.profiles.servers.firstIndex(where: { $0.id == server.id }),
                       self.profiles.servers[idx].locale == nil {
                        var updated = self.profiles
                        updated.servers[idx].locale = detectedLocale
                        if updated.valid {
                            let store = self.store
                            try? await Task.detached(priority: .utility) { try store.save(updated) }.value
                            self.profiles = updated
                        }
                    }
                    if let summary = detectedLocale.summary {
                        suffix = " · \(summary)"
                    }
                }
                self.checks[server.id] = "Проверен · \(r.ip ?? "—") · \(r.milliseconds ?? 0) мс\(suffix)"
            } catch {
                self.checks[server.id] = error.localizedDescription
                throw error
            }
        }
    }

    private func beginChanging(_ routes: Set<ProxyService>) {
        guard !routes.isEmpty else { return }
        applicationProtection.invalidate(routes)
        isolationManager.invalidate(routes)
        if routes.contains(.claude) { invalidateGuardRoute() } else { routeEpoch += 1 }
        changing = routes
        for service in routes {
            history.reset(service)
            switch service {
            case .claude: snapshot = nil
            case .antigravity: geminiSnapshot = nil
            case .bb: bbSnapshot = nil
            }
        }
        statusChanged?()
    }

    private func finishChanging() {
        guard !changing.isEmpty else { return }
        routeEpoch += 1
        changing = []
        statusChanged?()
    }

    private func restart(_ service: ProxyService, profiles db: Profiles) async throws {
        let tunnel = self.tunnel
        beginChanging([service])
        defer { finishChanging() }
        history.record(.checking, "\(service.title) · перезапуск SSH", for: service)
        try await Task.detached(priority: .utility) {
            switch service {
            case .claude: try tunnel.reconnect(db, verifyEgress: true)
            case .antigravity: try tunnel.reconnectGemini(db, verifyEgress: true)
            case .bb: try tunnel.reconnectBB(db, verifyEgress: true)
            }
        }.value
    }

    func restartRoute(_ service: ProxyService) {
        guard available, !demo, let server = profiles.active(for: service) else { return }
        let db = profiles, provisioner = self.provisioner, epoch = routeEpoch
        perform("Проверяем SSH для \(service.title)") {
            try await Task.detached(priority: .utility) { try provisioner.test(server).require(server.egressIP) }.value
            guard self.profiles == db, self.routeEpoch == epoch, self.networkAvailable else {
                throw RelayError("Подключение изменилось. Проверьте маршрут ещё раз.")
            }
            try await self.restart(service, profiles: db)
            self.detail = "\(service.title) · туннель перезапущен, IP проверен."
        }
    }

    func setPower(_ enabled: Bool) {
        guard !demo, enabled == suspended, enabled || !assigned.isEmpty else { return }
        let power = self.power, db = profiles
        perform(enabled ? "Включаем прокси" : "Выключаем прокси") {
            self.beginChanging(Set(ProxyService.allCases))
            self.resetNetworkChecks()
            self.outages.removeAll()
            defer {
                self.suspended = power.isSuspended
                self.finishChanging()
            }
            try await Task.detached(priority: .utility) {
                if enabled { try power.resume(db) } else { try power.suspend(db) }
            }.value
            guard power.isSuspended != enabled else {
                throw RelayError("Не удалось изменить состояние прокси. Проверьте службы SSH.")
            }
            self.history.record(.power, enabled ? "Прокси включён" : "Прокси выключен")
        }
    }

    func stop() {
        account.stop()
        // A preview never starts services and must not clear another instance's files or pause leases.
        guard !demo else { return }
        timer?.invalidate()
        timer = nil
        network.cancel()
        if let sleepObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver)
            self.sleepObserver = nil
        }
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        extensionServer.stop()
        isolationManager.stop()
        applicationProtection.stop()
        claudeGuard.stop()
    }

    func powerOffAndQuit() {
        guard activity == nil else { return }
        if demo { NSApp.terminate(nil); return }
        error = nil
        activity = "Выключаем прокси"
        shuttingDown = true
        applicationProtection.invalidate()
        isolationManager.stop()
        invalidateGuardRoute()
        let power = self.power, profiles = self.profiles
        Task {
            do {
                try await Task.detached(priority: .utility) { try power.suspend(profiles) }.value
                suspended = power.isSuspended
                activity = nil
                NSApp.terminate(nil)
            } catch {
                self.error = error.localizedDescription
                suspended = power.isSuspended
                shuttingDown = false
                activity = nil
                statusChanged?()
                refresh()
            }
        }
    }

    func configureCode() {
        perform("Сохраняем настройки Claude Code") {
            let paths = self.paths
            try await Task.detached(priority: .utility) { try Routing.configureCode(paths) }.value
            self.detail = "Настройки сохранены. Перезапустите Claude Code."
        }
    }

    func testAPI() {
        perform("Проверяем API Claude") {
            try await Task.detached(priority: .utility) { try Routing.checkAnthropic() }.value
            self.detail = "API ответил через прокси. Учётная запись и запущенные сессии Claude не проверялись."
        }
    }

    func copyDiagnostics() -> Bool {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.4.0"
        let text = DiagnosticReport.text(version: version, health: overallHealth, profiles: profiles, snapshot: snapshot,
                                         geminiSnapshot: geminiSnapshot, bbSnapshot: bbSnapshot)
        NSPasteboard.general.clearContents()
        let written = NSPasteboard.general.setString(text, forType: .string)
        if !written { error = "Не удалось скопировать диагностику." }
        return written
    }

    func perform(_ title: String, work: @escaping @MainActor () async throws -> Void) {
        guard activity == nil, !blocked else { return }
        error = nil; detail = nil; activity = title
        Task {
            do { try await work() } catch {
                self.error = error.localizedDescription
                self.history.record(.warning, "Не удалось выполнить операцию")
            }
            activity = nil; refresh()
        }
    }

    func setTheme(_ selection: Theme) {
        theme = selection
        if !demo { UserDefaults.standard.set(selection.rawValue, forKey: "theme") }
        styleChanged?()
    }

    func setLogin(_ value: Bool) {
        guard !demo else { return }
        do {
            let login = SMAppService.mainApp
            if value { try login.register() } else { try login.unregister() }
            loginStatus = login.status == .enabled
            if login.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        } catch { self.error = error.localizedDescription }
    }

    func setNotifications(_ value: Bool) {
        guard !demo else { return }
        notify = value
        UserDefaults.standard.set(value, forKey: "notify")
        if value {
            Task {
                let center = UNUserNotificationCenter.current()
                if await center.notificationSettings().authorizationStatus == .notDetermined {
                    do { _ = try await center.requestAuthorization(options: [.alert]) }
                    catch { self.error = "Не удалось запросить разрешение macOS на уведомления." }
                }
                notificationAccess = await center.notificationSettings().authorizationStatus
            }
        } else {
            outages.removeAll()
        }
    }

    func refreshNotificationAccess() {
        guard !demo else { return }
        Task { notificationAccess = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus }
    }

    func openNotificationSettings() {
        let workspace = NSWorkspace.shared
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension"),
           workspace.open(url) { return }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.notifications"),
           workspace.open(url) { return }
        error = "Откройте «Системные настройки» → «Уведомления» → RelayDesk."
    }

    func openBrowser() {
        guard !demo, health == .connected || claudeGuard.enabled else { return }
        guard let chrome = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome") else {
            error = "Google Chrome не установлен. Можно вручную указать HTTP- и HTTPS-прокси в Firefox: 127.0.0.1:18889."
            return
        }
        perform("Открываем Chrome") {
            let protected = self.claudeGuard.enabled
            let proxy = protected ? try await self.claudeGuard.browserProxy() : Ports.proxy
            guard self.claudeGuard.enabled == protected else { return }

            let folder = protected ? "Protected Proxy Browser" : "Proxy Browser"
            let config = NSWorkspace.OpenConfiguration()
            config.createsNewApplicationInstance = true
            config.environment = ClientLaunchConfig.environment(for: .claude, proxyURL: proxy,
                                                                profiles: self.profiles, includeLocalhostBypass: true)
            let startURL = protected ? "https://claude.ai/" : (self.screenShareMode ? "about:blank" : Ports.egressURL)
            let extra = ["--user-data-dir=\(self.paths.root.appendingPathComponent(folder).path)",
                         "--no-first-run", "--no-default-browser-check",
                         startURL]
            config.arguments = ClientLaunchConfig.electronArguments(for: .claude, proxyURL: proxy,
                                                                    profiles: self.profiles, extraArguments: extra)
            _ = try await NSWorkspace.shared.openApplication(at: chrome, configuration: config)
        }
    }

    func openClaude() {
        guard !demo, !suspended else { return }
        perform("Открываем Claude через прокси") {
            let proxy = self.claudeGuard.enabled ? try await self.claudeGuard.desktopProxy() : nil
            try await ProtectedGemini.openClaude(proxyOverride: proxy)
            self.history.record(.launch, "Claude · запрос на запуск отправлен", for: .claude)
        }
    }

    func recordBackupSummary(_ summary: BackupSummary) {
        lastBackupSummary = summary
        if !demo { UserDefaults.standard.set(summary.finishedAt.timeIntervalSince1970, forKey: "lastAIBackupTimestamp") }
    }

    private static let autoBackupQueue = DispatchQueue(label: "app.relaydesk.autobackup", qos: .background)

    private func runAutoBackupIfDue() {
        guard !demo, autoBackupEnabled else { return }
        let last = UserDefaults.standard.double(forKey: "lastAIBackupTimestamp")
        let due = last == 0 || Date().timeIntervalSince1970 - last >= 24 * 3600
        guard due else { return }
        let work = DispatchWorkItem(qos: .background, flags: .enforceQoS) { [weak self] in
            guard let summary = try? AIBackupManager.runBackup(options: .configsAndSkillsOnly) else { return }
            Task { @MainActor [weak self] in
                self?.recordBackupSummary(summary)
            }
        }
        Self.autoBackupQueue.asyncAfter(deadline: .now() + 15, execute: work)
    }

    func updatePrivacy(_ transform: @escaping (inout PrivacySettings) -> Void) {
        let previousDomains = profiles.privacy.protectedDomains
        var next = profiles
        transform(&next.privacy)
        guard next.valid else {
            error = "Некорректное значение настроек окружения."
            return
        }
        error = nil
        profiles = next
        guard !demo else { return }
        let domainsChanged = next.privacy.protectedDomains != previousDomains
        let store = self.store
        Task {
            do {
                try await Task.detached(priority: .utility) { try store.save(next) }.value
                if domainsChanged {
                    await self.claudeGuard.reloadRouterIfNeeded()
                }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func openAntigravity() {
        guard !demo, !suspended else { return }
        perform("Открываем Antigravity через прокси") {
            try await ProtectedGemini.openDesktop()
            self.history.record(.launch, "Antigravity · запрос на запуск отправлен", for: .antigravity)
        }
    }

    func openBB() {
        guard !demo, !suspended else { return }
        perform("Открываем BB через прокси") {
            try await ProtectedGemini.openBB()
            self.history.record(.launch, "BB · запрос на запуск отправлен", for: .bb)
        }
    }

    private func evaluateNotifications() {
        guard notify, notificationAccess == .authorized || notificationAccess == .provisional else { return }
        for notice in outageNotices(at: Date()) {
            switch notice {
            case .unavailable(let service):
                sendNotification("Сбой подключения \(service.title)", "Откройте RelayDesk, чтобы проверить активный VPS.", for: service)
            case .recovered(let service):
                sendNotification("Подключение \(service.title) восстановлено", "Исходящий IP активного VPS снова подтверждён.", for: service)
            }
        }
    }

    enum OutageNotice: Equatable {
        case unavailable(ProxyService), recovered(ProxyService)
    }

    func outageNotices(at now: Date) -> [OutageNotice] {
        var notices: [OutageNotice] = []
        for service in ProxyService.allCases {
            if changing.contains(service) { continue }
            guard let id = profiles.activeID(for: service) else {
                outages[service] = nil
                continue
            }
            if outages[service]?.serverID != id { outages[service] = nil }
            switch health(for: service) {
            case .connected:
                if outages[service]?.notified == true { notices.append(.recovered(service)) }
                outages[service] = nil
            case .disconnected, .degraded, .reconnecting:
                var outage = outages[service] ?? Outage(serverID: id, since: now)
                if !outage.notified, now.timeIntervalSince(outage.since) >= 60 {
                    outage.notified = true
                    notices.append(.unavailable(service))
                }
                outages[service] = outage
            default: outages[service] = nil
            }
        }
        return notices
    }
    private func sendNotification(_ title: String, _ body: String, for service: ProxyService = .claude) {
        let c = UNMutableNotificationContent()
        c.title = title; c.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "proxy-health-\(service.id)", content: c, trigger: nil))
    }
}

struct Connection: Equatable {
    let host: String; let user: String; let port: Int; let pin: String?; let key: String?; let egress: String?; let upstream: UpstreamConfig?
    init(_ p: Profile) {
        host = p.host; user = p.username; port = p.sshPort; pin = p.hostPin
        key = p.identityFile; egress = p.egressIP; upstream = p.upstream
    }
}
