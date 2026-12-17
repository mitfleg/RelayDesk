import Foundation

protocol PowerAgentDriver: AgentDriver {
    func disabledLabels() throws -> Set<String>
    func setEnabled(_ enabled: Bool, label: String) throws
}

public struct ProxyPower: Sendable {
    private enum Service: String, Codable, CaseIterable {
        case ssh, geminiSSH, bbSSH, importedSSH, importedPAC

        var label: String {
            switch self {
            case .ssh: return Paths.tunnelLabel
            case .geminiSSH: return Paths.geminiTunnelLabel
            case .bbSSH: return Paths.bbTunnelLabel
            case .importedSSH: return Paths.legacyTunnelLabel
            case .importedPAC: return Paths.legacyPACLabel
            }
        }
    }

    private struct SavedService: Codable {
        let service: Service
        let wasLoaded: Bool
        let wasDisabled: Bool
    }

    private let paths: Paths
    private let driver: any PowerAgentDriver
    private var stateFile: URL { paths.root.appendingPathComponent("proxy-off.json") }

    public init(paths: Paths) { self.init(paths: paths, driver: Launchd()) }

    init(paths: Paths, driver: any PowerAgentDriver) {
        self.paths = paths
        self.driver = driver
    }

    public var isSuspended: Bool { FileManager.default.fileExists(atPath: stateFile.path) }

    public func suspend(_ profiles: Profiles) throws {
        if isSuspended {
            try enforceSuspension()
            return
        }

        let services: [Service] = (profiles.legacyTunnel == true ? [.importedSSH, .importedPAC] : [.ssh]) + [.geminiSSH, .bbSSH]
        let candidates = services.compactMap { service -> (Service, Bool)? in
            let loaded = driver.loaded(service.label)
            return loaded || FileManager.default.fileExists(atPath: plist(service).path) ? (service, loaded) : nil
        }
        guard !candidates.isEmpty else { return }

        let disabled = try driver.disabledLabels()
        let saved = candidates.map { candidate in
            let readable = FileManager.default.isReadableFile(atPath: plist(candidate.0).path)
            return SavedService(service: candidate.0, wasLoaded: candidate.1 && readable, wasDisabled: disabled.contains(candidate.0.label))
        }
        for job in saved where job.wasLoaded {
            guard FileManager.default.isReadableFile(atPath: plist(job.service).path) else {
                throw RelayError("Файл службы \(job.service.label) недоступен. Служба нужна для повторного подключения.")
            }
        }
        try Run.atomic(JSONEncoder().encode(saved), at: stateFile)

        do {
            try stop(saved)
        } catch {
            let original = error
            do {
                try restore(saved, selectedTunnels: [])
                try FileManager.default.removeItem(at: stateFile)
            } catch {
                throw RelayError("Не удалось выключить все службы или полностью восстановить подключение. Повторите команду или включите прокси.")
            }
            throw original
        }
    }

    public func enforceSuspension() throws {
        if let saved = try readState() { try stop(saved) }
    }

    public func resume(_ profiles: Profiles) throws {
        guard let saved = try readState() else { return }
        var selected = Set<Service>()
        if profiles.active != nil { selected.insert(profiles.legacyTunnel == true ? .importedSSH : .ssh) }
        if profiles.gemini != nil { selected.insert(.geminiSSH) }
        if profiles.bb != nil { selected.insert(.bbSSH) }
        do {
            try restore(saved, selectedTunnels: selected)
            try FileManager.default.removeItem(at: stateFile)
        } catch {
            do { try stop(saved) }
            catch {
                throw RelayError("Не удалось запустить службы или снова их остановить. Проверьте состояние прокси и повторите команду.")
            }
            throw error
        }
    }

    private func readState() throws -> [SavedService]? {
        guard isSuspended else { return nil }
        let saved = try JSONDecoder().decode([SavedService].self, from: Data(contentsOf: stateFile))
        let services = Set(saved.map(\.service))
        guard !services.isEmpty, services.count == saved.count,
              !(services.contains(.ssh) && (services.contains(.importedSSH) || services.contains(.importedPAC))) else {
            throw RelayError("Не удалось прочитать сохранённое состояние прокси.")
        }
        return saved
    }

    private func plist(_ service: Service) -> URL {
        paths.home.appendingPathComponent("Library/LaunchAgents/\(service.label).plist")
    }

    private func stop(_ saved: [SavedService]) throws {
        for job in saved {
            try driver.setEnabled(false, label: job.service.label)
        }
        for job in saved {
            try driver.stop(job.service.label)
        }
    }

    private func restore(_ saved: [SavedService], selectedTunnels: Set<Service>) throws {
        for job in saved {
            let label = job.service.label
            let shouldLoad = job.wasLoaded || (!job.wasDisabled && selectedTunnels.contains(job.service))
            if !job.wasDisabled || shouldLoad {
                try driver.setEnabled(true, label: label)
            }
            if shouldLoad && !driver.loaded(label) && FileManager.default.isReadableFile(atPath: plist(job.service).path) {
                try driver.boot(label, file: plist(job.service))
            }
            if job.wasDisabled && shouldLoad {
                try driver.setEnabled(false, label: label)
            }
        }
    }
}
