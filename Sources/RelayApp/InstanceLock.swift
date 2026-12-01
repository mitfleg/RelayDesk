import Foundation
import Darwin
import RelayCore

final class InstanceLock {
    private let fd: Int32
    init(paths: Paths) throws {
        try FileManager.default.createDirectory(at: paths.root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(paths.root.appendingPathComponent("instance.lock").path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw RelayError("Не удалось открыть локальную папку RelayDesk.") }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw RelayError("RelayDesk уже запущен.")
        }
        self.fd = fd
    }
    deinit { close(fd) }
}
