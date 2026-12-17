import Foundation
import Darwin

public enum UpstreamRunner {
    public static func availableInterfaces() -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(first) }
        var names = Set<String>()
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            let flags = Int32(entry.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_RUNNING != 0, flags & IFF_LOOPBACK == 0,
                  let address = entry.ifa_addr, Int32(address.pointee.sa_family) == AF_INET else { continue }
            let name = String(cString: entry.ifa_name)
            if UpstreamConfig.isPhysicalInterface(name) { names.insert(name) }
        }
        return names.sorted()
    }

    public static func mihomoExecutable() throws -> URL {
        let bundled = MihomoRouting.executable(in: .main)
        if FileManager.default.isExecutableFile(atPath: bundled.path) { return bundled }
        let distFallback = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("dist/RelayDesk.app/Contents/Helpers/mihomo")
        if FileManager.default.isExecutableFile(atPath: distFallback.path) { return distFallback }
        throw RelayError("Встроенный маршрутизатор Mihomo не найден в RelayDesk.app.")
    }

    public static func installStableMihomo(into paths: Paths) throws -> URL {
        let source = try mihomoExecutable().resolvingSymlinksInPath()
        let helpersDir = paths.root.appendingPathComponent("Helpers", isDirectory: true)
        try FileManager.default.createDirectory(at: helpersDir, withIntermediateDirectories: true)
        let dest = helpersDir.appendingPathComponent("mihomo")
        let srcData = try Data(contentsOf: source)
        let existingData = try? Data(contentsOf: dest)
        if existingData != srcData || !FileManager.default.isExecutableFile(atPath: dest.path) {
            try Run.atomic(srcData, at: dest, permissions: 0o755)
        }
        return dest
    }

    public static func test(_ profile: Profile, paths: Paths, secretOverride: String? = nil) throws -> (probe: Probe, locale: ServerLocale?) {
        guard profile.isExternalProxy else {
            throw RelayError("Профиль не является внешним прокси.")
        }
        if let name = profile.upstream?.directInterface, !availableInterfaces().contains(name) {
            throw RelayError("Выбранная сеть недоступна. В разделе «Подключение к серверу» выберите другую сеть.")
        }
        let mihomo = try mihomoExecutable()
        let port = try reserveLoopbackPort()
        let secret = secretOverride ?? UpstreamSecretStore.load(for: profile.id, paths: paths)
        let configData = try MihomoUpstreamConfig.data(profile: profile, secret: secret, listenPort: port)
        let tempConfig = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaydesk-upstream-\(UUID().uuidString).json")
        try Run.atomic(configData, at: tempConfig, permissions: 0o600)
        defer { try? FileManager.default.removeItem(at: tempConfig) }

        let child = Process()
        child.executableURL = mihomo
        child.arguments = ["-f", tempConfig.path]
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        try child.run()
        defer {
            if child.isRunning { child.terminate() }
            child.waitUntilExit()
        }

        let deadline = ProcessInfo.processInfo.systemUptime + 6
        var ready = false
        while ProcessInfo.processInfo.systemUptime < deadline && child.isRunning {
            if Run.call("/usr/bin/nc", ["-z", "-G", "1", "127.0.0.1", String(port)], timeout: 1).ok {
                ready = true
                break
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        guard ready, child.isRunning else {
            throw RelayError("Локальный прокси Mihomo не запустился. Проверьте настройки ссылки.")
        }

        let probe = Probe.monitor(port: port, expectedIP: profile.egressIP, allowIPv4Discovery: true)
        if probe.ip == nil {
            let hint = profile.upstream?.proto == .vless && profile.upstream?.directInterface == nil
                ? " Если включён VPN, в меню «Подключение к серверу» можно выбрать прямое подключение."
                : " Проверьте доступность сервера, порт и параметры прокси."
            throw RelayError(probe.proxyResponded
                ? "Локальный прокси ответил, но проверить исходящий IP через сервер не удалось." + hint
                : "Локальный прокси не принял HTTPS-соединение. Повторите проверку.")
        }
        try probe.require(profile.egressIP)
        let locale = ServerLocaleDetector.detect(port: port, timeout: 5)
        return (probe, locale)
    }

    public static func test(_ profile: Profile, paths: Paths) throws -> Probe {
        try test(profile, paths: paths, secretOverride: nil).probe
    }

    private static func reserveLoopbackPort() throws -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw RelayError("Не удалось открыть локальный сокет для проверки прокси.") }
        defer { Darwin.close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else { throw RelayError("Не удалось зарезервировать локальный порт.") }
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let got = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(fd, $0, &len)
            }
        }
        guard got == 0 else { throw RelayError("Не удалось определить выделенный порт.") }
        return Int(UInt16(bigEndian: addr.sin_port))
    }
}
