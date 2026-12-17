import AppKit
import Foundation
import RelayCore

enum IsolatedAgentKind: String, CaseIterable, Identifiable, Sendable {
    case claude, codex, gemini, opencode, bash

    var id: Self { self }
    var title: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex CLI"
        case .gemini: return "Gemini CLI"
        case .opencode: return "OpenCode"
        case .bash: return "Linux Bash"
        }
    }
}

enum IsolationRuntime: String, CaseIterable, Identifiable, Sendable {
    case auto, appleContainer = "apple-container", docker

    var id: Self { self }
    var title: String {
        switch self {
        case .auto: return "Авто (Docker)"
        case .appleContainer: return "Apple Container"
        case .docker: return "Docker"
        }
    }
}

enum WorkspaceMountMode: String, CaseIterable, Identifiable, Sendable {
    case rw, ro
    var id: Self { self }
    var title: String { self == .rw ? "Чтение и запись" : "Только чтение" }
}

@MainActor
final class IsolationManager: ObservableObject {
    @Published var selectedService: ProxyService = .claude {
        didSet {
            if oldValue != selectedService { restartGateway() }
        }
    }
    @Published var selectedAgent: IsolatedAgentKind = .claude
    @Published var selectedRuntime: IsolationRuntime = .auto
    @Published var workspaceURL: URL?
    @Published var workspaceMode: WorkspaceMountMode = .rw
    @Published var networkEnabled = true {
        didSet { applyNetworkState() }
    }
    @Published private(set) var gatewayPort: UInt16?
    @Published var error: String?

    private let paths: Paths
    private let demo: Bool
    private var gateway: GuardGateway?
    private var proofs: [ProxyService: RouteProof] = [:]

    init(paths: Paths = Paths(), demo: Bool) {
        self.paths = paths
        self.demo = demo
    }

    nonisolated static func endpointFile(in paths: Paths) -> URL {
        paths.root.appendingPathComponent("isolation-guard.json")
    }

