import Foundation
import Testing
@testable import WaxwaneKit

@Suite struct CodexHomeStoreTests {
    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "waxwane-store-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test func mainAlwaysFirst() async throws {
        let store = CodexHomeStore(root: try makeRoot())
        let pending = try await store.createPendingHome()
        try await store.commit(pending, displayName: "Work")
        let homes = await store.homes()
        #expect(homes.map(\.id) == ["main", pending.id])
        #expect(homes[0].isMain)
        #expect(await store.directory(for: homes[0]) == nil)
    }

    @Test func pendingHomeIsPrivate() async throws {
        let root = try makeRoot()
        let store = CodexHomeStore(root: root)
        let home = try await store.createPendingHome()
        let directory = try #require(await store.directory(for: home))
        #expect(directory.path(percentEncoded: false).hasPrefix(root.path(percentEncoded: false)))
        #expect(directory.lastPathComponent == home.id)
        let attributes = try FileManager.default.attributesOfItem(atPath: directory.path(percentEncoded: false))
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        #expect(!home.isMain)
    }

    @Test func pendingNotListedUntilCommit() async throws {
        let store = CodexHomeStore(root: try makeRoot())
        let home = try await store.createPendingHome()
        #expect(await store.homes().map(\.id) == ["main"])
        try await store.commit(home, displayName: "Side")
        let homes = await store.homes()
        #expect(homes.map(\.id) == ["main", home.id])
        #expect(homes[1].displayName == "Side")
    }

    @Test func removeDeletesDirectory() async throws {
        let store = CodexHomeStore(root: try makeRoot())
        let home = try await store.createPendingHome()
        try await store.commit(home, displayName: nil)
        let directory = try #require(await store.directory(for: home))
        try await store.remove(id: home.id)
        #expect(await store.homes().map(\.id) == ["main"])
        #expect(!FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)))
    }

    @Test func renamePersists() async throws {
        let root = try makeRoot()
        let store = CodexHomeStore(root: root)
        let home = try await store.createPendingHome()
        try await store.commit(home, displayName: "Old")
        try await store.rename(id: home.id, to: "New")

        let reopened = CodexHomeStore(root: root)
        let homes = await reopened.homes()
        #expect(homes.map(\.id) == ["main", home.id])
        #expect(homes[1].displayName == "New")
    }

    // MARK: Final review fixes

    /// An id that isn't a listed extra must never reach the filesystem: an empty id would otherwise
    /// delete the whole `codex-homes` directory.
    @Test func removeIgnoresUnlistedIDs() async throws {
        let root = try makeRoot()
        let store = CodexHomeStore(root: root)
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
        let store = CodexHomeStore(root: root)
        let home = try await store.createPendingHome()
        try await store.commit(home, displayName: nil, email: "Side@Example.com")

        let reopened = CodexHomeStore(root: root)
        #expect(await reopened.homes().last?.email == "Side@Example.com")
        #expect(await reopened.extraEmails() == ["side@example.com"])
    }

    @Test func discardPendingRemovesOnlyUnlistedHomes() async throws {
        let store = CodexHomeStore(root: try makeRoot())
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
        let earlier = CodexHomeStore(root: root)
        let listed = try await earlier.createPendingHome()
        try await earlier.commit(listed, displayName: nil)
        let orphan = try await earlier.createPendingHome()
        let homes = root.appending(path: "codex-homes")
        try FileManager.default.createDirectory(at: homes.appending(path: "not-a-uuid"), withIntermediateDirectories: true)

        let store = CodexHomeStore(root: root)
        let removed = try await store.sweepUncommittedHomes()

        #expect(removed == [orphan.id])
        let left = try FileManager.default.contentsOfDirectory(atPath: homes.path(percentEncoded: false))
        #expect(Set(left) == [listed.id, "not-a-uuid"])
        #expect(await store.homes().map(\.id) == ["main", listed.id])
    }

    /// A sign-in in progress in this run is never swept.
    @Test func sweepKeepsThisRunsPendingHome() async throws {
        let store = CodexHomeStore(root: try makeRoot())
        let pending = try await store.createPendingHome()
        #expect(try await store.sweepUncommittedHomes().isEmpty)
        let directory = try #require(await store.directory(for: pending))
        #expect(FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)))
    }

    /// If the list can't be read, every home looks uncommitted, so nothing is swept.
    @Test func sweepSkippedWhenTheListIsUnreadable() async throws {
        let root = try makeRoot()
        let listed = try await CodexHomeStore(root: root).createPendingHome()
        try Data("not json".utf8).write(to: root.appending(path: "codex-accounts.json"))

        let store = CodexHomeStore(root: root)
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

        let store = CodexHomeStore(root: root)
        let home = try await store.createPendingHome()
        try await store.commit(home, displayName: "New")

        let corrupt = try listedFiles(root).filter { $0.hasPrefix("codex-accounts.json.corrupt-") }
        #expect(corrupt.count == 1)
        let aside = try Data(contentsOf: root.appending(path: try #require(corrupt.first)))
        #expect(aside == Data("not json".utf8))
        #expect(await CodexHomeStore(root: root).homes().map(\.id) == ["main", home.id])
    }

    /// Homes listed only in a list that couldn't be read look uncommitted on the next launch; they
    /// must not be swept while the set-aside list exists.
    @Test func sweepKeepsHomesWhileAListIsSetAside() async throws {
        let root = try makeRoot()
        let earlier = CodexHomeStore(root: root)
        let listed = try await earlier.createPendingHome()
        try await earlier.commit(listed, displayName: "Work")
        try Data("not json".utf8).write(to: root.appending(path: "codex-accounts.json"))

        let damaged = CodexHomeStore(root: root)
        let added = try await damaged.createPendingHome()
        try await damaged.commit(added, displayName: "New")

        let relaunched = CodexHomeStore(root: root)
        #expect(try await relaunched.sweepUncommittedHomes().isEmpty)
        let directory = root.appending(path: "codex-homes").appending(path: listed.id)
        #expect(FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)))
    }

    /// A hand-edited list can hold any id; remove must never resolve one to a path outside a home.
    @Test func removeRefusesNonUUIDListedIDs() async throws {
        let root = try makeRoot()
        let homes = root.appending(path: "codex-homes")
        try FileManager.default.createDirectory(at: homes, withIntermediateDirectories: true)
        try Data(#"[{"id":"..","isMain":false},{"id":"","isMain":false}]"#.utf8)
            .write(to: root.appending(path: "codex-accounts.json"))

        let store = CodexHomeStore(root: root)
        try await store.remove(id: "..")
        try await store.remove(id: "")

        #expect(FileManager.default.fileExists(atPath: homes.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: root.appending(path: "codex-accounts.json").path(percentEncoded: false)))
    }

    /// The list is saved before the directory goes, so a failed save leaves the home intact; a
    /// directory left by a crash after the save is unlisted, and the launch sweep removes it.
    @Test func removeKeepsTheDirectoryWhenTheListCantBeSaved() async throws {
        let root = try makeRoot()
        let store = CodexHomeStore(root: root)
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
    }

    /// Main's email from its last live read is kept with the list; it isn't listed as an extra home.
    @Test func mainEmailIsRemembered() async throws {
        let root = try makeRoot()
        let store = CodexHomeStore(root: root)
        let home = try await store.createPendingHome()
        try await store.commit(home, displayName: "Work", email: "work@example.com")
        try await store.rememberMainEmail("main@example.com")

        let reopened = CodexHomeStore(root: root)
        #expect(await reopened.rememberedMainEmail() == "main@example.com")
        #expect(await reopened.homes().map(\.id) == ["main", home.id])
        #expect(await reopened.extraEmails() == ["work@example.com"])

        try await reopened.rememberMainEmail(nil)
        #expect(await CodexHomeStore(root: root).rememberedMainEmail() == nil)
    }
}
