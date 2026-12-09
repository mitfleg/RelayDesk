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
        case .off: return "Защита Claude выключена"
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
    let paths: Paths
    let store: ProfileStore
    let tunnel: TunnelController
    let power: ProxyPower
    let provisioner: Provisioner
    let claudeGuard: ClaudeGuard
    let demo: Bool
    @Published var profiles = Profiles()
    @Published var snapshot: Snapshot?
    @Published var geminiSnapshot: Snapshot?
    @Published var bbSnapshot: Snapshot?
    @Published var activity: String?
    @Published var reconnecting = false
    @Published var refreshing = false
    @Published var error: String?
    @Published var detail: String?
    @Published var blocked = false
    @Published var checks: [String: String] = [:]
    @Published var theme: Theme = .system
    @Published var notify = false
    @Published private(set) var notificationAccess: UNAuthorizationStatus?
    @Published private(set) var suspended = false
    @Published var loginStatus = false
    @Published var diagnosticsExpanded = false
    @Published private(set) var protectionNotice: ProtectionNotice?
    private var protectionObserver: AnyCancellable?
    private var started = false
    private var shuttingDown = false
    private var routeEpoch = 0
    private var offlineSince: Date?
    private var outageNotified = false
    private let network = NWPathMonitor()
    private var networkAvailable = false
    private var failover = FailoverPolicy()
    private var geminiFailover = FailoverPolicy()
    private var bbFailover = FailoverPolicy()
    private var tunnelRecovery = TunnelRecoveryPolicy()
    private var geminiRecovery = TunnelRecoveryPolicy()
    private var bbRecovery = TunnelRecoveryPolicy()
    private var timer: Timer?
    private var wakeObserver: NSObjectProtocol?
    var styleChanged: (() -> Void)?
    var statusChanged: (() -> Void)?

    init(paths: Paths = Paths(), demo: Bool = false) {
        self.paths = paths; self.demo = demo
        store = ProfileStore(paths); tunnel = TunnelController(store: store); provisioner = Provisioner(paths)
        power = ProxyPower(paths: paths)
        claudeGuard = ClaudeGuard(paths: paths, demo: demo)
        if demo {
            let a = Profile(id: "sample-a", name: "Франкфурт", host: "203.0.113.42", username: "admin",
                            egressIP: "203.0.113.42", services: [.claude, .antigravity])
            let b = Profile(id: "sample-b", name: "Хельсинки", host: "198.51.100.24", username: "relay",
                            egressIP: "198.51.100.24", services: [.claude, .antigravity, .bb])
            profiles = Profiles(activeID: a.id, servers: [a, b], geminiID: a.id, bbID: b.id)
            snapshot = Snapshot(agentRunning: true, listener: true,
                probe: Probe(proxyResponded: true, ip: a.egressIP, milliseconds: 126, detail: "HTTPS через локальный прокси"),
                routes: Routes(codeConfigured: true), health: .connected)
            geminiSnapshot = Snapshot(agentRunning: true, listener: true,
                probe: Probe(proxyResponded: true, ip: a.egressIP, milliseconds: 132, detail: "HTTPS через локальный прокси"),
                routes: Routes(codeConfigured: true), health: .connected)
            bbSnapshot = Snapshot(agentRunning: true, listener: true,
                probe: Probe(proxyResponded: true, ip: b.egressIP, milliseconds: 98, detail: "HTTPS через локальный прокси"),
                routes: Routes(codeConfigured: true), health: .connected)
        } else {
            theme = Theme(rawValue: UserDefaults.standard.string(forKey: "theme") ?? "") ?? .dark
            notify = UserDefaults.standard.bool(forKey: "notify")
            loginStatus = SMAppService.mainApp.status == .enabled
            suspended = power.isSuspended
        }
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
                self?.protectionNotice = notice
                self?.statusChanged?()
            }
    }

    var health: Health {
        if reconnecting { return .reconnecting }
        if suspended { return .paused }
        return snapshot?.health ?? (blocked ? .degraded : .checking)
    }
    var geminiHealth: Health {
        if reconnecting { return .reconnecting }
        if suspended { return .paused }
        return geminiSnapshot?.health ?? .checking
    }
    var bbHealth: Health {
        if reconnecting { return .reconnecting }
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
        if reconnecting { return .reconnecting }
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
                                self.failover = FailoverPolicy()
                                self.geminiFailover = FailoverPolicy()
                                self.bbFailover = FailoverPolicy()
                            }
                            self.networkAvailable = available
                            RelayLog.lifecycle.notice("Network path updated; online=\(available)")
                            if !available {
                                self.invalidateGuardRoute()
                            }
                            self.refresh()
                        }
                    }
                    network.start(queue: DispatchQueue(label: "app.relaydesk.network"))
                    wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                        object: nil, queue: .main) { [weak self] _ in
                        Task { @MainActor in
                            self?.invalidateGuardRoute()
                            self?.refresh()
                        }
                    }
                    scheduleMonitoring()
                    claudeGuard.startIfEnabled()
                }
            } catch { self.error = error.localizedDescription; blocked = true }
            activity = nil
            statusChanged?()
            refreshNotificationAccess()
            refresh()
        }
    }

    func refresh() {
        guard !demo, started, !refreshing, !reconnecting, !blocked, !suspended, !shuttingDown else { return }
        refreshing = true
        let db = profiles, paths = self.paths
        let epoch = routeEpoch
        let probeStart = ContinuousClock.now
        Task {
            defer { refreshing = false }
            async let claudeTask = Task.detached(priority: .utility) { Monitor.measure(db, paths) }.value
            async let geminiTask = Task.detached(priority: .utility) {
                db.gemini == nil ? nil : Monitor.measureGemini(db)
            }.value
            async let bbTask = Task.detached(priority: .utility) {
                db.bb == nil ? nil : Monitor.measureBB(db)
            }.value

            let result = await claudeTask
            guard db == profiles, epoch == routeEpoch, !reconnecting, !suspended, !shuttingDown else {
                _ = await (geminiTask, bbTask)
                refreshing = false
                refresh()
                return
            }
            logTransition(label: "Claude", previous: snapshot, current: result)
            snapshot = result
            claudeGuard.update(with: result, profiles: db, collectedSince: probeStart, online: networkAvailable)
            statusChanged?()

            let (geminiResult, bbResult) = await (geminiTask, bbTask)
            guard db == profiles, epoch == routeEpoch, !reconnecting, !suspended, !shuttingDown else {
                refreshing = false
                refresh()
                return
            }
            if let geminiResult { logTransition(label: "Antigravity", previous: geminiSnapshot, current: geminiResult) }
            if let bbResult { logTransition(label: "BB", previous: bbSnapshot, current: bbResult) }
            geminiSnapshot = geminiResult
            bbSnapshot = bbResult
            statusChanged?()
            evaluateNotification(result)
            checkRecovery(after: result)
            if let geminiResult { checkGeminiRecovery(after: geminiResult) }
            if let bbResult { checkBBRecovery(after: bbResult) }
        }
    }

    private func logTransition(label: String, previous: Snapshot?, current: Snapshot) {
        guard previous?.health != current.health || previous?.probe.detail != current.probe.detail else { return }
        let hasIP = current.probe.ip != nil
        RelayLog.lifecycle.notice("\(label, privacy: .public) health=\(current.health.rawValue, privacy: .public) ssh=\(current.agentRunning) listener=\(current.listener) connect=\(current.probe.proxyResponded) ipReceived=\(hasIP) · \(current.probe.detail, privacy: .public)")
    }

    private func scheduleMonitoring() {
        timer?.invalidate()
        let interval: TimeInterval = claudeGuard.enabled ? 5 : 15
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        timer?.tolerance = claudeGuard.enabled ? 0.5 : 2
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

    func change(_ proposed: Profiles, success: String) async throws {
        guard !demo else { throw RelayError("В тестовом режиме используются демонстрационные профили.") }
        guard !suspended else { throw RelayError("Сначала включите прокси.") }
        var to = proposed
        for service in ProxyService.allCases {
            if let id = to.backupID(for: service), !to.availableBackups(for: service).contains(where: { $0.id == id }) {
                to.setBackupID(nil, for: service)
            }
        }
        let from = profiles, tunnel = self.tunnel
        guard !blocked, from.valid, to.valid else { throw RelayError("Профили недоступны.") }
        let switchTarget = from.active?.id != to.active?.id ||
            from.active.map { Connection($0) } != to.active.map { Connection($0) } ||
            from.gemini?.id != to.gemini?.id ||
            from.gemini.map { Connection($0) } != to.gemini.map { Connection($0) } ||
            from.bb?.id != to.bb?.id ||
            from.bb.map { Connection($0) } != to.bb.map { Connection($0) }
        if switchTarget || from.active?.egressIP != to.active?.egressIP {
            invalidateGuardRoute()
        }
        reconnecting = switchTarget
        if switchTarget { snapshot = nil; geminiSnapshot = nil; bbSnapshot = nil; statusChanged?() }
        defer { reconnecting = false; statusChanged?() }
        let destination = to
        try await Task.detached(priority: .utility) { try tunnel.change(from: from, to: destination) }.value
        if from.activeID != to.activeID { offlineSince = nil; outageNotified = false }
        profiles = to
        detail = success
    }

    func select(_ server: Profile, for service: ProxyService) {
        var next = profiles
        next.setActiveID(server.id, for: service)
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
        guard activity == nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let backup = failover.candidate(in: profiles, after: result, at: now, networkAvailable: networkAvailable) {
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
        let active = profiles.active
        if tunnelRecovery.shouldAttempt(for: active, after: result, at: now, networkAvailable: networkAvailable),
           let active {
            recoverStalledTunnel(for: active)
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
        guard activity == nil, service != .claude else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let backup = failover.candidate(in: profiles, after: result, at: now,
                                           networkAvailable: networkAvailable, service: service) {
            var next = profiles
            next.setActiveID(backup.id, for: service)
            perform("Проверяем резерв \(service.title)") {
                try await self.change(next, success: "\(service.title) переключён на резерв «\(backup.name)».")
            }
            return
        }
        if recovery.shouldAttempt(for: profiles.active(for: service), after: result, at: now,
                                  networkAvailable: networkAvailable), let active = profiles.active(for: service) {
            let db = profiles, tunnel = self.tunnel, provisioner = self.provisioner
            perform("Восстанавливаем туннель \(service.title)") {
                RelayLog.lifecycle.notice("Automatic \(service.title, privacy: .public) tunnel recovery started")
                do {
                    try await Task.detached(priority: .utility) {
                        try provisioner.test(active).require(active.egressIP)
                    }.value
                    guard self.profiles == db, self.networkAvailable else { return }
                    try await Task.detached(priority: .utility) {
                        if service == .antigravity {
                            try tunnel.reconnectGemini(db, verifyEgress: true)
                        } else {
                            try tunnel.reconnectBB(db, verifyEgress: true)
                        }
                    }.value
                    if service == .antigravity { self.geminiSnapshot = nil } else { self.bbSnapshot = nil }
                    self.detail = "Туннель \(service.title) восстановлен. Исходящий IP подтверждён."
                    RelayLog.lifecycle.notice("Automatic \(service.title, privacy: .public) tunnel recovery verified the active egress")
                } catch {
                    RelayLog.lifecycle.error("Automatic \(service.title, privacy: .public) tunnel recovery failed")
                    throw RelayError("Восстановление туннеля \(service.title): \(error.localizedDescription)")
                }
            }
        }
    }

    private func recoverStalledTunnel(for active: Profile) {
        let db = profiles, epoch = routeEpoch, provisioner = self.provisioner, tunnel = self.tunnel
        perform("Восстанавливаем SSH-туннель") {
            RelayLog.lifecycle.notice("Automatic SSH tunnel recovery started")
            do {
                try await Task.detached(priority: .utility) {
                    try provisioner.test(active).require(active.egressIP)
                }.value
                guard self.networkAvailable, self.routeEpoch == epoch, self.profiles == db,
                      self.snapshot?.health != .connected else { return }

                self.invalidateGuardRoute()
                self.reconnecting = true; self.statusChanged?()
                defer { self.reconnecting = false; self.snapshot = nil; self.statusChanged?() }
                try await Task.detached(priority: .utility) { try tunnel.reconnect(db, verifyEgress: true) }.value
                self.detail = "SSH-туннель восстановлен. Исходящий IP подтверждён."
                RelayLog.lifecycle.notice("Automatic SSH tunnel recovery verified the active egress")
            } catch {
                RelayLog.lifecycle.error("Automatic SSH tunnel recovery failed")
                throw RelayError("Восстановление SSH-туннеля: \(error.localizedDescription)")
            }
        }
    }

    func remove(_ server: Profile, replacement: Profile?) {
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
        }
    }

    func test(_ server: Profile) {
        perform("Проверяем «\(server.name)»") {
            do {
                let check = self.provisioner
                let r = try await Task.detached(priority: .utility) { try check.test(server) }.value
                self.checks[server.id] = "Проверен · \(r.ip ?? "—") · \(r.milliseconds ?? 0) мс"
            } catch {
                self.checks[server.id] = error.localizedDescription
                throw error
            }
        }
    }

    func reconnect() {
        perform(suspended ? "Включаем прокси" : "Перезапускаем SSH-туннель") {
            self.invalidateGuardRoute()
            self.reconnecting = true; self.statusChanged?()
            defer { self.reconnecting = false; self.snapshot = nil; self.geminiSnapshot = nil; self.bbSnapshot = nil; self.statusChanged?() }
            let tunnel = self.tunnel, db = self.profiles, power = self.power
            if self.suspended {
                try await Task.detached(priority: .utility) { try power.resume(db) }.value
                self.suspended = false
            } else {
                try await Task.detached(priority: .utility) {
                    if db.active != nil { try tunnel.reconnect(db) }
                    if db.gemini != nil { try tunnel.reconnectGemini(db) }
                    if db.bb != nil { try tunnel.reconnectBB(db) }
                }.value
            }
        }
    }

    func powerOffAndQuit() {
        guard activity == nil else { return }
        if demo { NSApp.terminate(nil); return }
        error = nil
        activity = "Выключаем прокси"
        shuttingDown = true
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
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.1.17"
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
            do { try await work() } catch { self.error = error.localizedDescription }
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
            offlineSince = nil
            outageNotified = false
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
            var arguments = ["--user-data-dir=\(self.paths.root.appendingPathComponent(folder).path)",
                             "--proxy-server=\(proxy)", "--no-first-run", "--no-default-browser-check"]
            if protected { arguments.append("--disable-quic") }
            arguments.append(protected ? "https://claude.ai/" : Ports.egressURL)
            config.arguments = arguments
            _ = try await NSWorkspace.shared.openApplication(at: chrome, configuration: config)
        }
    }

    func openAntigravity() {
        guard !demo, !suspended else { return }
        perform("Открываем Antigravity через прокси") {
            try await ProtectedGemini.openDesktop()
        }
    }

    func openBB() {
        guard !demo, !suspended else { return }
        perform("Открываем BB через прокси") {
            try await ProtectedGemini.openBB()
        }
    }

    private func evaluateNotification(_ result: Snapshot) {
        guard notify, notificationAccess == .authorized || notificationAccess == .provisional else { return }
        switch result.health {
        case .connected:
            if outageNotified { sendNotification("Прокси снова работает", "Исходящий IP активного VPS снова подтверждён.") }
            offlineSince = nil; outageNotified = false
        case .disconnected, .degraded, .reconnecting:
            if offlineSince == nil { offlineSince = Date() }
            if !outageNotified, let offlineSince, Date().timeIntervalSince(offlineSince) >= 60 {
                outageNotified = true
                sendNotification("Прокси недоступен", "Откройте RelayDesk, чтобы проверить активный VPS.")
            }
        default: offlineSince = nil; outageNotified = false
        }
    }
    private func sendNotification(_ title: String, _ body: String) {
        let c = UNMutableNotificationContent()
        c.title = title; c.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "proxy-health", content: c, trigger: nil))
    }
}

struct Connection: Equatable {
    let host: String; let user: String; let port: Int; let pin: String?; let key: String?; let egress: String?
    init(_ p: Profile) { host = p.host; user = p.username; port = p.sshPort; pin = p.hostPin; key = p.identityFile; egress = p.egressIP }
}
