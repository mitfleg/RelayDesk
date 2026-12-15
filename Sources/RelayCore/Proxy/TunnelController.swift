import Foundation

protocol AgentDriver: Sendable {
    func loaded(_ label: String) -> Bool
    func boot(_ label: String, file: URL) throws
    func stop(_ label: String) throws
    func restart(_ label: String, file: URL) throws
}
struct Launchd: PowerAgentDriver {
    private let domain = "gui/\(getuid())"
    func loaded(_ label: String) -> Bool { Run.call("/bin/launchctl", ["print", "\(domain)/\(label)"], timeout: 3).ok }
    func running(_ label: String) -> Bool {
        let r = Run.call("/bin/launchctl", ["print", "\(domain)/\(label)"], timeout: 3)
        return r.ok && r.output.contains("state = running")
    }
    func boot(_ label: String, file: URL) throws {
        _ = Run.call("/bin/launchctl", ["enable", "\(domain)/\(label)"], timeout: 5)
        let r = Run.call("/bin/launchctl", ["bootstrap", domain, file.path], timeout: 8)
        guard r.ok else { throw RelayError("macOS не смогла загрузить службу SSH (launchctl: \(r.status)).") }
    }
    func stop(_ label: String) throws {
        guard loaded(label) else { return }
        let r = Run.call("/bin/launchctl", ["bootout", "\(domain)/\(label)"], timeout: 8)
        guard r.ok || !loaded(label) else { throw RelayError("macOS не смогла остановить службу SSH.") }
    }
    func restart(_ label: String, file: URL) throws {
        guard FileManager.default.isReadableFile(atPath: file.path) else {
            throw RelayError("Файл службы SSH недоступен. Проверьте настройки туннеля.")
        }
        try stop(label)
        try boot(label, file: file)
    }
    func disabledLabels() throws -> Set<String> {
        let result = Run.call("/bin/launchctl", ["print-disabled", domain], timeout: 5)
        guard result.ok else { throw RelayError("Не удалось прочитать настройки запуска служб macOS.") }
        return Set(result.output.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.components(separatedBy: "=>").map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, parts[1] == "disabled" || parts[1] == "true" else { return nil }
            return parts[0].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        })
    }
    func setEnabled(_ enabled: Bool, label: String) throws {
        let action = enabled ? "enable" : "disable"
        let result = Run.call("/bin/launchctl", [action, "\(domain)/\(label)"], timeout: 5)
        guard result.ok else { throw RelayError("Не удалось изменить автозапуск службы \(label).") }
    }
}

struct SwitchJournal: Codable {
    var before: Profiles
    var after: Profiles
    var legacy: Bool
    var wasLoaded: Bool
    var oldPlist: Data?
    var claudeChanged: Bool?
    var geminiChanged: Bool?
    var geminiWasLoaded: Bool?
    var oldGeminiPlist: Data?
    var bbChanged: Bool?
    var bbWasLoaded: Bool?
    var oldBBPlist: Data?
}

public struct TunnelController: Sendable {
    public let store: ProfileStore
    private let driver: any AgentDriver
    private let localPort: Int
    private let preflight: @Sendable (Profile) throws -> String
    private let liveProbe: @Sendable (Int, String) -> Probe
    private let confirm: @Sendable (Profile) throws -> Void
    private let confirmGemini: @Sendable (Profile) throws -> Void
    private let confirmBB: @Sendable (Profile) throws -> Void
    public init(store: ProfileStore) {
        self.init(store: store, driver: Launchd(), preflight: {
                      let probe = try SSH(paths: store.paths).candidate($0)
                      guard let ip = probe.ip else { throw RelayError("Тестовый туннель не вернул публичный IP.") }
                      return ip
                  },
                  confirm: { p in
                      try Self.confirmTunnel(p, port: Ports.local, labels: [Paths.legacyTunnelLabel, Paths.tunnelLabel],
                                             failureMessage: "Служба SSH не удержала подключение на порту \(Ports.local).")
                  }, confirmGemini: { p in
                      try Self.confirmTunnel(p, port: Ports.gemini, labels: [Paths.geminiTunnelLabel],
                                             failureMessage: "Служба Antigravity не удержала подключение на порту \(Ports.gemini).")
                  }, confirmBB: { p in
                      try Self.confirmTunnel(p, port: Ports.bb, labels: [Paths.bbTunnelLabel],
                                             failureMessage: "Служба BB не удержала подключение на порту \(Ports.bb).")
                  })
    }
    init(store: ProfileStore, driver: any AgentDriver, localPort: Int = Ports.local,
         preflight: @escaping @Sendable (Profile) throws -> String,
         confirm: @escaping @Sendable (Profile) throws -> Void,
         confirmGemini: (@Sendable (Profile) throws -> Void)? = nil,
         confirmBB: (@Sendable (Profile) throws -> Void)? = nil,
         liveProbe: @escaping @Sendable (Int, String) -> Probe = { Probe.monitor(port: $0, expectedIP: $1) }) {
        self.store = store; self.driver = driver; self.preflight = preflight; self.confirm = confirm
        self.liveProbe = liveProbe
        self.confirmGemini = confirmGemini ?? confirm
        self.confirmBB = confirmBB ?? confirm
        self.localPort = localPort
    }

