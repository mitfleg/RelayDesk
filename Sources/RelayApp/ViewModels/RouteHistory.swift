import Foundation
import RelayCore

struct RouteEvent: Identifiable {
    enum Kind { case connected, warning, change, checking, power, protection, launch }
    let id = UUID()
    let date: Date
    let service: ProxyService?
    let kind: Kind
    let title: String
}

// Session-only. Never store raw SSH errors, addresses, profile names or credentials.
struct RouteHistory {
    private(set) var events: [RouteEvent] = []
    private(set) var latency: [ProxyService: [Int]] = [:]
    private var lastHealth: [ProxyService: Health] = [:]
    private var source: [ProxyService: String] = [:]

    mutating func record(_ kind: RouteEvent.Kind, _ text: String, for service: ProxyService? = nil,
                         at date: Date = Date()) {
        events.insert(RouteEvent(date: date, service: service, kind: kind, title: text), at: 0)
        if events.count > 200 { events.removeLast(events.count - 200) }
    }

    mutating func reset(_ service: ProxyService) {
        latency[service] = []
        lastHealth[service] = nil
        source[service] = nil
    }

    mutating func sample(_ service: ProxyService, snapshot: Snapshot, serverID: String) {
        if source[service] != serverID {
            reset(service)
            source[service] = serverID
        }
        if snapshot.health == .connected, let ms = snapshot.probe.milliseconds {
            latency[service, default: []].append(ms)
            if latency[service, default: []].count > 24 { latency[service]?.removeFirst() }
        } else {
            latency[service] = []
        }
        guard lastHealth[service] != snapshot.health else { return }
        let prior = lastHealth[service]
        lastHealth[service] = snapshot.health
        let kind: RouteEvent.Kind
        let text: String
        switch snapshot.health {
        case .connected:
            kind = .connected
            text = prior == nil ? "соединение проверено" : "связь восстановлена"
        case .disconnected: kind = .warning; text = "SSH-порт сервера недоступен"
        case .degraded:
            kind = .warning
            text = snapshot.probe.ip != nil ? "IP отличается от ожидаемого" :
                snapshot.probe.proxyResponded ? "не удалось проверить IP" : "не прошёл HTTPS CONNECT"
        case .reconnecting: kind = .checking; text = "ожидание SSH-туннеля"
        default: return
        }
        record(kind, "\(service.title) · \(text)", for: service, at: snapshot.checkedAt)
    }

    func filtered(_ service: ProxyService?) -> [RouteEvent] {
        events.filter { service == nil || $0.service == service }.sorted { $0.date > $1.date }
    }
}

enum RouteIssue: Equatable {
    case host, agent, port, connect, unverified, mismatch

    var title: String {
        switch self {
        case .host: return "Сервер недоступен"
        case .agent: return "SSH не запущен"
        case .port: return "Порт закрыт"
        case .connect: return "Прокси не ответил на CONNECT"
        case .unverified: return "IP не подтверждён"
        case .mismatch: return "IP не совпадает"
        }
    }

    func hint(_ service: ProxyService) -> String {
        switch self {
        case .host: return "Не удалось подключиться к SSH-порту сервера. Проверьте сеть или выберите резерв."
        case .agent: return "Ждём запуска SSH. Если связь не вернётся, проверьте сервер."
        case .port: return "Локальный порт \(service.port) закрыт. Проверьте маршрут повторно."
        case .connect: return "Порт открыт, но HTTPS CONNECT не прошёл. Проверьте прокси на сервере."
        case .unverified: return "Прокси отвечает. Повторите проверку IP без перезапуска SSH."
        case .mismatch: return "Запуск заблокирован. Сверьте исходящий IP с настройками сервера."
        }
    }
}

extension Session {
    static func changedServices(from old: Profiles, to new: Profiles) -> Set<ProxyService> {
        Set(ProxyService.allCases.filter { service in
            let a = old.active(for: service), b = new.active(for: service)
            return a?.id != b?.id || a.map(Connection.init) != b.map(Connection.init)
        })
    }

    var assigned: [ProxyService] { ProxyService.displayOrder.filter { profiles.active(for: $0) != nil } }
    var available: Bool { !blocked && !suspended && activity == nil }
    var attention: ProxyService? {
        for severity: Health in [.disconnected, .degraded, .reconnecting] {
            if let service = assigned.first(where: { health(for: $0) == severity }) { return service }
        }
        return nil
    }

    func issue(for service: ProxyService) -> RouteIssue? {
        guard profiles.active(for: service) != nil, !suspended, !changing.contains(service),
              let current = snapshot(for: service),
              [.disconnected, .reconnecting, .degraded].contains(current.health) else { return nil }
        if current.probe.ip != nil, current.health == .degraded { return .mismatch }
        if current.probe.proxyResponded && current.probe.ip == nil { return .unverified }
        if current.sshReachable == false { return .host }
        if !current.agentRunning { return .agent }
        if !current.listener { return .port }
        return .connect
    }

    func reserve(for service: ProxyService) -> Profile? {
        guard let backup = profiles.backup(for: service), backup.id != profiles.activeID(for: service),
              profiles.availableBackups(for: service).contains(where: { $0.id == backup.id }) else { return nil }
        return backup
    }

    func open(_ service: ProxyService) {
        guard available, health(for: service) == .connected, profiles.active(for: service) != nil else { return }
        switch service {
        case .claude: openClaude()
        case .antigravity: openAntigravity()
        case .bb: openBB()
        }
    }
}

extension ProxyService {
    static let displayOrder: [Self] = [.antigravity, .claude, .bb]
}
