import Foundation
#if os(Windows)
import WinSDK
#endif

/// Interprocess lock shared by the app and CLI. Scheduling and storage choose their own lock files.
public final class ExclusiveFileLock: @unchecked Sendable {
    private let mutex = NSLock()
    #if os(Windows)
    private var handle: HANDLE?
    private init(handle: HANDLE) { self.handle = handle }
    #else
    private var fd: Int32
    private init(fd: Int32) { self.fd = fd }
    #endif

    public static func tryAcquire(at url: URL) -> ExclusiveFileLock? {
        try? acquire(at: url, wait: false)
    }

    static func withLock<T>(at url: URL, _ body: () throws -> T) throws -> T {
        let lock = try acquire(at: url, wait: true)
        defer { lock.release() }
        return try body()
    }

    private static func acquire(at url: URL, wait: Bool) throws -> ExclusiveFileLock {
        #if os(Windows)
        // A synchronous, non-inheritable handle: LockFileEx waits in the kernel unless FAIL_IMMEDIATELY
        // is set. Share read/write so contenders can open the same file, but not delete/replace it.
        let handle: HANDLE? = try url.withUnsafeFileSystemRepresentation { path in
            guard let path else { throw StoreError.io("无法解析锁文件路径") }
            return String(cString: path).withCString(encodedAs: UTF16.self) {
                CreateFileW($0, DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE), DWORD(FILE_SHARE_READ) | DWORD(FILE_SHARE_WRITE),
                            nil, DWORD(OPEN_ALWAYS), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
            }
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { throw StoreError.io("无法打开锁文件") }
        let flags = DWORD(LOCKFILE_EXCLUSIVE_LOCK) | (wait ? 0 : DWORD(LOCKFILE_FAIL_IMMEDIATELY))
        var offset = OVERLAPPED() // Lock [0,1), even if the lock file is empty.
        guard LockFileEx(handle, flags, 0, 1, 0, &offset) else {
            CloseHandle(handle)
            throw StoreError.io("无法加锁")
        }
        return ExclusiveFileLock(handle: handle)
        #else
        let fd = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw StoreError.io("无法打开锁文件") }
        guard flock(fd, wait ? LOCK_EX : LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw StoreError.io("无法加锁")
        }
        return ExclusiveFileLock(fd: fd)
        #endif
    }

    public func release() {
        mutex.lock()
        defer { mutex.unlock() }
        #if os(Windows)
        guard let handle else { return }
        var offset = OVERLAPPED()
        UnlockFileEx(handle, 0, 1, 0, &offset)
        CloseHandle(handle)
        self.handle = nil
        #else
        guard fd >= 0 else { return }
        flock(fd, LOCK_UN)
        close(fd)
        fd = -1
        #endif
    }

    deinit { release() }
}
