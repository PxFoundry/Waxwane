import Foundation
import Testing
@testable import WaxwaneKit

@Suite struct CodexHomeStoreTests {
    /// Removes each test's roots when the test ends.
    private let temporary = TemporaryDirectories("waxwane-store")

    private func makeRoot() throws -> URL {
        try temporary.make()
    }

    @Test func mainAlwaysFirst() async throws {
        let store = CodexHomeStore(root: try makeRoot(), keychain: FakeCodexKeychain())
        let pending = try await store.createPendingHome()
        try await store.commit(pending, displayName: "Work")
        let homes = await store.homes()
        #expect(homes.map(\.id) == ["main", pending.id])
        #expect(homes[0].isMain)
        #expect(await store.directory(for: homes[0]) == nil)
    }

    @Test func pendingHomeIsPrivate() async throws {
        let root = try makeRoot()
        let store = CodexHomeStore(root: root, keychain: FakeCodexKeychain())
        let home = try await store.createPendingHome()
        let directory = try #require(await store.directory(for: home))
        #expect(directory.path(percentEncoded: false).hasPrefix(root.path(percentEncoded: false)))
        #expect(directory.lastPathComponent == home.id)
        let attributes = try FileManager.default.attributesOfItem(atPath: directory.path(percentEncoded: false))
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        #expect(!home.isMain)
    }

    @Test func pendingNotListedUntilCommit() async throws {
        let store = CodexHomeStore(root: try makeRoot(), keychain: FakeCodexKeychain())
        let home = try await store.createPendingHome()
        #expect(await store.homes().map(\.id) == ["main"])
        try await store.commit(home, displayName: "Side")
        let homes = await store.homes()
        #expect(homes.map(\.id) == ["main", home.id])
        #expect(homes[1].displayName == "Side")
    }

    @Test func removeDeletesDirectory() async throws {
        let store = CodexHomeStore(root: try makeRoot(), keychain: FakeCodexKeychain())
        let home = try await store.createPendingHome()
        try await store.commit(home, displayName: nil)
        let directory = try #require(await store.directory(for: home))
        try await store.remove(id: home.id)
        #expect(await store.homes().map(\.id) == ["main"])
        #expect(!FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)))
    }

    @Test func renamePersists() async throws {
        let root = try makeRoot()
        let store = CodexHomeStore(root: root, keychain: FakeCodexKeychain())
        let home = try await store.createPendingHome()
        try await store.commit(home, displayName: "Old")
        try await store.rename(id: home.id, to: "New")

        let reopened = CodexHomeStore(root: root, keychain: FakeCodexKeychain())
        let homes = await reopened.homes()
        #expect(homes.map(\.id) == ["main", home.id])
        #expect(homes[1].displayName == "New")
    }

    // MARK: Final review fixes

    /// An id that isn't a listed extra must never reach the filesystem: an empty id would otherwise
    /// delete the whole `codex-homes` directory.
    @Test func removeIgnoresUnlistedIDs() async throws {
        let root = try makeRoot()
        let store = CodexHomeStore(root: root, keychain: FakeCodexKeychain())
        let home = try await store.createPendingHome()
        try await store.commit(home, displayName: "Work")
        let directory = try #require(await store.directory(for: home))

        try await store.remove(id: "")
        try await store.remove(id: "..")
        try await store.remove(id: UUID().uuidString)

        #expect(FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)))
        #expect(await store.homes().map(\.id) == ["main", home.id])
    }

    @Test func commitPersistsEmail() async throws {
        let root = try makeRoot()
        let store = CodexHomeStore(root: root, keychain: FakeCodexKeychain())
        let home = try await store.createPendingHome()
        try await store.commit(home, displayName: nil, email: "Side@Example.com")

        let reopened = CodexHomeStore(root: root, keychain: FakeCodexKeychain())
        #expect(await reopened.homes().last?.email == "Side@Example.com")
        #expect(await reopened.extraEmails() == ["side@example.com"])
    }

