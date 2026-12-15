import Foundation

public enum DiagnosticReport {
    public static func text(version: String, health: Health, profiles: Profiles, snapshot: Snapshot?,
                            geminiSnapshot: Snapshot? = nil, bbSnapshot: Snapshot? = nil) -> String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let checks: [(ProxyService, Snapshot?)] = [(.claude, snapshot), (.antigravity, geminiSnapshot), (.bb, bbSnapshot)]
        let latest = checks.compactMap { service, value in
            profiles.active(for: service) == nil ? nil : value?.checkedAt
        }.max()
        let poll = latest?.ISO8601Format() ?? "ещё не было"
        var lines = [
            "Диагностика RelayDesk \(version)",
            "macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
            "Состояние: \(healthText(health))",
            "Профилей: \(profiles.servers.count)",
            "Последняя проверка: \(poll)",
        ]
        if profiles.active != nil {
            lines.append("Резервный VPS: \(backupText(profiles, for: .claude))")
        }
        for (service, result) in checks where service != .claude {
            guard let active = profiles.active(for: service) else { continue }
            let name = service.title
            lines.append("\(name): \(healthText(health == .paused ? .paused : result?.health ?? .checking))")
            lines.append("Резерв \(name): \(backupText(profiles, for: service))")
            if let result, health != .paused {
                lines.append("\(name) SSH: \(result.agentRunning ? "работает" : "не запущена")")
                lines.append("\(name) локальный порт: \(result.listener ? "открыт" : "закрыт")")
                lines.append("\(name) HTTPS CONNECT: \(result.probe.proxyResponded ? "прошёл" : "не прошёл")")
                lines.append("\(name) исходящий IP: \(egressText(result.probe, expected: active.egressIP))")
            }
            lines.append("\(name): фактический запрос модели не проверялся")
        }
        guard let snapshot, profiles.active != nil, health != .paused else { return lines.joined(separator: "\n") }
        let routes = snapshot.routes
        lines += [
            "Служба SSH: \(snapshot.agentRunning ? "работает" : "не запущена")",
            "Локальный порт прокси: \(snapshot.listener ? "открыт" : "закрыт")",
            "SSH-порт VPS: \(snapshot.sshReachable.map { $0 ? "доступен" : "недоступен" } ?? "не проверялся отдельно")",
            "HTTPS CONNECT: \(snapshot.probe.proxyResponded ? "прошёл" : "не прошёл")",
            "Проверка исходящего IP: \(egressText(snapshot.probe, expected: profiles.active?.egressIP))",
        ]
        if let latency = snapshot.probe.milliseconds { lines.append("Время запроса: \(latency) мс") }
        lines += [
            "Настройки прокси Claude Code: \(routes.codeConfigured ? "найдены" : "не найдены")",
            "PAC-сервер: \(routes.pacService ? "отвечает" : "не отвечает")",
            "PAC в настройках macOS: \(routes.pacEffective ? "виден" : "не виден")",
            "Claude Desktop и браузер: фактический маршрут не проверялся",
        ]
        return lines.joined(separator: "\n")
    }

    private static func egressText(_ probe: Probe, expected: String?) -> String {
        guard let ip = probe.ip else { return "нет результата" }
        guard let expected else { return "IP получен, ожидаемый не задан" }
        return InputRules.sameIP(ip, expected) ? "совпадает с ожидаемым" : "отличается от ожидаемого"
    }

    private static func backupText(_ profiles: Profiles, for service: ProxyService) -> String {
        guard let backup = profiles.backup(for: service) else { return "выключен" }
        if backup.id == profiles.activeID(for: service) { return "сейчас активен" }
        return profiles.availableBackups(for: service).contains(where: { $0.id == backup.id }) ? "настроен" : "недоступен для выбора"
    }

    private static func healthText(_ health: Health) -> String {
        switch health {
        case .connected: return "подключено"
        case .reconnecting: return "переподключение"
        case .degraded: return "сбой подключения"
        case .disconnected: return "нет подключения"
        case .checking: return "проверка"
        case .idle: return "нет активного сервера"
        case .paused: return "прокси выключен"
        }
    }
}
