import Foundation

/// A Codex home Waxwane reads usage from. The main home is Codex's own `~/.codex`.
public struct CodexHome: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var displayName: String?
    public var isMain: Bool

    public init(id: String, displayName: String?, isMain: Bool) {
        self.id = id
        self.displayName = displayName
        self.isMain = isMain
    }

    public static let main = CodexHome(id: "main", displayName: nil, isMain: true)
}

/// Keeps the list of extra Codex homes, and the private directories they live in, under `root`.
///
/// Only the list is stored; Waxwane never opens anything Codex writes into a home, credentials included.
public actor CodexHomeStore {
    private let root: URL
    private var extras: [CodexHome]

    private var listFile: URL { root.appending(path: "codex-accounts.json") }
    private var homesDirectory: URL { root.appending(path: "codex-homes") }

    public init(root: URL) {
        self.root = root
        let file = root.appending(path: "codex-accounts.json")
        let stored = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([CodexHome].self, from: $0) }
        extras = (stored ?? []).filter { !$0.isMain }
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
        return home
    }

    public func commit(_ home: CodexHome, displayName: String?) throws {
        var committed = home
        committed.displayName = displayName
        var updated = extras
        if let index = updated.firstIndex(where: { $0.id == home.id }) {
            updated[index] = committed
        } else {
            updated.append(committed)
        }
        try save(updated)
    }

    public func remove(id: String) throws {
        let updated = extras.filter { $0.id != id }
        let directory = homesDirectory.appending(path: id)
        if FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)) {
            try FileManager.default.removeItem(at: directory)
        }
        try save(updated)
    }

    public func rename(id: String, to name: String?) throws {
        guard let index = extras.firstIndex(where: { $0.id == id }) else { return }
        var updated = extras
        updated[index].displayName = name
        try save(updated)
    }

    private func save(_ homes: [CodexHome]) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(homes).write(to: listFile, options: .atomic)
        extras = homes
    }
}