    nonisolated static func validateWorkspace(_ url: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> URL {
        let rawPath = url.path
        if rawPath.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) ||
            rawPath.contains(",") || rawPath.contains(":") {
            throw RelayError("Путь папки содержит недопустимые символы (управляющие символы, «,» или «:»).")
        }
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        let resolvedHome = home.resolvingSymlinksInPath().standardizedFileURL
        let resolvedTmp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL
        let path = resolved.path
        if path.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) ||
            path.contains(",") || path.contains(":") {
            throw RelayError("Путь папки содержит недопустимые символы (управляющие символы, «,» или «:»).")
        }
        let insideHome = path.hasPrefix(resolvedHome.path + "/")
        let insideTemp = path.hasPrefix(resolvedTmp.path + "/")
        guard insideHome || insideTemp else {
            throw RelayError("Выберите папку проекта внутри домашнего каталога или временного каталога.")
        }
        if insideHome {
            let relative = String(path.dropFirst(resolvedHome.path.count + 1))
            if relative.hasPrefix(".") {
                throw RelayError("Скрытые каталоги (~/.ssh, ~/.claude и т. п.) нельзя передавать в контейнер.")
            }
        }
        let sensitiveRoots = [
            resolvedHome.appendingPathComponent("Library").path,
            resolvedHome.appendingPathComponent("RelayDesk Backup").path,
        ]
        if sensitiveRoots.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
            throw RelayError("Каталоги библиотеки Mac и резервных копий нельзя передавать в контейнер.")
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
            throw RelayError("Выбранная папка проекта недоступна.")
        }
        return resolved
    }

    func start() {
        guard !demo, gateway == nil else { return }
        startGateway()
    }

    func stop() {
        gateway?.revoke()
        gateway?.stop()
        gateway = nil
        gatewayPort = nil
        try? FileManager.default.removeItem(at: Self.endpointFile(in: paths))
    }

    func updateProof(_ proof: RouteProof) {
        proofs[proof.service] = proof
        if proof.service == selectedService {
            applyNetworkState()
        }
    }

    func invalidate(_ services: Set<ProxyService> = Set(ProxyService.allCases)) {
        for service in services {
            proofs.removeValue(forKey: service)
        }
        if services.contains(selectedService) {
            gateway?.revoke()
        }
    }

    func selectWorkspace(_ url: URL) {
        do {
            workspaceURL = try Self.validateWorkspace(url)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    func commandString(executable: String, profiles: Profiles) -> String? {
        if networkEnabled && gatewayPort == nil {
            return nil
        }
        var args: [String] = [
            Run.quote(executable),
            ProtectedClaude.isolatedAgentFlag
        ]
        if networkEnabled, let gatewayPort {
            args.append("--gateway=\(gatewayPort)")
        } else {
            args.append("--offline")
        }
        args.append("--agent=\(selectedAgent.rawValue)")
        args.append("--runtime=\(selectedRuntime.rawValue)")
        if let workspaceURL {
            args.append("--workspace=\(Run.quote(workspaceURL.path))")
            args.append("--workspace-mode=\(workspaceMode.rawValue)")
        }
        if profiles.privacy.syncServerLocale, let locale = profiles.active(for: selectedService)?.locale {
            if let tz = locale.timezone { args.append("--tz=\(Run.quote(tz))") }
            if let posix = locale.posixLocale { args.append("--lang=\(Run.quote(posix))") }
        }
        return args.joined(separator: " ")
    }

    func launchInTerminal(executable: String, profiles: Profiles) {
        guard let cmd = commandString(executable: executable, profiles: profiles) else {
            error = "Шлюз изоляции ещё запускается или маршрут не подтверждён."
            return
        }
        let launcherURL = paths.root.appendingPathComponent("isolation-launch.command")
        let scriptBody = "#!/bin/zsh\nexec \(cmd)\n"
        do {
            try Run.atomic(Data(scriptBody.utf8), at: launcherURL, permissions: 0o700)
        } catch {
            self.error = "Не удалось подготовить скрипт запуска терминала."
            return
        }
        let appleScript = "tell application \"Terminal\"\nactivate\ndo script \(quotedAppleScriptString(Run.quote(launcherURL.path)))\nend tell"
        let res = Run.call("/usr/bin/osascript", ["-e", appleScript], timeout: 5)
        if !res.ok {
            error = "Не удалось открыть Terminal.app. Скопируйте команду и запустите вручную."
        }
    }

    private func quotedAppleScriptString(_ raw: String) -> String {
        let escaped = raw.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    private func restartGateway() {
        stop()
        if !demo { startGateway() }
    }

    private func startGateway() {
        let port = UInt16(selectedService.port)
        let paths = self.paths
        let gw = GuardGateway(upstreamPort: port) { [weak self] event in
            Task { @MainActor in
                guard let self else { return }
                switch event {
                case .ready(let assignedPort):
                    self.gatewayPort = assignedPort
                    let endpoint = GuardEndpoint(port: assignedPort)
                    try? Run.atomic(JSONEncoder().encode(endpoint), at: Self.endpointFile(in: paths), permissions: 0o600)
                    self.applyNetworkState()
                case .unavailable(let msg):
                    self.error = "Шлюз изоляции недоступен: \(msg)"
                    self.gatewayPort = nil
                    try? FileManager.default.removeItem(at: Self.endpointFile(in: paths))
                case .blocked, .expired:
                    break
                }
            }
        }
        gateway = gw
        gw.start()
    }

    private func applyNetworkState() {
        guard let gateway else { return }
        guard networkEnabled, let proof = proofs[selectedService], proof.service == selectedService,
              proof.verdict == .allowed, proof.until > .now else {
            gateway.revoke()
            return
        }
        gateway.allow(until: proof.until)
    }
}
