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
}
