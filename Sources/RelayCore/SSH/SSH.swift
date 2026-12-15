import Foundation
import Darwin

public enum Authentication: Sendable {
    case password(String)
    case key(String)
}
struct SSH {
    let paths: Paths
    static let executable = "/usr/bin/ssh"
    func arguments(_ profile: Profile, forward: Int? = nil, password: Bool = false) throws -> [String] {
        guard profile.valid else { throw RelayError("Некорректный профиль SSH.") }
        var a = ["-T", "-p", String(profile.sshPort), "-l", profile.username,
                 "-o", "ConnectTimeout=6", "-o", "ConnectionAttempts=1",
                 "-o", "ServerAliveInterval=10", "-o", "ServerAliveCountMax=2",
                 "-o", "TCPKeepAlive=yes", "-o", "IPQoS=none",
                 "-o", "StrictHostKeyChecking=yes", "-o", "UpdateHostKeys=no",
                 "-o", "ControlMaster=no", "-o", "ControlPath=none", "-o", "ExitOnForwardFailure=yes"]
        if let blob = profile.hostPin {
            let pin = try HostKey(blob: blob).install(in: paths).path
            let escaped = pin.replacingOccurrences(of: "%", with: "%%").replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            guard !escaped.contains("${"), !escaped.contains(where: \.isNewline) else {
                throw RelayError("Путь к папке ключей сервера не поддерживается.")
            }
            a += ["-F", "/dev/null", "-o", "UserKnownHostsFile=\"\(escaped)\"", "-o", "GlobalKnownHostsFile=/dev/null",
                  "-o", "HostKeyAlias=\(HostKey.alias)", "-o", "HostKeyAlgorithms=ssh-ed25519",
                  "-o", "CheckHostIP=no", "-o", "LogLevel=ERROR"]
        }
        if password {
            a += ["-o", "BatchMode=no", "-o", "PreferredAuthentications=password", "-o", "NumberOfPasswordPrompts=1"]
        } else {
            a += ["-o", "BatchMode=yes", "-o", "PreferredAuthentications=publickey"]
            if let key = profile.identityFile {
                a += ["-o", "IdentitiesOnly=yes", "-o", "UseKeychain=yes", "-i", key]
            }
        }
        if let forward { a += ["-N", "-L", "127.0.0.1:\(forward):127.0.0.1:\(Ports.remote)"] }
        return a + ["--", profile.host]
    }

