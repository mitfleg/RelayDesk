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
}

public struct TunnelController: Sendable {
    public let store: ProfileStore
    private let driver: any AgentDriver
    private let localPort: Int
    private let preflight: @Sendable (Profile) throws -> String
    private let confirm: @Sendable (Profile) throws -> Void
    public init(store: ProfileStore) {
        self.init(store: store, driver: Launchd(), preflight: {
                      let probe = try SSH(paths: store.paths).candidate($0)
                      guard let ip = probe.ip else { throw RelayError("Тестовый туннель не вернул публичный IP.") }
                      return ip
                  },
                  confirm: { p in
                      var last: Probe?
                      for _ in 0..<9 {
                          let probe = Probe.measure(timeout: 4, expectedIP: p.egressIP); last = probe
                          if (try? probe.require(p.egressIP)) != nil {
                              let legacy = Launchd().running(Paths.legacyTunnelLabel)
                              if legacy || Launchd().running(Paths.tunnelLabel) { return }
                          }
                          Thread.sleep(forTimeInterval: 0.6)
                      }
                      if let last { try last.require(p.egressIP) }
                      throw RelayError("Служба SSH не удержала подключение на порту \(Ports.local).")
                  })
    }
    init(store: ProfileStore, driver: any AgentDriver, localPort: Int = Ports.local,
         preflight: @escaping @Sendable (Profile) throws -> String,
         confirm: @escaping @Sendable (Profile) throws -> Void) {
        self.store = store; self.driver = driver; self.preflight = preflight; self.confirm = confirm
        self.localPort = localPort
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
        if before.active == after.active { try store.save(after); return }
        if var previous = before.active, let next = after.active {
            previous.name = next.name
            if previous == next { try store.save(after); return }
        }
        let legacy = before.legacyTunnel == true
        let label = paths.label(legacy), file = paths.plist(legacy)
        let old = FileManager.default.fileExists(atPath: file.path) ? try Data(contentsOf: file) : nil
        let loaded = driver.loaded(label)

        var confirmed = after.active
        if let candidate = after.active {
            confirmed?.egressIP = try preflight(candidate)
            if !loaded && Run.call("/usr/bin/nc", ["-z", "-G", "1", "127.0.0.1", String(localPort)], timeout: 2).ok {
                throw RelayError("Порт \(localPort) занят другим процессом. Текущее подключение не изменено.")
            }
        }
        let next = try after.active.map { try makePlist(for: $0, label: label) }
        let j = SwitchJournal(before: before, after: after, legacy: legacy, wasLoaded: loaded, oldPlist: old)
        if let old { try Run.atomic(old, at: paths.previousTunnel) }
        try Run.atomic(JSONEncoder().encode(j), at: paths.journal)
        do {
            try driver.stop(label)
            if let next, let profile = confirmed {
                try Run.atomic(next, at: file)
                try driver.boot(label, file: file)
                try confirm(profile)
            } else if old != nil {
                try FileManager.default.removeItem(at: file)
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
            if let active = before.active, loaded {
                do { try confirm(active) }
                catch {
                    throw RelayError("\(fault) Прежняя конфигурация восстановлена. Проверить её исходящий IP не удалось.")
                }
                throw RelayError("\(fault) Прежнее подключение восстановлено и проверено.")
            }
            throw RelayError(fault)
        }
        do { try FileManager.default.removeItem(at: paths.journal) }
        catch { RelayLog.lifecycle.error("Completed switch journal could not be removed; it will be reconciled at launch") }
    }

    public func reconnect(_ profiles: Profiles, verifyEgress: Bool = false) throws {
        guard let active = profiles.active else { throw RelayError("Выберите VPS перед переподключением.") }
        if verifyEgress && active.egressIP == nil { throw RelayError("Для активного VPS не задан исходящий IP.") }
        try recover()
        let legacy = profiles.legacyTunnel == true
        let file = store.paths.plist(legacy)
        let label = store.paths.label(legacy)
        if !FileManager.default.fileExists(atPath: file.path) {
            // Never recreate an imported legacy plist from guesses.
            guard active.hostPin != nil else { throw RelayError("Импортированная служба SSH не найдена. Настройте этот профиль заново.") }
            try Run.atomic(makePlist(for: active, label: label), at: file)
        }
        try driver.restart(label, file: file)
        if verifyEgress { try confirm(active) }
    }

    private func rollback(_ j: SwitchJournal) throws {
        let paths = store.paths, file = paths.plist(j.legacy), label = paths.label(j.legacy)
        try driver.stop(label)
        if let original = j.oldPlist {
            try Run.atomic(original, at: file)
            if j.wasLoaded { try driver.boot(label, file: file) }
        } else if FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.removeItem(at: file)
        }
        try store.save(j.before)
    }

    private func makePlist(for p: Profile, label: String) throws -> Data {
        let arguments = try SSH(paths: store.paths).arguments(p, forward: localPort)
        let plist: [String: Any] = [
            "Label": label, "ProgramArguments": [SSH.executable] + arguments,
            "RunAtLoad": true, "KeepAlive": true, "ThrottleInterval": 10,
        ]
        return try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    }
}
