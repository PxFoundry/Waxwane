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

    /// Also removes temp files an interrupted save left behind (see
    /// `AtomicJSONFile.removeLeftoverTempFiles`); on the actor, none of this cache's saves is in progress.
    public func load() -> Snapshot? {
        AtomicJSONFile.removeLeftoverTempFiles(for: url)
        return AtomicJSONFile.read(Snapshot.self, from: url)
    }

    /// Best-effort: a failed write leaves the previous cache file untouched.
    public func save(_ s: Snapshot) {
        try? AtomicJSONFile.write(s, to: url)
    }
}
