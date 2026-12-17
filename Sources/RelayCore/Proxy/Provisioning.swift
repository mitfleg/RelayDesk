import Foundation

public enum SetupStage: String, CaseIterable, Sendable {
    case connecting = "Подключение", authentication = "Аутентификация", verifying = "Проверка сервера"
    case installing = "Установка прокси", configuring = "Настройка SSH", testing = "Проверка исходящего IP", ready = "Готово"
}

public struct Inspection: Sendable {
    let hash: String
    public let unmanaged: Bool
    public var existing: Bool { hash != "missing" }
}

public struct Provisioner: Sendable {
    public let paths: Paths
    public init(_ paths: Paths = Paths()) { self.paths = paths }
    private var ssh: SSH { SSH(paths: paths) }

    public func inspect(_ p: Profile, auth: Authentication, sudo: String?, stage: (SetupStage) -> Void) throws -> Inspection {
        stage(.authentication)
        let authTest = try ssh.command(p, auth: auth, script: "printf 'RD:AUTH\\n'")
        try SSH.checked(authTest, "Вход по SSH")
        guard authTest.output.split(whereSeparator: \.isNewline).contains("RD:AUTH") else { throw RelayError("Вход по SSH не открыл командную оболочку.") }
        stage(.verifying)
        let result = try ssh.command(p, auth: auth, script: Self.script("inspect"), privileged: true, sudo: sudo)
        try SSH.checked(result, "Проверка VPS")
        let lines = result.output.split(whereSeparator: \.isNewline)
        guard let hash = lines.first(where: { $0.hasPrefix("RD:CONFIG=") }).map({ String($0.dropFirst(10)) }),
              hash == "missing" || (hash.count == 64 && hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })) else {
            throw RelayError("Не удалось определить конфигурацию Tinyproxy на VPS.")
        }
        return Inspection(hash: hash, unmanaged: lines.contains("RD:EXISTING"))
    }

    public func provision(_ p: Profile, auth: Authentication, sudo: String?, inspection: Inspection,
                          replaceExisting: Bool, stage: (SetupStage) -> Void) throws -> (Profile, Probe) {
        guard p.hostPin != nil else { throw RelayError("Подтвердите ключ сервера SSH перед настройкой.") }
        stage(.installing)
        let script = "expected_hash=\(Run.quote(inspection.hash))\nmode=\(inspection.unmanaged && !replaceExisting ? "reuse" : "install")\n" + (try Self.script("install"))
        let result = try ssh.command(p, auth: auth, script: script, privileged: true, sudo: sudo, timeout: 480)
        try SSH.checked(result, inspection.unmanaged && !replaceExisting ? "Проверка установленного прокси" : "Настройка Tinyproxy")
        guard result.output.split(whereSeparator: \.isNewline).contains("RD:READY") else { throw RelayError("VPS не подтвердил, что Tinyproxy готов к работе.") }

        stage(.configuring)
        let privateKey = try forwardingKey(p)
        let publicText = try String(contentsOfFile: privateKey.path + ".pub", encoding: .utf8)
        let fields = publicText.split(whereSeparator: \.isWhitespace)
        guard fields.count >= 2, fields[0] == "ssh-ed25519", HostKey.validBlob(String(fields[1])) else {
            throw RelayError("Не удалось проверить локальный SSH-ключ.")
        }
        let entry = "restrict,port-forwarding,permitopen=\"127.0.0.1:8888\",command=\"/bin/false\" \(fields[0]) \(fields[1]) RelayDesk"
        let enroll = """
        set -eu
        umask 077
        mkdir -p "$HOME/.ssh"
        touch "$HOME/.ssh/authorized_keys"
        chmod go-w "$HOME/.ssh"
        chmod 600 "$HOME/.ssh/authorized_keys"
        exec 9>"$HOME/.ssh/.relaydesk.lock"
        flock 9
        key=\(Run.quote(entry))
        grep -Fxq -- "$key" "$HOME/.ssh/authorized_keys" || printf '\\n%s\\n' "$key" >> "$HOME/.ssh/authorized_keys"
        printf 'RD:KEY\\n'
        """
        let enrolled = try ssh.command(p, auth: auth, script: enroll)
        try SSH.checked(enrolled, "Добавление SSH-ключа")
        guard enrolled.output.split(whereSeparator: \.isNewline).contains("RD:KEY") else { throw RelayError("VPS не подтвердил добавление ключа туннеля.") }
        var completed = p; completed.identityFile = privateKey.path
        stage(.testing)
        let (probe, detectedLocale) = try ssh.candidateWithLocale(completed)
        completed.egressIP = probe.ip
        if completed.locale == nil { completed.locale = detectedLocale }
        return (completed, probe)
    }

    public func test(_ profile: Profile) throws -> Probe {
        if profile.isExternalProxy {
            return try UpstreamRunner.test(profile, paths: paths)
        }
        return try ssh.candidate(profile)
    }
    public func detectLocale(_ profile: Profile) throws -> (probe: Probe, locale: ServerLocale?) {
        if profile.isExternalProxy {
            return try UpstreamRunner.test(profile, paths: paths, secretOverride: nil)
        }
        return try ssh.candidateWithLocale(profile)
    }

    private func forwardingKey(_ profile: Profile) throws -> URL {
        let folder = paths.keys
        let name = HostKey.digest("\(profile.destination)|\(profile.hostPin ?? "")")
        let key = folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if !FileManager.default.fileExists(atPath: key.path) {
            let result = Run.call("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-C", "RelayDesk", "-f", key.path], timeout: 8)
            try SSH.checked(result, "Локальный ключ туннеля")
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: key.path)
        let derived = Run.call("/usr/bin/ssh-keygen", ["-y", "-P", "", "-f", key.path], timeout: 5)
        try SSH.checked(derived, "Чтение ключа туннеля")
        try Run.atomic(Data(derived.output.utf8), at: URL(fileURLWithPath: key.path + ".pub"))
        return key
    }

    static func script(_ name: String) throws -> String {
        guard let file = Bundle.main.url(forResource: name, withExtension: "sh", subdirectory: "ServerSetup") ?? Bundle.module.url(forResource: name, withExtension: "sh") else {
            throw RelayError("В сборке не найдены скрипты для настройки VPS.")
        }
        return try String(contentsOf: file, encoding: .utf8)
    }
}