    private static func confirmTunnel(_ p: Profile, port: Int, labels: [String], failureMessage: String) throws {
        var last: Probe?
        for attempt in 0..<9 {
            let probe = Probe.measure(port: port, timeout: 4, expectedIP: p.egressIP, attempt: attempt)
            last = probe
            if probe.ip != nil {
                try probe.require(p.egressIP)
                if labels.contains(where: { Launchd().running($0) }) { return }
            }
            Thread.sleep(forTimeInterval: 0.6)
        }
        if let last { try last.require(p.egressIP) }
        throw RelayError(failureMessage)
    }

    public func recover() throws {
        let paths = store.paths
        guard FileManager.default.fileExists(atPath: paths.journal.path) else { return }
        let j = try JSONDecoder().decode(SwitchJournal.self, from: Data(contentsOf: paths.journal))
        guard j.before.valid, j.after.valid else { throw RelayError("Не удалось прочитать журнал прерванного переключения.") }
        if (try? store.load()) != j.after {
            try rollback(j)
        }
        try FileManager.default.removeItem(at: paths.journal)
    }

    public func change(from before: Profiles, to after: Profiles) throws {
        guard before != after, before.valid, after.valid else { return }
        let paths = store.paths
        guard before.legacyTunnel == after.legacyTunnel else { throw RelayError("Тип сохранённого туннеля неожиданно изменился.") }
        guard !FileManager.default.fileExists(atPath: paths.journal.path) else {
            throw RelayError("Сначала нужно восстановить предыдущее подключение. Перезапустите RelayDesk.")
        }
        let claudeChanged = Self.routeChanged(before.active, after.active)
        let geminiChanged = Self.routeChanged(before.gemini, after.gemini)
        let bbChanged = Self.routeChanged(before.bb, after.bb)
        if !claudeChanged && !geminiChanged && !bbChanged { try store.save(after); return }
        let legacy = before.legacyTunnel == true
        let label = paths.label(legacy), file = paths.plist(legacy)
        let old = claudeChanged && FileManager.default.fileExists(atPath: file.path) ? try Data(contentsOf: file) : nil
        let loaded = claudeChanged && driver.loaded(label)
        let geminiLabel = Paths.geminiTunnelLabel, geminiFile = paths.geminiPlist
        let oldGemini = geminiChanged && FileManager.default.fileExists(atPath: geminiFile.path) ? try Data(contentsOf: geminiFile) : nil
        let geminiLoaded = geminiChanged && driver.loaded(geminiLabel)
        let bbLabel = Paths.bbTunnelLabel, bbFile = paths.bbPlist
        let oldBB = bbChanged && FileManager.default.fileExists(atPath: bbFile.path) ? try Data(contentsOf: bbFile) : nil
        let bbLoaded = bbChanged && driver.loaded(bbLabel)

        var confirmed = after.active
        if claudeChanged, let candidate = after.active {
            confirmed?.egressIP = try preflight(candidate)
            if !loaded && Run.call("/usr/bin/nc", ["-z", "-G", "1", "127.0.0.1", String(localPort)], timeout: 2).ok {
                throw RelayError("Порт \(localPort) занят другим процессом. Текущее подключение не изменено.")
            }
        }
        var confirmedGemini = after.gemini
        if geminiChanged, let candidate = after.gemini {
            confirmedGemini?.egressIP = try preflight(candidate)
            if !geminiLoaded && Run.call("/usr/bin/nc", ["-z", "-G", "1", "127.0.0.1", String(Ports.gemini)], timeout: 2).ok {
                throw RelayError("Порт \(Ports.gemini) занят другим процессом. Текущее подключение не изменено.")
            }
        }
        var confirmedBB = after.bb
        if bbChanged, let candidate = after.bb {
            confirmedBB?.egressIP = try preflight(candidate)
            if !bbLoaded && Run.call("/usr/bin/nc", ["-z", "-G", "1", "127.0.0.1", String(Ports.bb)], timeout: 2).ok {
                throw RelayError("Порт \(Ports.bb) занят другим процессом. Текущее подключение не изменено.")
            }
        }
        let next = claudeChanged ? try after.active.map { try makePlist(for: $0, label: label, port: localPort) } : nil
        let nextGemini = geminiChanged ? try after.gemini.map { try makePlist(for: $0, label: geminiLabel, port: Ports.gemini) } : nil
        let nextBB = bbChanged ? try after.bb.map { try makePlist(for: $0, label: bbLabel, port: Ports.bb) } : nil
        let j = SwitchJournal(before: before, after: after, legacy: legacy, wasLoaded: loaded, oldPlist: old,
                              claudeChanged: claudeChanged, geminiChanged: geminiChanged,
                              geminiWasLoaded: geminiLoaded, oldGeminiPlist: oldGemini,
                              bbChanged: bbChanged, bbWasLoaded: bbLoaded, oldBBPlist: oldBB)
        if let old { try Run.atomic(old, at: paths.previousTunnel) }
        try Run.atomic(JSONEncoder().encode(j), at: paths.journal)
        do {
            if claudeChanged {
                try driver.stop(label)
                if let next, let profile = confirmed {
                    try Run.atomic(next, at: file)
                    try driver.boot(label, file: file)
                    try confirm(profile)
                } else if old != nil {
                    try FileManager.default.removeItem(at: file)
                }
            }
            if geminiChanged {
                try driver.stop(geminiLabel)
                if let nextGemini, let profile = confirmedGemini {
                    try Run.atomic(nextGemini, at: geminiFile)
                    try driver.boot(geminiLabel, file: geminiFile)
                    try confirmGemini(profile)
                } else if oldGemini != nil {
                    try FileManager.default.removeItem(at: geminiFile)
                }
            }
            if bbChanged {
                try driver.stop(bbLabel)
                if let nextBB, let profile = confirmedBB {
                    try Run.atomic(nextBB, at: bbFile)
                    try driver.boot(bbLabel, file: bbFile)
                    try confirmBB(profile)
                } else if oldBB != nil {
                    try FileManager.default.removeItem(at: bbFile)
                }
            }
            try store.save(after)
        } catch {
            let fault = error.localizedDescription
            do {
                try rollback(j)
                try FileManager.default.removeItem(at: paths.journal)
            } catch {
                RelayLog.lifecycle.error("Could not restore the previous launch agent")
                throw RelayError("\(fault) Не удалось восстановить прежний туннель. Журнал восстановления сохранён. Перезапустите RelayDesk.")
            }
            if let active = before.active, loaded, claudeChanged {
                do { try confirm(active) }
                catch {
                    throw RelayError("\(fault) Прежняя конфигурация восстановлена. Проверить её исходящий IP не удалось.")
                }
                throw RelayError("\(fault) Прежнее подключение восстановлено и проверено.")
            }
            if let active = before.gemini, geminiLoaded, geminiChanged {
                do { try confirmGemini(active) }
                catch { throw RelayError("\(fault) Прежний маршрут Antigravity восстановлен, но его исходящий IP не проверен.") }
                throw RelayError("\(fault) Прежний маршрут Antigravity восстановлен и проверен.")
            }
            if let active = before.bb, bbLoaded, bbChanged {
                do { try confirmBB(active) }
                catch { throw RelayError("\(fault) Прежний маршрут BB восстановлен, но его исходящий IP не проверен.") }
                throw RelayError("\(fault) Прежний маршрут BB восстановлен и проверен.")
            }
            throw RelayError(fault)
        }
        do { try FileManager.default.removeItem(at: paths.journal) }
        catch { RelayLog.lifecycle.error("Completed switch journal could not be removed; it will be reconciled at launch") }
    }

