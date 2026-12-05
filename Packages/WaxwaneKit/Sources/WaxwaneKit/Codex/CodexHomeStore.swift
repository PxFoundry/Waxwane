import Foundation

/// A Codex home Waxwane reads usage from. The main home is Codex's own `~/.codex`.
public struct CodexHome: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var displayName: String?
    public var isMain: Bool
    /// The account's email as read when the home was added; nil for the main home and for homes added
    /// before Waxwane stored it.
    public var email: String?

    public init(id: String, displayName: String?, isMain: Bool, email: String? = nil) {
        self.id = id
        self.displayName = displayName
        self.isMain = isMain
        self.email = email
    }

    public static let main = CodexHome(id: "main", displayName: nil, isMain: true)
}

/// Keeps the list of extra Codex homes, and the private directories they live in, under `root`.
///
/// Only the list is stored; Waxwane never opens anything Codex writes into a home, credentials included.
public actor CodexHomeStore {
    private let root: URL
    private var extras: [CodexHome]
    /// False when the list file exists but couldn't be read; then every home would look uncommitted.
    private let listIsReadable: Bool
    /// Homes created in this run and not yet committed or discarded: sign-ins in progress.
    private var pendingIDs: Set<String> = []

    private var listFile: URL { root.appending(path: "codex-accounts.json") }
    private var homesDirectory: URL { root.appending(path: "codex-homes") }

    public init(root: URL) {
        self.root = root
        let file = root.appending(path: "codex-accounts.json")
        let data = try? Data(contentsOf: file)
        let stored = data.flatMap { try? JSONDecoder().decode([CodexHome].self, from: $0) }
        extras = (stored ?? []).filter { !$0.isMain }
        listIsReadable = stored != nil || !FileManager.default.fileExists(atPath: file.path(percentEncoded: false))
    }

    /// The main home first, then the extras in the order they were added.
    public func homes() -> [CodexHome] {
        [.main] + extras
    }

    /// The home's directory, or nil for the main home (Codex's default `~/.codex`).
    public func directory(for home: CodexHome) -> URL? {
        home.isMain ? nil : homesDirectory.appending(path: home.id)
    }

    /// Creates a private directory for a new home. It isn't listed until `commit`.
    public func createPendingHome() throws -> CodexHome {
        let home = CodexHome(id: UUID().uuidString, displayName: nil, isMain: false)
        let directory = homesDirectory.appending(path: home.id)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // The mode passed to createDirectory is masked by the umask; set it exactly.
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700], ofItemAtPath: directory.path(percentEncoded: false))
        pendingIDs.insert(home.id)
        return home
    }

    /// The lowercased emails stored for the extra homes.
    public func extraEmails() -> Set<String> {
        Set(extras.compactMap { $0.email?.lowercased() })
    }

    public func commit(_ home: CodexHome, displayName: String?, email: String? = nil) throws {
        var committed = home
        committed.displayName = displayName
        committed.email = email ?? home.email
        var updated = extras
        if let index = updated.firstIndex(where: { $0.id == home.id }) {
            updated[index] = committed
        } else {
            updated.append(committed)
        }
        try save(updated)
        pendingIDs.remove(home.id)
    }

    /// Removes a listed extra home and its directory. Any other id is ignored, so it can never
    /// resolve to `codex-homes` itself or to a path outside it.
    public func remove(id: String) throws {
        guard extras.contains(where: { $0.id == id }) else { return }
        try removeDirectory(id: id)
        try save(extras.filter { $0.id != id })
    }

    /// Deletes the directory of a home from `createPendingHome()` that was never committed.
    /// A listed home, or an id `createPendingHome()` couldn't have made, is left alone.
    public func discardPending(_ home: CodexHome) throws {
        guard isUnlistedHomeID(home.id) else { return }
        try removeDirectory(id: home.id)
        pendingIDs.remove(home.id)
    }

    /// Deletes home directories that were never committed, such as one left by a sign-in that Waxwane
    /// quit during, and returns their ids. A sign-in still in progress in this run is kept, and
    /// nothing is deleted when the list file can't be read.
    @discardableResult
    public func sweepUncommittedHomes() throws -> [String] {
        guard listIsReadable else { return [] }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: homesDirectory.path(percentEncoded: false))) ?? []
        let orphans = names.filter { isUnlistedHomeID($0) && !pendingIDs.contains($0) }.sorted()
        for id in orphans { try removeDirectory(id: id) }
        return orphans
    }

    public func rename(id: String, to name: String?) throws {
        guard let index = extras.firstIndex(where: { $0.id == id }) else { return }
        var updated = extras
        updated[index].displayName = name
        try save(updated)
    }

    /// A UUID, as `createPendingHome()` names homes, that isn't a listed extra.
    private func isUnlistedHomeID(_ id: String) -> Bool {
        UUID(uuidString: id) != nil && !extras.contains { $0.id == id }
    }

    private func removeDirectory(id: String) throws {
        let directory = homesDirectory.appending(path: id)
        if FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    private func save(_ homes: [CodexHome]) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(homes).write(to: listFile, options: .atomic)
        extras = homes
    }
}
