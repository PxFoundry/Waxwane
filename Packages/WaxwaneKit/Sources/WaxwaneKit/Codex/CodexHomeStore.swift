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
/// Stores account metadata and pending sign-ins. A manual switch exchanges Codex credentials
/// with the active Codex home and journals the exchange for recovery.
public actor CodexHomeStore {
    private static let listName = "codex-accounts.json"
    /// The ids of homes created by `createPendingHome()` and not yet committed or discarded. Only
    /// these are ever swept, so a list that is missing or older never gets a committed home deleted.
    private static let journalName = "codex-pending.json"
    /// The prefix of a list file that couldn't be read, moved aside so a save doesn't overwrite it.
    private static let setAsidePrefix = "codex-accounts.json.corrupt-"

    private let root: URL
    private let keychain: any CodexKeychain
    private var extras: [CodexHome]
    /// The main account's email at its last live read, or nil if it was signed out or never read.
    private var mainEmail: String?
    private var mainName: String?
    /// False when the list file existed at launch but couldn't be read, until a save replaces it;
    /// until then every home would look uncommitted.
    private var listIsReadable: Bool
    /// True until the unreadable list found at launch has been moved aside, which the first save does.
    private var listNeedsSettingAside: Bool
    /// Homes created in this run and not yet committed or discarded: sign-ins in progress.
    private var pendingIDs: Set<String> = []

    private var listFile: URL { root.appending(path: Self.listName) }
    private var journalFile: URL { root.appending(path: Self.journalName) }
    private var homesDirectory: URL { root.appending(path: "codex-homes") }

    public init(root: URL) {
        self.init(root: root, keychain: SystemCodexKeychain())
    }

    init(root: URL, keychain: any CodexKeychain) {
        self.root = root
        self.keychain = keychain
        let file = root.appending(path: Self.listName)
        let data = try? Data(contentsOf: file)
        let stored = data.flatMap { try? JSONDecoder().decode([CodexHome].self, from: $0) }
        extras = (stored ?? []).filter { !$0.isMain }
        mainEmail = stored?.first { $0.isMain }?.email
        mainName = stored?.first { $0.isMain }?.displayName
        listIsReadable = stored != nil || !FileManager.default.fileExists(atPath: file.path(percentEncoded: false))
        listNeedsSettingAside = !listIsReadable
    }

    /// The main home first, then the extras in the order they were added.
    public func homes() -> [CodexHome] {
        [CodexHome(id: "main", displayName: mainName, isMain: true, email: mainEmail)] + extras
    }

    /// A new private home should use Keychain when the active home has no file-backed credentials.
    public func mainUsesKeychainOnly(directory: URL) throws -> Bool {
        guard !FileManager.default.fileExists(atPath: directory.appending(path: "auth.json").path) else { return false }
        return try keychain.read(service: CodexKeychainAddress.service,
                                 account: CodexKeychainAddress.account(for: directory)) != nil
    }

    /// Do not start Codex while an interrupted credential exchange requires recovery.
    public func requireNoPendingSwitch() throws {
        if try !pendingSwitchDirectories().isEmpty {
            throw WaxwaneError.commandFailed(command: "Codex", message: "An interrupted account switch needs recovery in Settings.")
        }
    }

    public func hasPendingSwitch() -> Bool { (try? !pendingSwitchDirectories().isEmpty) ?? true }

    private func pendingSwitchDirectories() throws -> [URL] {
        guard FileManager.default.fileExists(atPath: homesDirectory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: homesDirectory, includingPropertiesForKeys: nil)
            .filter { UUID(uuidString: $0.lastPathComponent) != nil }
            .filter { FileManager.default.fileExists(atPath: $0.appending(path: "switch-journal.json").path) }
    }

    public func recoverPendingSwitches(mainDirectory: URL) throws {
        let pending = try pendingSwitchDirectories()
        guard pending.count <= 1 else {
            throw WaxwaneError.commandFailed(command: "Codex",
                message: "Multiple interrupted switches can't be recovered automatically. Discard the recovery data instead.")
        }
        for directory in pending {
            try validatePrivateDirectory(directory)
            let journal = directory.appending(path: "switch-journal.json")
            guard FileManager.default.fileExists(atPath: journal.path) else { continue }
            let locks = try CodexAuthLocks(homes: [mainDirectory, directory])
            defer { withExtendedLifetime(locks) {} }
            let files = CodexCredentialExchange(active: mainDirectory.appending(path: "auth.json"),
                saved: directory.appending(path: "auth.json"), journal: journal, metadata: listFile)
            try CodexMixedCredentialExchange(files: files, keychain: keychain).recover()
        }
        try reloadList()
    }

    /// Deletes every interrupted switch's journal and Keychain recovery record without restoring
    /// anything, accepting the Codex credentials as they are now. For when recovery can't tell what to
    /// restore, such as after a sign-in changed.
    ///
    /// The account list is set to the version from before or after the switch whose labels match the
    /// accounts the two homes now hold, so names stay with their accounts. When neither matches (a home
    /// now holds another account), the list is kept and live reads correct the stored emails.
    public func discardPendingSwitches(mainDirectory: URL) throws {
        for directory in try pendingSwitchDirectories() {
            try validatePrivateDirectory(directory)
            let files = CodexCredentialExchange(active: mainDirectory.appending(path: "auth.json"),
                saved: directory.appending(path: "auth.json"),
                journal: directory.appending(path: "switch-journal.json"), metadata: listFile)
            let id = directory.lastPathComponent
            try CodexMixedCredentialExchange(files: files, keychain: keychain).discard { candidates, active, saved in
                Self.metadata(among: candidates, matchingMain: active, extra: id, email: saved)
            }
        }
        try reloadList()
    }

    /// The list among `candidates` whose main email is `mainEmail` and whose extra `id` has `email`.
    static func metadata(among candidates: [Data], matchingMain mainEmail: String?, extra id: String,
                         email: String?) -> Data? {
        guard let mainEmail = mainEmail?.lowercased(), let email = email?.lowercased() else { return nil }
        return candidates.first { data in
            guard let homes = try? JSONDecoder().decode([CodexHome].self, from: data) else { return false }
            return homes.first { $0.isMain }?.email?.lowercased() == mainEmail
                && homes.first { $0.id == id }?.email?.lowercased() == email
        }
    }

    private func reloadList() throws {
        guard FileManager.default.fileExists(atPath: listFile.path(percentEncoded: false)) else { return }
        let stored = try JSONDecoder().decode([CodexHome].self, from: Data(contentsOf: listFile))
        extras = stored.filter { !$0.isMain }
        mainEmail = stored.first { $0.isMain }?.email
        mainName = stored.first { $0.isMain }?.displayName
    }

    /// Exchange credentials and the corresponding account metadata under the access gate.
    public func switchAccount(id: String, mainDirectory: URL, deferCommit: Bool = false) throws {
        guard listIsReadable, UUID(uuidString: id) != nil,
              let index = extras.firstIndex(where: { $0.id == id }),
              let oldEmail = mainEmail, let newEmail = extras[index].email else {
            throw WaxwaneError.commandFailed(command: "Codex", message: "Refresh both accounts before switching.")
        }
        try requireNoPendingSwitch()
        guard oldEmail.lowercased() != newEmail.lowercased() else {
            throw WaxwaneError.commandFailed(command: "Codex", message: "The selected account is already active.")
        }
        var updated = extras
        let selected = updated[index]
        try validatePrivateDirectory(directory(ofExtra: selected))
        updated[index].email = oldEmail
        updated[index].displayName = mainName ?? String(oldEmail.prefix { $0 != "@" })
        let main = CodexHome(id: "main", displayName: selected.displayName, isMain: true, email: newEmail)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let locks = try CodexAuthLocks(homes: [mainDirectory, directory(ofExtra: selected)])
        defer { withExtendedLifetime(locks) {} }
        let exchange = CodexCredentialExchange(
            active: mainDirectory.appending(path: "auth.json"),
            saved: directory(ofExtra: selected).appending(path: "auth.json"),
            journal: directory(ofExtra: selected).appending(path: "switch-journal.json"), metadata: listFile)
        try CodexMixedCredentialExchange(files: exchange, keychain: keychain)
            .exchange(updatedMetadata: encoder.encode([main] + updated),
                      expectedActiveEmail: oldEmail, expectedSavedEmail: newEmail, deferCommit: deferCommit)
        extras = updated
        mainEmail = newEmail
        mainName = selected.displayName
    }

    /// Clears the journal of a switch whose result has been verified. Only Waxwane's own journal and
    /// Keychain recovery record are touched, not Codex's credentials, so no auth lock is needed and a
    /// Codex process that reopened meanwhile can't make this fail.
    public func finishSwitch(id: String, mainDirectory: URL) throws {
        guard UUID(uuidString: id) != nil, let selected = extras.first(where: { $0.id == id }) else {
            throw WaxwaneError.commandFailed(command: "Codex", message: "The switched accounts changed before verification.")
        }
        let directory = directory(ofExtra: selected)
        try validatePrivateDirectory(directory)
        let files = CodexCredentialExchange(active: mainDirectory.appending(path: "auth.json"),
            saved: directory.appending(path: "auth.json"), journal: directory.appending(path: "switch-journal.json"), metadata: listFile)
        try CodexMixedCredentialExchange(files: files, keychain: keychain).finish()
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
    ///
    /// The home is journalled before its directory is created, so a sign-in Waxwane quits during is
    /// swept at the next launch.
    public func createPendingHome() throws -> CodexHome {
        let home = CodexHome(id: UUID().uuidString, displayName: nil, isMain: false)
        try updateJournal { $0.insert(home.id) }
        pendingIDs.insert(home.id)
        let directory = directory(ofExtra: home)
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            // The mode passed to createDirectory is masked by the umask; set it exactly.
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: directory.path(percentEncoded: false))
        } catch {
            try? discardPending(home)
            throw error
        }
        return home
    }

    /// The main account's email at its last live read, for when it can't be read live.
    public func rememberedMainEmail() -> String? {
        mainEmail
    }

    /// Records the main account's email from a live read; nil when it is signed out.
    ///
    /// Best effort, as it comes from background reads: while the list file found at launch can't be
    /// read it isn't replaced for this (only a change the user makes sets it aside), and a save that
    /// fails isn't retried on later reads. Either way the email is kept in memory and saved with the
    /// next change to the list.
    public func rememberMainEmail(_ email: String?) {
        guard (try? requireNoPendingSwitch()) != nil else { return }
        guard email != mainEmail else { return }
        mainName = nil
        mainEmail = email
        guard !listNeedsSettingAside else { return }
        try? save(extras)
    }

    /// Records an extra home's email from a live read, so a home added before Waxwane stored emails
    /// (or whose sign-in changed) can be switched to. Best effort, like `rememberMainEmail`.
    public func rememberExtraEmail(id: String, email: String?) {
        guard let email, (try? requireNoPendingSwitch()) != nil,
              let index = extras.firstIndex(where: { $0.id == id }),
              extras[index].email?.lowercased() != email.lowercased() else { return }
        var updated = extras
        updated[index].email = email
        // Kept in memory when it can't be saved yet; saved with the next change to the list.
        if listNeedsSettingAside || (try? save(updated)) == nil { extras = updated }
    }

    /// The lowercased emails stored for the extra homes.
    public func extraEmails() -> Set<String> {
        Set(extras.compactMap { $0.email?.lowercased() })
    }

    /// Lists a pending home. It leaves the journal first, so a committed home is never swept; if
    /// the list then can't be saved, the home is unlisted and unjournalled, and is never deleted
    /// unless discarded.
    public func commit(_ home: CodexHome, displayName: String?, email: String? = nil) throws {
        try requireNoPendingSwitch()
        try updateJournal { $0.remove(home.id) }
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

    /// Unlists an extra home and deletes its directory. An id that isn't listed is ignored.
    ///
    /// A listed id that isn't a UUID, as `createPendingHome()` makes (the list may have been edited
    /// by hand), is only unlisted: it never reaches the filesystem, so it can't resolve to
    /// `codex-homes` itself or to a path outside it.
    ///
    /// The home is journalled first, and the removal stops with nothing changed if that fails. Then
    /// the list is saved, then the directory deleted. A crash before the save leaves the home listed
    /// (the sweep keeps it and prunes the id); a crash after it, or a directory that can't be
    /// deleted, leaves it unlisted and journalled for the launch sweep.
    public func remove(id: String, expected: CodexHome? = nil) throws {
        try requireNoPendingSwitch()
        if let expected, extras.first(where: { $0.id == id }) != expected {
            throw WaxwaneError.commandFailed(command: "Codex", message: "The account changed. Review it before removing it.")
        }
        guard extras.contains(where: { $0.id == id }) else { return }
        let hasDirectory = UUID(uuidString: id) != nil
        if hasDirectory {
            let directory = homesDirectory.appending(path: id)
            if (try? FileManager.default.attributesOfItem(atPath: directory.path)) != nil {
                try validatePrivateDirectory(directory)
            }
        }
        if hasDirectory { try updateJournal { $0.insert(id) } }
        do {
            try save(extras.filter { $0.id != id })
        } catch {
            // Still listed; were this to fail, the sweep would only prune the listed id.
            if hasDirectory { try? updateJournal { $0.remove(id) } }
            throw error
        }
        guard hasDirectory else { return }
        try removeDirectory(id: id)
        try? updateJournal { $0.remove(id) }
    }

    /// Deletes the directory of a home from `createPendingHome()` that was never committed, and
    /// unjournals it. A listed home, or an id `createPendingHome()` couldn't have made, is left alone.
    public func discardPending(_ home: CodexHome) throws {
        guard isUnlistedHomeID(home.id) else { return }
        try removeDirectory(id: home.id)
        pendingIDs.remove(home.id)
        try updateJournal { $0.remove(home.id) }
    }

    /// Deletes the directories of journalled homes that were never committed, such as one left by a
    /// sign-in that Waxwane quit during, prunes them from the journal, and returns the ids whose
    /// directories were deleted.
    ///
    /// Only journalled ids are touched: a directory Waxwane has no record of creating, or a home a
    /// missing or older list doesn't show, is kept. A sign-in still in progress in this run is kept,
    /// and nothing is swept when the list file couldn't be read at launch.
    @discardableResult
    public func sweepUncommittedHomes() throws -> [String] {
        try requireNoPendingSwitch()
        guard listIsReadable else { return [] }
        let stale = readJournal().subtracting(pendingIDs)
        guard !stale.isEmpty else { return [] }
        var deleted: [String] = []
        var failed: Set<String> = []
        for id in stale.sorted() where isUnlistedHomeID(id) {
            let directory = homesDirectory.appending(path: id)
            guard (try? FileManager.default.attributesOfItem(atPath: directory.path)) != nil else {
                // The directory is gone; its Keychain item, if any, goes too, best effort, so a locked
                // or denied Keychain never keeps the id journalled.
                try? keychain.delete(service: CodexKeychainAddress.service,
                                     account: CodexKeychainAddress.account(for: directory))
                continue
            }
            do {
                try removeDirectory(id: id)
                deleted.append(id)
            } catch {
                // Kept journalled for the next launch; one failure doesn't stop the rest.
                failed.insert(id)
            }
        }
        // Listed ids (committed homes) and ids with no directory are pruned too; neither is swept.
        try updateJournal { $0.subtract(stale.subtracting(failed)) }
        return deleted
    }

    public func rename(id: String, to name: String?, expected: CodexHome? = nil) throws {
        try requireNoPendingSwitch()
        if let expected, extras.first(where: { $0.id == id }) != expected {
            throw WaxwaneError.commandFailed(command: "Codex", message: "The account changed. Review it before renaming it.")
        }
        guard let index = extras.firstIndex(where: { $0.id == id }) else { return }
        var updated = extras
        updated[index].displayName = name
        try save(updated)
    }

    /// A UUID, as `createPendingHome()` names homes, that isn't a listed extra.
    private func isUnlistedHomeID(_ id: String) -> Bool {
        UUID(uuidString: id) != nil && !extras.contains { $0.id == id }
    }

    /// The journalled ids; none when the journal is missing or can't be read, so nothing is swept.
    private func readJournal() -> Set<String> {
        guard
            let data = try? Data(contentsOf: journalFile),
            let ids = try? JSONDecoder().decode([String].self, from: data)
        else { return [] }
        return Set(ids)
    }

    private func updateJournal(_ change: (inout Set<String>) -> Void) throws {
        var ids = readJournal()
        let before = ids
        change(&ids)
        guard ids != before else { return }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(ids.sorted()).write(to: journalFile, options: .atomic)
    }

    private func removeDirectory(id: String) throws {
        let directory = homesDirectory.appending(path: id)
        if (try? FileManager.default.attributesOfItem(atPath: directory.path)) != nil {
            try validatePrivateDirectory(directory)
        }
        try keychain.delete(service: CodexKeychainAddress.service, account: CodexKeychainAddress.account(for: directory))
        if FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    private func validatePrivateDirectory(_ directory: URL) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory,
              Self.canonicalPath(directory.resolvingSymlinksInPath().deletingLastPathComponent())
                == Self.canonicalPath(homesDirectory.resolvingSymlinksInPath()) else {
            throw WaxwaneError.commandFailed(command: "Codex", message: "The saved Codex home is not a private directory.")
        }
    }

    /// A file path for comparison. URLs compare as strings, so `codex-homes/` (as a parent from
    /// `deletingLastPathComponent()`) and `codex-homes` would otherwise differ.
    private static func canonicalPath(_ url: URL) -> String {
        let path = url.standardizedFileURL.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    private func save(_ homes: [CodexHome]) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try setAsideUnreadableList()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let main = mainEmail.map { [CodexHome(id: CodexHome.main.id, displayName: mainName, isMain: true, email: $0)] }
        try encoder.encode((main ?? []) + homes).write(to: listFile, options: .atomic)
        extras = homes
        // The unreadable list has been set aside and replaced by this one.
        listIsReadable = true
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
