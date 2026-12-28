import Foundation

/// Interprocess lock shared by the app and CLI. Scheduling and storage choose their own lock files.
public final class ExclusiveFileLock: @unchecked Sendable {
    private let mutex = NSLock()
    private var fd: Int32

    private init(fd: Int32) { self.fd = fd }

    public static func tryAcquire(at url: URL) -> ExclusiveFileLock? {
        try? acquire(at: url, flags: LOCK_EX | LOCK_NB)
    }

    static func withLock<T>(at url: URL, _ body: () throws -> T) throws -> T {
        let lock = try acquire(at: url, flags: LOCK_EX)
        defer { lock.release() }
        return try body()
    }

    private static func acquire(at url: URL, flags: Int32) throws -> ExclusiveFileLock {
        let fd = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw StoreError.io("无法打开锁文件") }
        guard flock(fd, flags) == 0 else {
            close(fd)
            throw StoreError.io("无法加锁")
        }
        return ExclusiveFileLock(fd: fd)
    }

    public func release() {
        mutex.lock()
        defer { mutex.unlock() }
        guard fd >= 0 else { return }
        flock(fd, LOCK_UN)
        close(fd)
        fd = -1
    }

    deinit { release() }
}
