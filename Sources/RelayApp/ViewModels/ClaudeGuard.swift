import AppKit
import SwiftUI
import UserNotifications
import RelayCore

@MainActor
final class ClaudeGuard: ObservableObject {
    enum Status: Equatable {
        case off, checking, allowed, unverified, unknownIP, unavailable

        var title: String {
            switch self {
            case .off: return "Защита выключена"
            case .checking: return "Шлюз закрыт до проверки IP"
            case .allowed: return "Исходящий IP разрешён"
            case .unverified: return "Шлюз закрыт. Исходящий IP не подтверждён."
            case .unknownIP: return "Шлюз закрыт. IP отличается от ожидаемого для активного VPS."
            case .unavailable: return "Не удалось запустить шлюз защиты."
            }
        }
    }

    let clients: ClientProtection
    @Published private(set) var launchProtection: Bool
    var enabled: Bool { launchProtection || clients.requested }
    @Published private(set) var status: Status = .off {
        didSet { if enabled && status != .allowed { onDenied?() } }
    }
    var onDenied: (() -> Void)?
    var strictMonitoring = false
    @Published private(set) var verifyServices: Bool
    @Published private(set) var route: RouteTrace?
    var diagnosticPort: UInt16? { status == .allowed ? gatewayPort : nil }
    private var routeStart: ContinuousClock.Instant?
    private var routeIP: String?
    var watchesPath: Bool { enabled && (strictMonitoring || verifyServices) }

    func setVerification(_ value: Bool) {
        guard !demo else { return }
        verifyServices = value
        UserDefaults.standard.set(value, forKey: "verifyClaudeRoute")
        onStart?()
    }

    func needsTrace(for expected: String, at now: ContinuousClock.Instant) -> Bool {
        guard enabled, verifyServices, gatewayPort != nil else { return false }
        guard routeIP == expected, route?.verdict == .allowed, let routeStart else { return true }
        return routeStart.duration(to: now) >= .seconds(15)
    }

    private func forgetRoute() {
        route = nil
        routeStart = nil
        routeIP = nil
    }

    func acceptDiagnostic(_ result: RouteTrace) {
        guard verifyServices, status == .allowed, result.verdict != .allowed else { return }
        gateway?.revoke()
        forgetRoute()
        status = result.verdict == .unknownIP ? .unknownIP : .unverified
        notifyBlocked()
    }

    private let paths: Paths
    private let demo: Bool
    private var gateway: GuardGateway?
    private var mihomo: MihomoProcess?
    private var runID: UUID?
    private var gatewayPort: UInt16?
    private var lastNotice: Date?
    private var consecutiveUnverified = 0
    private var lastDomains: [String] = ClientRouting.domains
    var domainsProvider: () -> [String] {
        get { clients.domainsProvider }
        set {
            clients.domainsProvider = newValue
        }
    }
    var onStart: (() -> Void)?

    init(paths: Paths, demo: Bool) {
        self.paths = paths
        self.demo = demo
        clients = ClientProtection(paths: paths, demo: demo)
        launchProtection = !demo && UserDefaults.standard.bool(forKey: "claudeGuardEnabled")
        verifyServices = !demo && UserDefaults.standard.bool(forKey: "verifyClaudeRoute")
        clients.router = { [weak self] in
            guard let self else { throw RelayError("RelayDesk завершает работу.") }
            return try await self.readyRouter()
        }
    }

    func setEnabled(_ value: Bool) {
        guard !demo, value != launchProtection else { return }
        launchProtection = value
        UserDefaults.standard.set(value, forKey: "claudeGuardEnabled")
        if value {
            Task {
                let center = UNUserNotificationCenter.current()
                if await center.notificationSettings().authorizationStatus == .notDetermined {
                    _ = try? await center.requestAuthorization(options: [.alert])
                }
            }
            startIfEnabled()
        } else if !enabled {
            stop()
        }
    }

    func startIfEnabled() {
        guard enabled, gateway == nil else { return }
        guard clients.requested || FileManager.default.isExecutableFile(atPath: ProtectedClaude.sandbox) else {
            status = .unavailable
            return
        }
        status = .checking
        let id = UUID()
        runID = id
        let gateway = GuardGateway { [weak self] event in
            Task { @MainActor in
                guard let self, self.runID == id else { return }
                self.handle(event)
            }
        }
        self.gateway = gateway
        gateway.start()
    }

    func stop() {
        forgetRoute()
        clients.stopMonitoring()
        mihomo?.stop()
        mihomo = nil
        gateway?.revoke()
        gateway?.stop()
        gateway = nil
        runID = nil
        gatewayPort = nil
        lastNotice = nil
        consecutiveUnverified = 0
        if !demo { try? FileManager.default.removeItem(at: GuardEndpoint.location(paths)) }
        status = .off
    }

