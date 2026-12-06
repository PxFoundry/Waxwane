import Foundation
import Synchronization

/// Hands out uniquely named paths in the temporary directory and removes them all when it goes away.
/// A suite keeps one as a stored property: Swift Testing makes a suite instance per test, so each
/// test's directories are removed when the test ends, however it ends.
final class TemporaryDirectories: Sendable {
    private let prefix: String
    private let handedOut = Mutex<[URL]>([])

    /// - Parameter prefix: Starts each directory's name, followed by a UUID.
    init(_ prefix: String) {
        self.prefix = prefix
    }

    /// A new directory's path, without creating it.
    func path() -> URL {
        let url = FileManager.default.temporaryDirectory.appending(
            path: "\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
        handedOut.withLock { $0.append(url) }
        return url
    }

    /// A new, empty directory.
    func make() throws -> URL {
        let url = path()
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    deinit {
        for url in handedOut.withLock({ $0 }) {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
