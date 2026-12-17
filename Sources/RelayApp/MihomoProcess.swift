import Foundation
import RelayCore

@MainActor
final class MihomoProcess {
    private let child = Process()
    private let lifetime = Pipe()
    let token = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
    private(set) var checked = [String: String]()
    let publicKey: Data
    private var ready = false
    var isRunning: Bool { child.isRunning }

    init(bundle: Bundle, paths: Paths, gatewayPort: UInt16, domains: [String] = ClientRouting.domains) throws {
        let runtime = ClientRouting.runtime(paths)
        publicKey = try ClientRouting.identity(in: paths)
        let resolvedDomains = domains.isEmpty ? ClientRouting.domains : domains
        try Run.atomic(MihomoRouting.configuration(gatewayPort: gatewayPort, domains: resolvedDomains), at: runtime.appendingPathComponent("guard.json"))
        let helper = MihomoRouting.executable(in: bundle).deletingLastPathComponent().appendingPathComponent("client-relay")
        child.executableURL = helper
        child.arguments = [runtime.path, String(gatewayPort), String(ClientRouting.relayPort), String(ClientRouting.checkPort), token] + resolvedDomains
        child.standardInput = lifetime.fileHandleForReading
        let output = Pipe()
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        try child.run()
        try? lifetime.fileHandleForReading.close()
        try? output.fileHandleForWriting.close()
        Task.detached { [weak self] in
            do {
                for try await line in output.fileHandleForReading.bytes.lines {
                    let fields = line.split(separator: " ")
                    if fields.count == 3, fields[0] == "checked", ["chrome", "safari"].contains(fields[1]) {
                        await self?.record(String(fields[1]), String(fields[2]))
                    }
                }
            } catch {}
        }
    }

    private func record(_ client: String, _ nonce: String) { checked[client] = nonce }

    func stop() {
        try? lifetime.fileHandleForWriting.close()
        let deadline = ProcessInfo.processInfo.systemUptime + 0.8
        while child.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
            Thread.sleep(forTimeInterval: 0.04)
        }
        if child.isRunning {
            child.terminate()
            let termDeadline = ProcessInfo.processInfo.systemUptime + 0.4
            while child.isRunning && ProcessInfo.processInfo.systemUptime < termDeadline {
                Thread.sleep(forTimeInterval: 0.04)
            }
        }
        if child.isRunning {
            _ = Darwin.kill(child.processIdentifier, SIGKILL)
        }
    }

    func waitForListener() async -> Bool {
        if ready && child.isRunning { return true }
        let pid = child.processIdentifier
        ready = await Task.detached(priority: .utility) {
            let deadline = ContinuousClock.now.advanced(by: .seconds(4))
            repeat {
                if Self.ownsListeners(pid) { return true }
                try? await Task.sleep(for: .milliseconds(120))
            } while .now < deadline && !Task.isCancelled
            return false
        }.value
        return ready && child.isRunning
    }

    private nonisolated static func ownsListeners(_ pid: Int32) -> Bool {
        let router = Run.call("/usr/bin/pgrep", ["-P", String(pid), "-x", "mihomo"], timeout: 1)
        guard router.ok, let childPID = Int32(router.output.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        func ports(_ owner: Int32) -> [String] {
            Run.call("/usr/sbin/lsof", ["-nP", "-a", "-p", String(owner), "-iTCP", "-sTCP:LISTEN", "-Fn"],
                     timeout: 2).output.components(separatedBy: .newlines)
        }
        let listeners = ports(childPID)
        return listeners.contains("n127.0.0.1:\(MihomoRouting.port)") &&
               listeners.contains("n127.0.0.1:\(ClientRouting.desktopPort)") &&
               ports(pid).contains("n127.0.0.1:\(ClientRouting.relayPort)")
    }
}