    func command(_ profile: Profile, auth: Authentication, script: String,
                 privileged: Bool = false, sudo: String? = nil, timeout: Double = 16) throws -> CommandResult {
        var p = profile
        let payload = Data(script.utf8).base64EncodedString()
        let command = "/bin/bash -c \"$(printf %s '\(payload)' | /usr/bin/base64 -d)\""
        let needsSudo = privileged && p.username != "root"
        let remote = needsSudo ? (sudo == nil ? "/usr/bin/sudo -n " : "/usr/bin/sudo -S -p '' ") + command : command
        let input = needsSudo ? sudo.map { $0 + "\n" } : nil
        switch auth {
        case .key(let file):
            p.identityFile = file
            return Run.call(Self.executable, try arguments(p) + [remote], input: input, timeout: timeout)
        case .password(let password):
            let args = try arguments(p, password: true) + [remote]
            return try Askpass.withPassword(password) { env in
                Run.call(Self.executable, args, input: input, environment: env, timeout: timeout)
            }
        }
    }
    static func checked(_ result: CommandResult, _ activity: String) throws {
        guard !result.ok else { return }
        let s = result.output.lowercased()
        let explanation: String
        if result.timedOut { explanation = "Истекло время ожидания. Проверьте сеть VPS и порт SSH." }
        else if s.contains("remote host identification has changed") || s.contains("host key verification failed") || s.contains("no ed25519 host key is known") { explanation = "Ключ SSH сервера не совпадает с подтверждённым отпечатком." }
        else if s.contains("permission denied") && (s.contains("publickey") || s.contains("password")) { explanation = "Сервер отклонил пароль или SSH-ключ." }
        else if s.contains("sudo:") { explanation = "Нужны права администратора. Проверьте доступ к sudo и пароль." }
        else if s.contains("connection refused") { explanation = "Порт SSH отклонил подключение." }
        else if s.contains("could not resolve") { explanation = "Не удалось найти IP по имени сервера." }
        else if s.contains("timed out") || s.contains("no route to host") { explanation = "Сервер недоступен по SSH." }
        else if s.contains("rd:unsupported") { explanation = "Поддерживаются Ubuntu 22.04, 24.04, 26.04 и Debian 12 с systemd." }
        else if s.contains("rd:changed") { explanation = "Конфигурация Tinyproxy изменилась во время настройки. Проверьте её и повторите попытку." }
        else if s.contains("rd:unsafe") { explanation = "Tinyproxy должен слушать только 127.0.0.1:8888. Проверка не прошла." }
        else if s.contains("rd:apt") { explanation = "Не удалось установить пакеты. Проверьте блокировки apt, репозитории и доступ VPS в интернет." }
        else if s.contains("rd:egress") { explanation = "Tinyproxy не смог подключиться к сервису проверки IP по HTTPS." }
        else if s.contains("rd:busy") { explanation = "На этом VPS уже выполняется другая настройка Tinyproxy." }
        else { explanation = "Операция завершилась с кодом \(result.status). Проверьте SSH, sudo и журнал службы на VPS." }
        throw RelayError("\(activity): \(explanation)")
    }
    func candidate(_ profile: Profile) throws -> Probe {
        try candidateSession(profile, detectLocale: false).probe
    }

    func candidateWithLocale(_ profile: Profile) throws -> (probe: Probe, locale: ServerLocale?) {
        try candidateSession(profile, detectLocale: true)
    }

    private func candidateSession(_ profile: Profile, detectLocale: Bool) throws -> (probe: Probe, locale: ServerLocale?) {
        let port = try Self.temporaryPort()
        let args = try arguments(profile, forward: port)
        let child = Process(); child.executableURL = URL(fileURLWithPath: Self.executable); child.arguments = args
        let errors = Pipe()
        child.standardInput = FileHandle.nullDevice; child.standardOutput = FileHandle.nullDevice
        child.standardError = errors
        try child.run()
        defer {
            if child.isRunning { Darwin.kill(child.processIdentifier, SIGTERM) }
            child.waitUntilExit()
        }
        // A refused local connection returns immediately while SSH is still authenticating.
        let deadline = ProcessInfo.processInfo.systemUptime + 15
        var attempt = 0
        while child.isRunning {
            let probe = Probe.measure(port: port, timeout: 3, expectedIP: profile.egressIP, attempt: attempt)
            attempt += 1
            if probe.ip != nil && child.isRunning {
                try probe.require(profile.egressIP)
                let locale = detectLocale ? ServerLocaleDetector.detect(port: port, timeout: 5) : nil
                return (probe, locale)
            }
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            if remaining <= 0 {
                if !child.isRunning { break }
                throw RelayError("Истекло время проверки SSH-туннеля. \(probe.detail)")
            }
            Thread.sleep(forTimeInterval: min(0.4, remaining))
        }
        let output = errors.fileHandleForReading.availableData
        try Self.checked(.init(status: child.terminationStatus, output: String(decoding: output, as: UTF8.self), timedOut: false),
                         "SSH-туннель")
        throw RelayError("Тестовый SSH-туннель закрылся до завершения проверки.")
    }

    static func temporaryPort() throws -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw RelayError("Не удалось открыть сокет для теста.") }
        defer { close(fd) }
        var a = sockaddr_in(); a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); a.sin_family = sa_family_t(AF_INET)
        a.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(fd, $0, size) == 0 && getsockname(fd, $0, &size) == 0
        }}
        guard ok else { throw RelayError("Не удалось выделить порт для теста.") }
        return Int(UInt16(bigEndian: a.sin_port))
    }
}
