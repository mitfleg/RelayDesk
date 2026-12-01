import Foundation
import Darwin
import OSLog

public enum RelayLog {
    public static let lifecycle = Logger(subsystem: "app.relaydesk.mac", category: "lifecycle")
}

public struct CommandResult: Sendable {
    public let status: Int32
    public let output: String
    public let timedOut: Bool
    public var ok: Bool { status == 0 && !timedOut }
}
public enum Run {
    public static func call(_ executable: String, _ arguments: [String], input: String? = nil,
                            environment: [String: String] = [:], timeout: Double = 12) -> CommandResult {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: executable)
        child.arguments = arguments
        child.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        let stream = Pipe(), stdin = input == nil ? nil : Pipe()
        if let stdin { _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) }

        child.standardOutput = stream; child.standardError = stream
        child.standardInput = stdin.map { $0 as Any } ?? FileHandle.nullDevice
        do { try child.run() } catch { return .init(status: -1, output: "", timedOut: false) }
        if let input, let stdin {
            // Bounded payload. Write on a separate queue so the deadline also covers blocked stdin.
            DispatchQueue.global(qos: .utility).async {
                try? stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8))
                try? stdin.fileHandleForWriting.close()
            }
        }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        let fd = stream.fileHandleForReading.fileDescriptor
        defer { try? stream.fileHandleForReading.close() }
        var bytes = Data(), buffer = [UInt8](repeating: 0, count: 8192)
        let cap = 192 * 1024
        var eof = false
        while ProcessInfo.processInfo.systemUptime < deadline {
            if eof {
                if !child.isRunning { break }
                Thread.sleep(forTimeInterval: 0.02); continue
            }
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            if poll(&descriptor, 1, 100) > 0 {
                let count = Darwin.read(fd, &buffer, buffer.count)
                if count > 0 {
                    bytes.append(contentsOf: buffer.prefix(count))
                    if bytes.count > cap { bytes.removeFirst(bytes.count - cap) }
                } else if count == 0 { eof = true }
            } else if !child.isRunning { break }
        }
        let expired = ProcessInfo.processInfo.systemUptime >= deadline && (child.isRunning || !eof)
        if child.isRunning { Darwin.kill(child.processIdentifier, SIGKILL) }
        child.waitUntilExit()
        return .init(status: child.terminationStatus, output: String(decoding: bytes, as: UTF8.self), timedOut: expired)
    }
    public static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    public static func atomic(_ data: Data, at path: URL, permissions: Int = 0o600) throws {
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        var characters = Array(path.deletingLastPathComponent().appendingPathComponent(".relaydesk.XXXXXX").path.utf8CString)
        let fd = mkstemp(&characters)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let temporary = String(cString: characters)
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close(); _ = unlink(temporary) }
        guard fchmod(fd, mode_t(permissions)) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        try handle.write(contentsOf: data)
        try handle.synchronize()
        guard rename(temporary, path.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    }
}
