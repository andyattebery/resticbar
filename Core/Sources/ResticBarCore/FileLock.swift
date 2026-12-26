import Foundation

/// A lock on a file, taken with flock. The kernel drops it when its process ends,
/// however it ends, so none can be left behind.
public final class FileLock {
    private var descriptor: Int32
    private let guardLock = NSLock()

    private init(descriptor: Int32) {
        self.descriptor = descriptor
    }

    deinit {
        unlock()
    }

    /// Takes the lock at once, or returns nil if another holder has it.
    public static func tryLock(at file: URL) -> FileLock? {
        let descriptor = open(file.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else { return nil }
        if flock(descriptor, LOCK_EX | LOCK_NB) == 0 {
            return FileLock(descriptor: descriptor)
        }
        close(descriptor)
        return nil
    }

    /// Takes the lock, trying five times a second for as long as another holder has it.
    /// Returns nil once `giveUp` says so.
    public static func lock(at file: URL, giveUp: () -> Bool = { false }) -> FileLock? {
        while true {
            if giveUp() { return nil }
            if let lock = tryLock(at: file) { return lock }
            Thread.sleep(forTimeInterval: 0.2)
        }
    }

    /// Takes the lock, trying for at most `patience` seconds. nil means it couldn't be had: the caller
    /// goes on without it rather than wait for good, since a helper that never ends is never started again.
    public static func lock(at file: URL, patience: TimeInterval) -> FileLock? {
        let end = Date().addingTimeInterval(patience)
        return tryLock(at: file) ?? lock(at: file, giveUp: { Date() >= end })
    }

    /// Whether another holder has the lock right now. It makes no file, and if it gets the lock
    /// it lets go at once: a reader uses it to tell a live run from a record that was left over.
    public static func isHeld(at file: URL) -> Bool {
        let descriptor = open(file.path, O_RDWR | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        if flock(descriptor, LOCK_NB | LOCK_EX) == 0 {
            flock(descriptor, LOCK_UN)
            return false
        }
        return errno == EWOULDBLOCK
    }

    public func unlock() {
        guardLock.lock()
        defer { guardLock.unlock() }
        guard descriptor >= 0 else { return }
        flock(descriptor, LOCK_UN)
        close(descriptor)
        descriptor = -1
    }
}