    func revoke() {
        forgetRoute()
        consecutiveUnverified = 0
        gateway?.revoke()
        if status == .allowed { status = .checking }
    }

    func update(with snapshot: Snapshot, profiles: Profiles, collectedSince start: ContinuousClock.Instant,
                online: Bool, trace: RouteTrace? = nil) {
        guard gatewayPort != nil, let gateway else { return }
        var verdict = online ? GuardVerdict.check(snapshot, profiles: profiles) : .unverified
        var deadline = start.advanced(by: .seconds(28))
        if verifyServices, verdict == .allowed {
            if let trace {
                route = trace
                routeStart = start
                routeIP = profiles.active?.egressIP
            }
            if let route, let routeStart, routeIP == profiles.active?.egressIP {
                verdict = route.verdict
                deadline = min(deadline, routeStart.advanced(by: .seconds(28)))
            } else { verdict = .unverified }
        } else { forgetRoute() }
        if verdict == .allowed, deadline > .now {
            consecutiveUnverified = 0
            gateway.allow(until: deadline)
            status = .allowed
        } else if verdict == .unknownIP {
            consecutiveUnverified = 0
            let previous = status
            gateway.revoke()
            status = .unknownIP
            if previous != .unknownIP { notifyBlocked() }
        } else {
            let tunnelHealthy = online && snapshot.agentRunning && snapshot.listener
            if !watchesPath && tunnelHealthy && status == .allowed && consecutiveUnverified == 0 {
                consecutiveUnverified += 1
                return
            }
            consecutiveUnverified += 1
            let previous = status
            gateway.revoke()
            status = .unverified
            if previous == .allowed { notifyBlocked() }
        }
    }

    func copyCommand() -> Bool {
        guard let executable = Bundle.main.executablePath else { return false }
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(ProtectedClaude.command(executable: executable), forType: .string)
    }

    func browserProxy() async throws -> String {
        _ = try await readyRouter()
        if status == .allowed, let gatewayPort {
            return "http://127.0.0.1:\(gatewayPort)"
        }
        return MihomoRouting.proxy
    }

    func reloadRouterIfNeeded() async {
        guard enabled, mihomo?.isRunning == true else { return }
        _ = try? await readyRouter()
    }

    func desktopProxy() async throws -> String {
        _ = try await readyRouter()
        return ClientRouting.desktopURL
    }

    private func readyRouter() async throws -> MihomoProcess {
        guard enabled, let gatewayPort, let id = runID else {
            throw RelayError("Подождите запуска защищённого шлюза Claude.")
        }
        let desiredDomains = domainsProvider()
        if mihomo?.isRunning == true && desiredDomains != lastDomains {
            mihomo?.stop()
            mihomo = nil
        }
        if mihomo?.isRunning != true {
            lastDomains = desiredDomains
            mihomo = try MihomoProcess(bundle: .main, paths: paths, gatewayPort: gatewayPort, domains: desiredDomains)
        }
        guard let service = mihomo else { throw RelayError("Служба маршрутизации недоступна.") }
        guard await service.waitForListener(), service.isRunning, runID == id, mihomo === service else {
            if mihomo === service { service.stop(); mihomo = nil }
            throw RelayError("Не удалось занять локальные порты защиты Claude. RelayDesk повторит попытку.")
        }
        return service
    }

    private func handle(_ event: GuardGateway.Event) {
        switch event {
        case .ready(let port):
            do {
                try GuardEndpoint(port: port).save(to: paths)
                gatewayPort = port
                clients.start()
                onStart?()
            } catch {
                stop()
                status = .unavailable
            }
        case .unavailable(let message):
            RelayLog.lifecycle.error("Claude guard gateway: \(message, privacy: .public)")
            stop()
            status = .unavailable
        case .blocked:
            notifyBlocked()
        case .expired:
            forgetRoute()
            if status == .allowed { status = .unverified }
            notifyBlocked()
        }
    }

    private func notifyBlocked() {
        let now = Date()
        if let lastNotice, now.timeIntervalSince(lastNotice) < 60 { return }
        lastNotice = now
        Task {
            let center = UNUserNotificationCenter.current()
            let permission = await center.notificationSettings().authorizationStatus
            guard enabled, status != .allowed, permission == .authorized || permission == .provisional else { return }
            let content = UNMutableNotificationContent()
            content.title = "Подключение Claude заблокировано"
            content.body = status == .unknownIP ? "Исходящий IP отличается от ожидаемого для активного VPS." :
                                                  "RelayDesk не смог подтвердить разрешённый исходящий IP."
            try? await center.add(UNNotificationRequest(identifier: "claude-guard-blocked", content: content, trigger: nil))
        }
    }
}
