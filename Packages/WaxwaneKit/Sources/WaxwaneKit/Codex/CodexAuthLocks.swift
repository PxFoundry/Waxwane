import Darwin
import Foundation

/// Codex serializes authentication writes with an exclusive flock on each home's auth.lock.
final class CodexAuthLocks {
    private var descriptors: [Int32] = []

    init(homes: [URL]) throws {
        do {
            for home in homes.sorted(by: { $0.path < $1.path }) {
                let fd = open(home.appending(path: "auth.lock").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
                guard fd >= 0 else { throw failure() }
                guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
                    close(fd)
                    throw failure()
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

    private func failure() -> WaxwaneError {
        .commandFailed(command: "Codex", message: "Codex credentials are in use. Close all Codex sessions and try again.")
    }
}