    public func prepareRecovery(_ profiles: Profiles, for service: ProxyService) throws -> Bool {
        guard let active = profiles.active(for: service), let expected = active.egressIP else {
            throw RelayError("Для восстановления нужен VPS с подтверждённым исходящим IP.")
        }
        guard InputRules.sameIP(try preflight(active), expected) else {
            throw RelayError("Тестовый туннель вернул неожиданный исходящий IP.")
        }
        // The live forward may have recovered while the temporary SSH session was starting.
        return liveProbe(service.port, expected).transportFailed
    }

    public func reconnect(_ profiles: Profiles, verifyEgress: Bool = false) throws {
        guard let active = profiles.active else { throw RelayError("Выберите VPS перед переподключением.") }
        if verifyEgress && active.egressIP == nil { throw RelayError("Для активного VPS не задан исходящий IP.") }
        try recover()
        let legacy = profiles.legacyTunnel == true
        let file = store.paths.plist(legacy)
        let label = store.paths.label(legacy)
        if !legacy, active.hostPin != nil {
            try Run.atomic(makePlist(for: active, label: label, port: localPort), at: file)
        } else if !FileManager.default.fileExists(atPath: file.path) {
            // Never recreate an imported legacy plist from guesses.
            guard active.hostPin != nil else { throw RelayError("Импортированная служба SSH не найдена. Настройте этот профиль заново.") }
            try Run.atomic(makePlist(for: active, label: label, port: localPort), at: file)
        }
        try driver.restart(label, file: file)
        if verifyEgress { try confirm(active) }
    }

