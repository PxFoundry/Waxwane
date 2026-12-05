import Foundation

public protocol SnapshotCaching: Sendable {
    func load() async -> Snapshot?
    func save(_ s: Snapshot) async
}

public actor SnapshotCache: SnapshotCaching {
    private let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func load() -> Snapshot? {
        AtomicJSONFile.read(Snapshot.self, from: url)
    }

    /// Best-effort: a failed write leaves the previous cache file untouched.
    public func save(_ s: Snapshot) {
        try? AtomicJSONFile.write(s, to: url)
    }
}
