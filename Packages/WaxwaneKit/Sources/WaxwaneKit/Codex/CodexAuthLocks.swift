import Darwin
import Foundation

/// Codex serializes authentication writes with an exclusive flock on each home's auth.lock.
final class CodexAuthLocks {
    private var descriptors: [Int32] = []

    init(homes: [URL]) throws {
        do {
            for home in homes.sorted(by: { $0.path < $1.path }) {
                let fd = open(home.appending(path: "auth.lock").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
                guard fd >= 0 else { throw Self.openFailure(home: home, errno: errno) }
                if let code = Self.lock(fd) {
                    close(fd)
                    throw code == EWOULDBLOCK ? Self.inUse : Self.lockFailure(home: home, errno: code)
                }
                descriptors.append(fd)
            }
        } catch {
            for fd in descriptors { close(fd) }
            descriptors.removeAll()
            throw error
        }
    }

    deinit { for fd in descriptors { close(fd) } }

    /// How long a lock held elsewhere is waited for. Codex holds it only while writing credentials,
    /// and a process being spawned can briefly hold a copy of a descriptor until it execs.
    private static let wait: TimeInterval = 0.5

    /// Takes the lock, retrying briefly while it's held elsewhere; returns the errno on failure.
    private static func lock(_ fd: Int32) -> Int32? {
        let deadline = Date().addingTimeInterval(wait)
        while true {
            if flock(fd, LOCK_EX | LOCK_NB) == 0 { return nil }
            let code = errno
            guard code == EWOULDBLOCK, Date() < deadline else { return code }
            usleep(20_000)
        }
    }

    private static let inUse = WaxwaneError.commandFailed(
        command: "Codex", message: "Codex credentials are in use. Close all Codex sessions and try again.")

    private static func openFailure(home: URL, errno code: Int32) -> WaxwaneError {
        .commandFailed(command: "Codex", message:
            "Couldn't open the Codex credential lock in \(home.path(percentEncoded: false)): \(String(cString: strerror(code))).")
    }

    private static func lockFailure(home: URL, errno code: Int32) -> WaxwaneError {
        .commandFailed(command: "Codex", message:
            "Couldn't lock the Codex credentials in \(home.path(percentEncoded: false)): \(String(cString: strerror(code))).")
    }
}