    public func reconnectGemini(_ profiles: Profiles, verifyEgress: Bool = false) throws {
        guard let active = profiles.gemini else { throw RelayError("Выберите VPS для Antigravity.") }
        try recover()
        let file = store.paths.geminiPlist
        if active.hostPin != nil {
            try Run.atomic(makePlist(for: active, label: Paths.geminiTunnelLabel, port: Ports.gemini), at: file)
        } else if !FileManager.default.fileExists(atPath: file.path) {
            throw RelayError("Для Antigravity нужен настроенный SSH-профиль.")
        }
        try driver.restart(Paths.geminiTunnelLabel, file: file)
        if verifyEgress { try confirmGemini(active) }
    }

    public func reconnectBB(_ profiles: Profiles, verifyEgress: Bool = false) throws {
        guard let active = profiles.bb else { throw RelayError("Выберите VPS для BB.") }
        try recover()
        let file = store.paths.bbPlist
        if active.hostPin != nil {
            try Run.atomic(makePlist(for: active, label: Paths.bbTunnelLabel, port: Ports.bb), at: file)
        } else if !FileManager.default.fileExists(atPath: file.path) {
            throw RelayError("Для BB нужен настроенный SSH-профиль.")
        }
        try driver.restart(Paths.bbTunnelLabel, file: file)
        if verifyEgress { try confirmBB(active) }
    }

    private func rollback(_ j: SwitchJournal) throws {
        let paths = store.paths, file = paths.plist(j.legacy), label = paths.label(j.legacy)
        if j.bbChanged == true {
            try driver.stop(Paths.bbTunnelLabel)
            if let original = j.oldBBPlist {
                try Run.atomic(original, at: paths.bbPlist)
                if j.bbWasLoaded == true { try driver.boot(Paths.bbTunnelLabel, file: paths.bbPlist) }
            } else if FileManager.default.fileExists(atPath: paths.bbPlist.path) {
                try FileManager.default.removeItem(at: paths.bbPlist)
            }
        }
        if j.geminiChanged == true {
            try driver.stop(Paths.geminiTunnelLabel)
            if let original = j.oldGeminiPlist {
                try Run.atomic(original, at: paths.geminiPlist)
                if j.geminiWasLoaded == true { try driver.boot(Paths.geminiTunnelLabel, file: paths.geminiPlist) }
            } else if FileManager.default.fileExists(atPath: paths.geminiPlist.path) {
                try FileManager.default.removeItem(at: paths.geminiPlist)
            }
        }
        if j.claudeChanged ?? true {
            try driver.stop(label)
            if let original = j.oldPlist {
                try Run.atomic(original, at: file)
                if j.wasLoaded { try driver.boot(label, file: file) }
            } else if FileManager.default.fileExists(atPath: file.path) {
                try FileManager.default.removeItem(at: file)
            }
        }
        try store.save(j.before)
    }

    static func routeChanged(_ old: Profile?, _ new: Profile?) -> Bool {
        guard let old, let new else { return old != nil || new != nil }
        return old.id != new.id || old.host != new.host || old.username != new.username ||
            old.sshPort != new.sshPort || old.identityFile != new.identityFile || old.hostPin != new.hostPin ||
            old.egressIP != new.egressIP
    }

    private func makePlist(for p: Profile, label: String, port: Int) throws -> Data {
        let arguments = try SSH(paths: store.paths).arguments(p, forward: port)
        let plist: [String: Any] = [
            "Label": label, "ProgramArguments": [SSH.executable] + arguments,
            "RunAtLoad": true, "KeepAlive": true, "ThrottleInterval": 3,
        ]
        return try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    }
}