    @Test func discardPendingRemovesOnlyUnlistedHomes() async throws {
        let store = CodexHomeStore(root: try makeRoot(), keychain: FakeCodexKeychain())
        let listed = try await store.createPendingHome()
        try await store.commit(listed, displayName: nil)
        let pending = try await store.createPendingHome()
        let listedDirectory = try #require(await store.directory(for: listed))
        let pendingDirectory = try #require(await store.directory(for: pending))

        try await store.discardPending(listed)
        try await store.discardPending(pending)

        #expect(FileManager.default.fileExists(atPath: listedDirectory.path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: pendingDirectory.path(percentEncoded: false)))
        #expect(await store.homes().map(\.id) == ["main", listed.id])
    }

    // MARK: Launch sweep

    /// Homes left behind by a sign-in that never finished (for example, Waxwane quit during it) are
    /// deleted at launch. Listed homes, and names Waxwane doesn't create, are kept.
    @Test func sweepRemovesUncommittedHomes() async throws {
        let root = try makeRoot()
        let earlier = CodexHomeStore(root: root, keychain: FakeCodexKeychain())
        let listed = try await earlier.createPendingHome()
        try await earlier.commit(listed, displayName: nil)
        let orphan = try await earlier.createPendingHome()
        let homes = root.appending(path: "codex-homes")
        try FileManager.default.createDirectory(at: homes.appending(path: "not-a-uuid"), withIntermediateDirectories: true)

        let store = CodexHomeStore(root: root, keychain: FakeCodexKeychain())
        let removed = try await store.sweepUncommittedHomes()

        #expect(removed == [orphan.id])
        let left = try FileManager.default.contentsOfDirectory(atPath: homes.path(percentEncoded: false))
        #expect(Set(left) == [listed.id, "not-a-uuid"])
        #expect(await store.homes().map(\.id) == ["main", listed.id])
    }

    /// A sign-in in progress in this run is never swept.
    @Test func sweepKeepsThisRunsPendingHome() async throws {
        let store = CodexHomeStore(root: try makeRoot(), keychain: FakeCodexKeychain())
        let pending = try await store.createPendingHome()
        #expect(try await store.sweepUncommittedHomes().isEmpty)
        let directory = try #require(await store.directory(for: pending))
        #expect(FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)))
    }

    /// If the list can't be read, every home looks uncommitted, so nothing is swept.
    @Test func sweepSkippedWhenTheListIsUnreadable() async throws {
        let root = try makeRoot()
        let listed = try await CodexHomeStore(root: root, keychain: FakeCodexKeychain()).createPendingHome()
        try Data("not json".utf8).write(to: root.appending(path: "codex-accounts.json"))

        let store = CodexHomeStore(root: root, keychain: FakeCodexKeychain())
        #expect(try await store.sweepUncommittedHomes().isEmpty)
        let directory = try #require(await store.directory(for: listed))
        #expect(FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)))
    }

    // MARK: Follow-up A1–A3

