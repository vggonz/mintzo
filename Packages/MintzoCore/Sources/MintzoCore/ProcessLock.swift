import Foundation

#if canImport(Darwin)
    import Darwin
#else
    import Glibc
#endif

/// An exclusive lock between processes (the app and its notification extension), kept in a file.
///
/// The lock belongs to the open file, so two instances contend even inside one process, and the system drops it when
/// the process dies: a killed extension can never leave the app waiting for ever.
///
/// The files live in the shared container, and iOS kills (0xDEAD10CC) a process it suspends while it holds a lock on one
/// of them, so whatever is still held when the process is about to be suspended is let go of by `releaseAllHeld()`.
public final class ProcessLock: @unchecked Sendable {
    /// The locks held now. Weak, so a lock its owner dropped without releasing it still goes away with the object.
    private final class Held: @unchecked Sendable {
        struct Entry { weak var lock: ProcessLock? }
        let state = NSLock()
        var entries: [ObjectIdentifier: Entry] = [:]
    }

    private static let held = Held()

    private let path: String
    private let state = NSLock()
    private var descriptor: Int32 = -1

    public init(url: URL) {
        path = url.path
    }

    deinit { release() }

    public var isHeld: Bool {
        state.lock()
        defer { state.unlock() }
        return descriptor >= 0
    }

    /// Takes the lock if nobody else holds it. Taking it again while this instance holds it succeeds without effect.
    public func tryAcquire() -> Bool {
        state.lock()
        defer { state.unlock() }
        if descriptor >= 0 { return true }
        let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            return false
        }
        descriptor = fd
        Self.held.state.withLock { Self.held.entries[ObjectIdentifier(self)] = Held.Entry(lock: self) }
        return true
    }

    /// Waits for the lock for at most `timeout`; false when somebody kept it all that time (or the file is unusable).
    public func acquire(timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !tryAcquire() {
            if Date() >= deadline || Task.isCancelled { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    /// The same for code that cannot suspend; the thread sleeps while it waits.
    public func acquireBlocking(timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !tryAcquire() {
            if Date() >= deadline { return false }
            usleep(50_000)
        }
        return true
    }

    public func release() {
        state.lock()
        defer { state.unlock() }
        guard descriptor >= 0 else { return }
        flock(descriptor, LOCK_UN)
        close(descriptor)
        descriptor = -1
        _ = Self.held.state.withLock { Self.held.entries.removeValue(forKey: ObjectIdentifier(self)) }
    }

    /// How many locks this process holds right now.
    public static var heldCount: Int { held.state.withLock { held.entries.count } }

    /// Lets go of every lock this process holds, whoever took it, and returns how many there were. For the moment the
    /// process is about to be suspended: what the code that held them was waiting for will not happen before that.
    @discardableResult
    public static func releaseAllHeld() -> Int {
        let locks = held.state.withLock { held.entries.values.compactMap(\.lock) }
        for lock in locks { lock.release() }
        return locks.count
    }
}
