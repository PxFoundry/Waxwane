import Foundation

/// A Codex home Waxwane reads usage from. The main home is Codex's own `~/.codex`.
public struct CodexHome: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var displayName: String?
    public var isMain: Bool
    /// The account's email as read when the home was added, or nil for homes added before Waxwane
    /// stored it. The main home's is its email at the last live read, kept by `CodexHomeStore`.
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
/// Only the list is stored, with the main account's email from its last live read; Waxwane never
/// opens anything Codex writes into a home, credentials included.
public actor CodexHomeStore {
    private static let listName = "codex-accounts.json"
    /// The prefix of a list file that couldn't be read, moved aside so a save doesn't overwrite it.
    private static let setAsidePrefix = "codex-accounts.json.corrupt-"

    private let root: URL
    private var extras: [CodexHome]
    /// The main account's email at its last live read, or nil if it was signed out or never read.
    private var mainEmail: String?
    /// False when the list file existed at launch but couldn't be read; then every home would look
    /// uncommitted.
    private let listIsReadable: Bool
    /// True until the unreadable list found at launch has been moved aside, which the first save does.
    private var listNeedsSettingAside: Bool
    /// Homes created in this run and not yet committed or discarded: sign-ins in progress.
    private var pendingIDs: Set<String> = []

    private var listFile: URL { root.appending(path: Self.listName) }
    private var homesDirectory: URL { root.appending(path: "codex-homes") }

    public init(root: URL) {
        self.root = root
        let file = root.appending(path: Self.listName)
        let data = try? Data(contentsOf: file)
        let stored = data.flatMap { try? JSONDecoder().decode([CodexHome].self, from: $0) }
        extras = (stored ?? []).filter { !$0.isMain }
        mainEmail = stored?.first { $0.isMain }?.email
        listIsReadable = stored != nil || !FileManager.default.fileExists(atPath: file.path(percentEncoded: false))
        listNeedsSettingAside = !listIsReadable
    }

    /// The main home first, then the extras in the order they were added.
    public func homes() -> [CodexHome] {
        [.main] + extras
    }

    /// The home's directory, or nil for the main home (Codex's default `~/.codex`).
    public func directory(for home: CodexHome) -> URL? {
        home.isMain ? nil : directory(ofExtra: home)
    }

    /// The private directory of an extra home, such as one from `createPendingHome()`.
    func directory(ofExtra home: CodexHome) -> URL {
        homesDirectory.appending(path: home.id)
    }

    /// Creates a private directory for a new home. It isn't listed until `commit`.
    public func createPendingHome() throws -> CodexHome {
        let home = CodexHome(id: UUID().uuidString, displayName: nil, isMain: false)
        let directory = directory(ofExtra: home)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // The mode passed to createDirectory is masked by the umask; set it exactly.
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700], ofItemAtPath: directory.path(percentEncoded: false))
        pendingIDs.insert(home.id)
        return home
    }

    /// The main account's email at its last live read, for when it can't be read live.
    public func rememberedMainEmail() -> String? {
        mainEmail
    }

    /// Records the main account's email from a live read; nil when it is signed out.
    public func rememberMainEmail(_ email: String?) throws {
        guard email != mainEmail else { return }
        let previous = mainEmail
        mainEmail = email
        do {
            try save(extras)
        } catch {
            mainEmail = previous
            throw error
        }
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

    /// Removes a listed extra home and its directory. Any other id, or a listed one that isn't a UUID
    /// as `createPendingHome()` makes (the list may have been edited by hand), is ignored, so it can
    /// never resolve to `codex-homes` itself or to a path outside it.
    ///
    /// The list is saved first: if the directory then can't be deleted, it is unlisted and the
    /// launch sweep deletes it.
    public func remove(id: String) throws {
        guard UUID(uuidString: id) != nil, extras.contains(where: { $0.id == id }) else { return }
        try save(extras.filter { $0.id != id })
        try removeDirectory(id: id)
    }

    /// Deletes the directory of a home from `createPendingHome()` that was never committed.
    /// A listed home, or an id `createPendingHome()` couldn't have made, is left alone.
    public func discardPending(_ home: CodexHome) throws {
        guard isUnlistedHomeID(home.id) else { return }
        try removeDirectory(id: home.id)
        pendingIDs.remove(home.id)
    }

    /// Deletes home directories that were never committed, such as one left by a sign-in that Waxwane
    /// quit during, and returns their ids. A sign-in still in progress in this run is kept.
    ///
    /// Nothing is deleted when the list file couldn't be read at launch, or while a list that
    /// couldn't be read is set aside: the homes it listed would look uncommitted.
    @discardableResult
    public func sweepUncommittedHomes() throws -> [String] {
        guard listIsReadable, !hasSetAsideList() else { return [] }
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

    /// Whether a list that couldn't be read has been moved aside, in this run or an earlier one.
    private func hasSetAsideList() -> Bool {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false))) ?? []
        return names.contains { $0.hasPrefix(Self.setAsidePrefix) }
    }

    private func removeDirectory(id: String) throws {
        let directory = homesDirectory.appending(path: id)
        if FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    private func save(_ homes: [CodexHome]) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try setAsideUnreadableList()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let main = mainEmail.map { [CodexHome(id: CodexHome.main.id, displayName: nil, isMain: true, email: $0)] }
        try encoder.encode((main ?? []) + homes).write(to: listFile, options: .atomic)
        extras = homes
    }

    /// Moves the list that couldn't be read at launch to `codex-accounts.json.corrupt-<time>`, once,
    /// so no save overwrites it. Throws, and so stops the save, if it can't be moved.
    private func setAsideUnreadableList() throws {
        guard listNeedsSettingAside else { return }
        if FileManager.default.fileExists(atPath: listFile.path(percentEncoded: false)) {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withFullDate, .withTime, .withDashSeparatorInDate, .withTimeZone]
            let aside = root.appending(path: Self.setAsidePrefix + formatter.string(from: Date()))
            try FileManager.default.moveItem(at: listFile, to: aside)
        }
        listNeedsSettingAside = false
    }
}
