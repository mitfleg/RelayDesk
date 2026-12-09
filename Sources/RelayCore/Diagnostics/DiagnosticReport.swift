import Foundation

public enum DiagnosticReport {
    public static func text(version: String, health: Health, profiles: Profiles, snapshot: Snapshot?,
                            geminiSnapshot: Snapshot? = nil, bbSnapshot: Snapshot? = nil) -> String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let poll = snapshot?.checkedAt.ISO8601Format() ?? "ещё не было"
        var lines = [
            "Диагностика RelayDesk \(version)",
            "macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
            "Состояние: \(healthText(health))",
            "Профилей: \(profiles.servers.count)",
            "Резервный VPS: \(backupText(profiles))",
            "Последняя проверка: \(poll)",
        ]
        if profiles.gemini != nil {
            lines.append("Antigravity: \(healthText(geminiSnapshot?.health ?? .checking))")
            lines.append("Резерв Antigravity: \(profiles.geminiBackupID == nil ? "выключен" : "настроен")")
            if let geminiSnapshot {
                lines.append("Antigravity SSH: \(geminiSnapshot.agentRunning ? "работает" : "не запущена")")
                lines.append("Antigravity локальный порт: \(geminiSnapshot.listener ? "открыт" : "закрыт")")
                lines.append("Antigravity исходящий IP: \(egressText(geminiSnapshot.probe, expected: profiles.gemini?.egressIP))")
            }
            lines.append("Antigravity: фактический запрос модели не проверялся")
        }
        if profiles.bb != nil {
            lines.append("BB: \(healthText(bbSnapshot?.health ?? .checking))")
            lines.append("Резерв BB: \(profiles.bbBackupID == nil ? "выключен" : "настроен")")
            if let bbSnapshot {
                lines.append("BB SSH: \(bbSnapshot.agentRunning ? "работает" : "не запущена")")
                lines.append("BB локальный порт: \(bbSnapshot.listener ? "открыт" : "закрыт")")
                lines.append("BB исходящий IP: \(egressText(bbSnapshot.probe, expected: profiles.bb?.egressIP))")
            }
            lines.append("BB: фактический запрос модели не проверялся")
        }
        guard let snapshot, health != .paused else { return lines.joined(separator: "\n") }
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

    private static func backupText(_ profiles: Profiles) -> String {
        guard let backup = profiles.backup else { return "выключен" }
        if backup.id == profiles.activeID { return "сейчас активен" }
        return profiles.availableBackups.contains(where: { $0.id == backup.id }) ? "настроен" : "недоступен для выбора"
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