    private func listedFiles(_ root: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false)).sorted()
    }

    /// A list that can't be read is moved aside before the first save, so its contents survive.
    @Test func unreadableListIsMovedAsideBeforeSaving() async throws {
        let root = try makeRoot()
        try Data("not json".utf8).write(to: root.appending(path: "codex-accounts.json"))

        let store = CodexHomeStore(root: root, keychain: FakeCodexKeychain())
        let home = try await store.createPendingHome()
        try await store.commit(home, displayName: "New")

        let corrupt = try listedFiles(root).filter { $0.hasPrefix("codex-accounts.json.corrupt-") }
        #expect(corrupt.count == 1)
        let aside = try Data(contentsOf: root.appending(path: try #require(corrupt.first)))
        #expect(aside == Data("not json".utf8))
        #expect(await CodexHomeStore(root: root, keychain: FakeCodexKeychain()).homes().map(\.id) == ["main", home.id])
    }

    /// Homes listed only in a list that couldn't be read look uncommitted on the next launch; they
    /// must not be swept while the set-aside list exists.
    @Test func sweepKeepsHomesWhileAListIsSetAside() async throws {
        let root = try makeRoot()
        let earlier = CodexHomeStore(root: root, keychain: FakeCodexKeychain())
        let listed = try await earlier.createPendingHome()
        try await earlier.commit(listed, displayName: "Work")
        try Data("not json".utf8).write(to: root.appending(path: "codex-accounts.json"))

        let damaged = CodexHomeStore(root: root, keychain: FakeCodexKeychain())
        let added = try await damaged.createPendingHome()
        try await damaged.commit(added, displayName: "New")

        let relaunched = CodexHomeStore(root: root, keychain: FakeCodexKeychain())
        #expect(try await relaunched.sweepUncommittedHomes().isEmpty)
        let directory = root.appending(path: "codex-homes").appending(path: listed.id)
        #expect(FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)))
    }

    /// A hand-edited list can hold any id. Removing one unlists it, but an id that isn't a UUID never
    /// reaches the filesystem, so it can't resolve to a path outside a home.
    @Test func removeUnlistsNonUUIDIDsWithoutDeleting() async throws {
        let root = try makeRoot()
        let homes = root.appending(path: "codex-homes")
        try FileManager.default.createDirectory(at: homes, withIntermediateDirectories: true)
        try Data(#"[{"id":"..","isMain":false},{"id":"","isMain":false}]"#.utf8)
            .write(to: root.appending(path: "codex-accounts.json"))

        let store = CodexHomeStore(root: root, keychain: FakeCodexKeychain())
        try await store.remove(id: "..")
        try await store.remove(id: "")

        #expect(FileManager.default.fileExists(atPath: homes.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: root.appending(path: "codex-accounts.json").path(percentEncoded: false)))
        #expect(await store.homes().map(\.id) == ["main"])
        #expect(await CodexHomeStore(root: root, keychain: FakeCodexKeychain()).homes().map(\.id) == ["main"])
    }

    /// The list is saved before the directory goes, so a failed save leaves the home listed and
    /// intact, and takes it back out of the journal. (Removal journals the home before the save, so a
    /// directory left by a crash after the save is unlisted but journalled, and the launch sweep
    /// removes it.)
    @Test func removeKeepsTheDirectoryWhenTheListCantBeSaved() async throws {
        let root = try makeRoot()
        let store = CodexHomeStore(root: root, keychain: FakeCodexKeychain())
        let home = try await store.createPendingHome()
        try await store.commit(home, displayName: "Work")
        let directory = try #require(await store.directory(for: home))
        // A non-empty directory where the list goes makes the save fail, whoever runs the test.
        let list = root.appending(path: "codex-accounts.json")
        try FileManager.default.removeItem(at: list)
        try FileManager.default.createDirectory(at: list.appending(path: "blocker"), withIntermediateDirectories: true)

        await #expect(throws: (any Error).self) { try await store.remove(id: home.id) }

        #expect(FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)))
        #expect(await store.homes().map(\.id) == ["main", home.id])
        #expect(try journal(root).isEmpty)
    }

    /// Main's email from its last live read is kept with the list; it isn't listed as an extra home.
    @Test func mainEmailIsRemembered() async throws {
        let root = try makeRoot()
        let store = CodexHomeStore(root: root, keychain: FakeCodexKeychain())
        let home = try await store.createPendingHome()
        try await store.commit(home, displayName: "Work", email: "work@example.com")
        await store.rememberMainEmail("main@example.com")

        let reopened = CodexHomeStore(root: root, keychain: FakeCodexKeychain())
        #expect(await reopened.rememberedMainEmail() == "main@example.com")
        #expect(await reopened.homes().map(\.id) == ["main", home.id])
        #expect(await reopened.extraEmails() == ["work@example.com"])

        await reopened.rememberMainEmail(nil)
        #expect(await CodexHomeStore(root: root, keychain: FakeCodexKeychain()).rememberedMainEmail() == nil)
    }

    // MARK: Fix round 1: pending journal

    private func journal(_ root: URL) throws -> [String] {
        let file = root.appending(path: "codex-pending.json")
        guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else { return [] }
        return try JSONDecoder().decode([String].self, from: Data(contentsOf: file)).sorted()
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    /// A list that has gone missing makes every home look unlisted; only journalled ones are swept.
    @Test func sweepKeepsCommittedHomesWhenTheListIsMissing() async throws {
        let root = try makeRoot()
        let earlier = CodexHomeStore(root: root, keychain: FakeCodexKeychain())
        let home = try await earlier.createPendingHome()
        try await earlier.commit(home, displayName: "Work")
        let directory = try #require(await earlier.directory(for: home))
        try FileManager.default.removeItem(at: root.appending(path: "codex-accounts.json"))

        #expect(try await CodexHomeStore(root: root, keychain: FakeCodexKeychain()).sweepUncommittedHomes().isEmpty)
        #expect(exists(directory))
    }

    /// An older but valid list, such as one restored from a backup, doesn't list later homes; they
    /// were committed, so they are kept.
    @Test func sweepKeepsCommittedHomesMissingFromAnOlderList() async throws {
        let root = try makeRoot()
        let list = root.appending(path: "codex-accounts.json")
        let earlier = CodexHomeStore(root: root, keychain: FakeCodexKeychain())
        let first = try await earlier.createPendingHome()
        try await earlier.commit(first, displayName: "First")
        let older = try Data(contentsOf: list)
        let second = try await earlier.createPendingHome()
        try await earlier.commit(second, displayName: "Second")
        let directory = try #require(await earlier.directory(for: second))
        try older.write(to: list)

        #expect(try await CodexHomeStore(root: root, keychain: FakeCodexKeychain()).sweepUncommittedHomes().isEmpty)
        #expect(exists(directory))
    }

    /// A pending home is journalled before its directory exists and unjournalled when committed or
    /// discarded; the sweep deletes a journalled, unlisted home and prunes it from the journal.
    @Test func journalTracksPendingHomes() async throws {
        let root = try makeRoot()
        let earlier = CodexHomeStore(root: root, keychain: FakeCodexKeychain())
        let committed = try await earlier.createPendingHome()
        let discarded = try await earlier.createPendingHome()
        let orphan = try await earlier.createPendingHome()
        #expect(try journal(root) == [committed.id, discarded.id, orphan.id].sorted())

        try await earlier.commit(committed, displayName: nil)
        try await earlier.discardPending(discarded)
        #expect(try journal(root) == [orphan.id])

        let store = CodexHomeStore(root: root, keychain: FakeCodexKeychain())
        #expect(try await store.sweepUncommittedHomes() == [orphan.id])
        #expect(!exists(try #require(await store.directory(for: orphan))))
        #expect(exists(try #require(await store.directory(for: committed))))
        #expect(try journal(root).isEmpty)
    }

    /// A crash after the journal write but before the directory exists leaves an id with no
    /// directory; the sweep prunes it without failing.
    @Test func sweepPrunesJournalledIDsWithoutDirectories() async throws {
        let root = try makeRoot()
        let id = UUID().uuidString
        try JSONEncoder().encode([id]).write(to: root.appending(path: "codex-pending.json"))

        let store = CodexHomeStore(root: root, keychain: FakeCodexKeychain())
        #expect(try await store.sweepUncommittedHomes().isEmpty)
        #expect(try journal(root).isEmpty)
    }

    /// Only journalled ids are swept: an unknown directory, even one named like a home, is left alone.
    @Test func sweepLeavesUnknownDirectories() async throws {
        let root = try makeRoot()
        let unknown = root.appending(path: "codex-homes").appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: unknown, withIntermediateDirectories: true)
        #expect(try await CodexHomeStore(root: root, keychain: FakeCodexKeychain()).sweepUncommittedHomes().isEmpty)
        #expect(exists(unknown))
    }

    // MARK: Fix round 1: remembering Main's email

    /// A background read of Main's email doesn't replace an unreadable list, or set it aside; the
    /// email waits in memory for the user's next change.
    @Test func mainEmailIsNotSavedOverAnUnreadableList() async throws {
        let root = try makeRoot()
        let list = root.appending(path: "codex-accounts.json")
        try Data("not json".utf8).write(to: list)

        let store = CodexHomeStore(root: root, keychain: FakeCodexKeychain())
        await store.rememberMainEmail("main@example.com")
        #expect(await store.rememberedMainEmail() == "main@example.com")
        #expect(try Data(contentsOf: list) == Data("not json".utf8))
        #expect(try listedFiles(root).filter { $0.hasPrefix("codex-accounts.json.corrupt-") }.isEmpty)

        let home = try await store.createPendingHome()
        try await store.commit(home, displayName: nil)
        #expect(await CodexHomeStore(root: root, keychain: FakeCodexKeychain()).rememberedMainEmail() == "main@example.com")
    }

    /// A failed save keeps the email in memory and isn't retried on every poll; the next change saves it.
    @Test func failedMainEmailSaveIsNotRetriedEachPoll() async throws {
        let root = try makeRoot()
        let list = root.appending(path: "codex-accounts.json")
        let store = CodexHomeStore(root: root, keychain: FakeCodexKeychain())
        let blocker = list.appending(path: "blocker")
        try FileManager.default.createDirectory(at: blocker, withIntermediateDirectories: true)

        await store.rememberMainEmail("main@example.com")
        #expect(await store.rememberedMainEmail() == "main@example.com")

        try FileManager.default.removeItem(at: list)
        await store.rememberMainEmail("main@example.com")
        #expect(!exists(list))

        let home = try await store.createPendingHome()
        try await store.commit(home, displayName: nil)
        #expect(await CodexHomeStore(root: root, keychain: FakeCodexKeychain()).rememberedMainEmail() == "main@example.com")
    }

    /// A removed home's directory that can't be deleted is journalled, so a later sweep deletes it.
    @Test func removalLeftOnDiskIsSweptLater() async throws {
        let root = try makeRoot()
        let store = CodexHomeStore(root: root, keychain: FakeCodexKeychain())
        let home = try await store.createPendingHome()
        try await store.commit(home, displayName: nil)
        let directory = try #require(await store.directory(for: home))
        let locked = directory.appending(path: "locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: locked.appending(path: "file"))
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path(percentEncoded: false))

        let removalFailed = await (try? store.remove(id: home.id)) == nil
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path(percentEncoded: false))
        // The precondition: the directory couldn't be deleted (it can be when run as root).
        try #require(removalFailed)

        #expect(await store.homes().map(\.id) == ["main"])
        #expect(exists(directory))
        #expect(try await CodexHomeStore(root: root, keychain: FakeCodexKeychain()).sweepUncommittedHomes() == [home.id])
        #expect(!exists(directory))
    }

    // MARK: Fix round 2: removal journals before saving

    /// Removal journals the home before the list is saved; if the journal can't be written, nothing
    /// is changed, so a crash can never leave an unlisted, unjournalled directory behind.
    @Test func removeChangesNothingWhenTheJournalCantBeWritten() async throws {
        let root = try makeRoot()
        let store = CodexHomeStore(root: root, keychain: FakeCodexKeychain())
        let home = try await store.createPendingHome()
        try await store.commit(home, displayName: "Work")
        let directory = try #require(await store.directory(for: home))
        // A non-empty directory where the journal goes makes its write fail, whoever runs the test.
        try? FileManager.default.removeItem(at: root.appending(path: "codex-pending.json"))
        try FileManager.default.createDirectory(
            at: root.appending(path: "codex-pending.json/blocker"), withIntermediateDirectories: true)

        await #expect(throws: (any Error).self) { try await store.remove(id: home.id) }

        #expect(exists(directory))
        #expect(await store.homes().map(\.id) == ["main", home.id])
        #expect(await CodexHomeStore(root: root, keychain: FakeCodexKeychain()).homes().map(\.id) == ["main", home.id])
    }

    /// A crash after removal journals the home but before the list is saved leaves it listed and
    /// journalled; the sweep keeps it, as it's still listed, and prunes the id.
    @Test func sweepKeepsAListedHomeJournalledByAnInterruptedRemoval() async throws {
        let root = try makeRoot()
        let earlier = CodexHomeStore(root: root, keychain: FakeCodexKeychain())
        let home = try await earlier.createPendingHome()
        try await earlier.commit(home, displayName: "Work")
        let directory = try #require(await earlier.directory(for: home))
        try JSONEncoder().encode([home.id]).write(to: root.appending(path: "codex-pending.json"))

        let store = CodexHomeStore(root: root, keychain: FakeCodexKeychain())
        #expect(try await store.sweepUncommittedHomes().isEmpty)
        #expect(exists(directory))
        #expect(await store.homes().map(\.id) == ["main", home.id])
        #expect(try journal(root).isEmpty)
    }
}
