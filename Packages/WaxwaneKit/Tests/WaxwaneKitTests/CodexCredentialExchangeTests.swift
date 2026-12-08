import Foundation
import Synchronization
import Testing
@testable import WaxwaneKit

@Suite struct CodexCredentialExchangeTests {
    private let temporary = TemporaryDirectories("waxwane-exchange")

    private func credentials(_ account: String) -> Data {
        Data("{\"tokens\":{\"account_id\":\"\(account)\",\"refresh_token\":\"secret-\(account)\"}}".utf8)
    }

    @Test func exchangesCredentialsAndMetadataWithPrivatePermissions() throws {
        let root = try temporary.make()
        let active = root.appending(path: "active")
        let saved = root.appending(path: "saved")
        let metadata = root.appending(path: "accounts")
        let journal = root.appending(path: "journal")
        let first = credentials("first"), second = credentials("second")
        try first.write(to: active)
        try second.write(to: saved)
        try Data("before".utf8).write(to: metadata)
        let exchange = CodexCredentialExchange(active: active, saved: saved, journal: journal, metadata: metadata)
        try exchange.exchange(updatedMetadata: Data("after".utf8))
        #expect(try Data(contentsOf: active) == second)
        #expect(try Data(contentsOf: saved) == first)
        #expect(try Data(contentsOf: metadata) == Data("after".utf8))
        #expect(!FileManager.default.fileExists(atPath: journal.path))
        for file in [active, saved, metadata] {
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            #expect((attributes[.posixPermissions] as? Int) == 0o600)
        }
    }

    @Test func refusesTwoCopiesOfSameAccount() throws {
        let root = try temporary.make()
        let active = root.appending(path: "active"), saved = root.appending(path: "saved")
        let metadata = root.appending(path: "accounts"), journal = root.appending(path: "journal")
        let first = credentials("same")
        try first.write(to: active)
        try Data("{\"tokens\":{\"account_id\":\"different\",\"refresh_token\":\"secret-same\"}}".utf8).write(to: saved)
        try Data("before".utf8).write(to: metadata)
        let exchange = CodexCredentialExchange(active: active, saved: saved, journal: journal, metadata: metadata)
        #expect(throws: CodexCredentialExchange.ExchangeError.self) {
            try exchange.exchange(updatedMetadata: Data("after".utf8))
        }
        #expect(try Data(contentsOf: active) == first)
        #expect(!FileManager.default.fileExists(atPath: journal.path))
    }

    @Test func recoversAnInterruptedExchange() throws {
        let root = try temporary.make()
        let active = root.appending(path: "active"), saved = root.appending(path: "saved")
        let metadata = root.appending(path: "accounts"), journal = root.appending(path: "journal")
        let first = credentials("first"), second = credentials("second")
        let before = Data("before".utf8), after = Data("after".utf8)
        // The first credential write completed before the process stopped.
        try first.write(to: active)
        try first.write(to: saved)
        try before.write(to: metadata)
        let record = ["active": first.base64EncodedString(), "saved": second.base64EncodedString(),
                      "metadata": before.base64EncodedString(), "updatedMetadata": after.base64EncodedString()]
        try JSONEncoder().encode(record).write(to: journal)
        let exchange = CodexCredentialExchange(active: active, saved: saved, journal: journal, metadata: metadata)
        try exchange.recover()
        #expect(try Data(contentsOf: active) == first)
        #expect(try Data(contentsOf: saved) == second)
        #expect(try Data(contentsOf: metadata) == before)
        #expect(!FileManager.default.fileExists(atPath: journal.path))
    }
}

@Suite struct CodexAccountSwitchTests {
    private let temporary = TemporaryDirectories("waxwane-account-switch")

    @Test func switcherVerifiesLiveAccountsBeforeSwitching() async throws {
        let root = try temporary.make()
        let mainDirectory = root.appending(path: "main")
        try FileManager.default.createDirectory(at: mainDirectory, withIntermediateDirectories: true)
        let store = CodexHomeStore(root: root.appending(path: "waxwane"), keychain: FakeCodexKeychain())
        let extra = try await store.createPendingHome()
        let directory = try #require(await store.directory(for: extra))
        func auth(_ id: String, _ email: String) throws -> Data {
            let claims = try JSONEncoder().encode(["email": email]).base64EncodedString()
            return try JSONEncoder().encode(["tokens": ["account_id": id, "refresh_token": id, "id_token": "x.\(claims).x"]])
        }
        let active = try auth("one", "one@example.com"), saved = try auth("two", "two@example.com")
        try active.write(to: mainDirectory.appending(path: "auth.json"))
        try saved.write(to: directory.appending(path: "auth.json"))
        await store.rememberMainEmail("one@example.com")
        try await store.commit(extra, displayName: "Two", email: "two@example.com")
        let mainRPC = FakeCodexRPC(account: #"{"account":{"email":"one@example.com"}}"#)
        let extraRPC = FakeCodexRPC(account: #"{"account":{"email":"two@example.com"}}"#)
        let reads = Mutex<[Bool: Int]>([:])
        let switcher = CodexSwitcher(store: store, gate: CodexAccessGate(), connector: { home in
            let isMain = home == nil
            let count = reads.withLock { counts in
                counts[isMain, default: 0] += 1
                return counts[isMain, default: 0]
            }
            return (isMain == (count == 1)) ? mainRPC : extraRPC
        }, mainDirectory: mainDirectory)
        try await switcher.switchTo(id: extra.id)
        #expect(mainRPC.closeCount == 2)
        #expect(extraRPC.closeCount == 2)
        #expect(try Data(contentsOf: mainDirectory.appending(path: "auth.json")) == saved)
        #expect(await store.homes()[1].email == "one@example.com")
    }

    @Test func switchesBothWaysAndPersistsAccountIdentities() async throws {
        let root = try temporary.make()
        let mainDirectory = root.appending(path: "main")
        try FileManager.default.createDirectory(at: mainDirectory, withIntermediateDirectories: true)
        let store = CodexHomeStore(root: root.appending(path: "waxwane"), keychain: FakeCodexKeychain())
        let extra = try await store.createPendingHome()
        let directory = try #require(await store.directory(for: extra))
        func auth(_ id: String, _ email: String) throws -> Data {
            let claims = try JSONEncoder().encode(["email": email]).base64EncodedString()
            return try JSONEncoder().encode(["tokens": ["account_id": id, "refresh_token": id, "id_token": "x.\(claims).x"]])
        }
        let active = try auth("one", "one@example.com")
        let saved = try auth("two", "two@example.com")
        try active.write(to: mainDirectory.appending(path: "auth.json"))
        try saved.write(to: directory.appending(path: "auth.json"))
        await store.rememberMainEmail("one@example.com")
        try await store.commit(extra, displayName: "Two", email: "two@example.com")
        try await store.switchAccount(id: extra.id, mainDirectory: mainDirectory)
        var homes = await store.homes()
        #expect(homes[0].email == "two@example.com")
        #expect(homes[0].displayName == "Two")
        #expect(homes[1].email == "one@example.com")
        #expect(try Data(contentsOf: mainDirectory.appending(path: "auth.json")) == saved)
        #expect(try Data(contentsOf: directory.appending(path: "auth.json")) == active)
        let reopened = CodexHomeStore(root: root.appending(path: "waxwane"), keychain: FakeCodexKeychain())
        #expect(await reopened.homes() == homes)
        try await reopened.switchAccount(id: extra.id, mainDirectory: mainDirectory)
        homes = await reopened.homes()
        #expect(homes[0].email == "one@example.com")
        #expect(homes[1].email == "two@example.com")
        #expect(homes[1].displayName == "Two")
        #expect(try Data(contentsOf: mainDirectory.appending(path: "auth.json")) == active)
    }

    @Test func restoresWhenCodexUsesAnotherCredentialBackend() async throws {
        let root = try temporary.make()
        let mainDirectory = root.appending(path: "main")
        try FileManager.default.createDirectory(at: mainDirectory, withIntermediateDirectories: true)
        let keychain = FakeCodexKeychain()
        let store = CodexHomeStore(root: root.appending(path: "waxwane"), keychain: keychain)
        let extra = try await store.createPendingHome()
        let directory = try #require(await store.directory(for: extra))
        func auth(_ id: String) throws -> Data {
            let claims = try JSONEncoder().encode(["email": "\(id)@example.com"]).base64EncodedString()
            return try JSONEncoder().encode(["tokens": ["account_id": id, "refresh_token": id, "id_token": "x.\(claims).x"]])
        }
        let active = try auth("one"), saved = try auth("two")
        try active.write(to: mainDirectory.appending(path: "auth.json"))
        try saved.write(to: directory.appending(path: "auth.json"))
        await store.rememberMainEmail("one@example.com")
        try await store.commit(extra, displayName: "Two", email: "two@example.com")
        // These clients keep returning the original identities after the exchange.
        let mainRPC = FakeCodexRPC(account: #"{"account":{"email":"one@example.com"}}"#)
        let extraRPC = FakeCodexRPC(account: #"{"account":{"email":"two@example.com"}}"#)
        let switcher = CodexSwitcher(store: store, gate: CodexAccessGate(), connector: { home in
            home == nil ? mainRPC : extraRPC
        }, mainDirectory: mainDirectory)
        await #expect(throws: WaxwaneError.self) { try await switcher.switchTo(id: extra.id) }
        #expect(try Data(contentsOf: mainDirectory.appending(path: "auth.json")) == active)
        #expect(try Data(contentsOf: directory.appending(path: "auth.json")) == saved)
        #expect(await store.homes()[0].email == "one@example.com")
        #expect(await store.homes()[1].email == "two@example.com")
    }
}

@Suite struct CodexSwitchSafetyTests {
    private let temporary = TemporaryDirectories("waxwane-switch-safety")

    @Test func supportsProfileEmailAndSharedOrMissingWorkspaceID() throws {
        let root = try temporary.make()
        let files = CodexCredentialExchange(active: root.appending(path: "active"), saved: root.appending(path: "saved"),
                                            journal: root.appending(path: "journal"), metadata: root.appending(path: "metadata"))
        func auth(_ email: String, token: String, workspace: String?) throws -> Data {
            let claims = try JSONEncoder().encode(["https://api.openai.com/profile": ["email": email]]).base64EncodedString()
            var tokens = ["refresh_token": token, "id_token": "x.\(claims).x"]
            tokens["account_id"] = workspace
            return try JSONEncoder().encode(["tokens": tokens])
        }
        let first = try auth("first@example.com", token: "first", workspace: "shared")
        let second = try auth("second@example.com", token: "second", workspace: "shared")
        #expect(try files.email(first) == "first@example.com")
        try first.write(to: files.active)
        try second.write(to: files.saved)
        try Data("before".utf8).write(to: files.metadata)
        try files.exchange(updatedMetadata: Data("after".utf8), expectedActiveEmail: "first@example.com",
                           expectedSavedEmail: "second@example.com")
        #expect(try Data(contentsOf: files.active) == second)
        #expect(try files.refreshToken(auth("none@example.com", token: "third", workspace: nil)) == "third")
    }

    @Test func changedCredentialsAreNotOverwrittenDuringRecovery() throws {
        let root = try temporary.make()
        let active = root.appending(path: "active"), saved = root.appending(path: "saved")
        let metadata = root.appending(path: "accounts"), journal = root.appending(path: "journal")
        let original = Data("original".utf8), selected = Data("selected".utf8)
        let unexpected = Data("refreshed externally".utf8), before = Data("before".utf8)
        try unexpected.write(to: active)
        try original.write(to: saved)
        try before.write(to: metadata)
        let record = ["active": original.base64EncodedString(), "saved": selected.base64EncodedString(),
                      "metadata": before.base64EncodedString(), "updatedMetadata": Data("after".utf8).base64EncodedString()]
        try JSONEncoder().encode(record).write(to: journal)
        let exchange = CodexCredentialExchange(active: active, saved: saved, journal: journal, metadata: metadata)
        #expect(throws: CodexCredentialExchange.ExchangeError.self) { try exchange.recover() }
        #expect(try Data(contentsOf: active) == unexpected)
        #expect(try Data(contentsOf: saved) == original)
        #expect(FileManager.default.fileExists(atPath: journal.path))
    }

    @Test func identityMismatchLeavesFilesUnchanged() throws {
        let root = try temporary.make()
        let active = root.appending(path: "active"), saved = root.appending(path: "saved")
        let metadata = root.appending(path: "accounts"), journal = root.appending(path: "journal")
        func auth(_ id: String, _ email: String) throws -> Data {
            let claims = try JSONEncoder().encode(["email": email]).base64EncodedString()
            return try JSONEncoder().encode(["tokens": ["account_id": id, "refresh_token": id, "id_token": "x.\(claims).x"]])
        }
        let original = try auth("one", "wrong@example.com"), selected = try auth("two", "two@example.com")
        try original.write(to: active)
        try selected.write(to: saved)
        try Data("before".utf8).write(to: metadata)
        let exchange = CodexCredentialExchange(active: active, saved: saved, journal: journal, metadata: metadata)
        #expect(throws: CodexCredentialExchange.ExchangeError.self) {
            try exchange.exchange(updatedMetadata: Data("after".utf8),
                                  expectedActiveEmail: "one@example.com", expectedSavedEmail: "two@example.com")
        }
        #expect(try Data(contentsOf: active) == original)
        #expect(try Data(contentsOf: saved) == selected)
        #expect(!FileManager.default.fileExists(atPath: journal.path))
    }

    @Test func refusesCredentialSymlink() throws {
        let root = try temporary.make()
        let active = root.appending(path: "active"), saved = root.appending(path: "saved")
        let target = root.appending(path: "target"), metadata = root.appending(path: "accounts")
        let journal = root.appending(path: "journal")
        try Data("target".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: active, withDestinationURL: target)
        try Data("saved".utf8).write(to: saved)
        try Data("before".utf8).write(to: metadata)
        let exchange = CodexCredentialExchange(active: active, saved: saved, journal: journal, metadata: metadata)
        #expect(throws: CodexCredentialExchange.ExchangeError.self) {
            try exchange.exchange(updatedMetadata: Data("after".utf8))
        }
        #expect(try Data(contentsOf: target) == Data("target".utf8))
        #expect(!FileManager.default.fileExists(atPath: journal.path))
    }
}

@Suite struct CodexReviewRegressionTests {
    private let temporary = TemporaryDirectories("waxwane-review")

    @Test func interruptedVerificationCanRestoreBothAccounts() async throws {
        let root = try temporary.make()
        let main = root.appending(path: "main")
        try FileManager.default.createDirectory(at: main, withIntermediateDirectories: true)
        let store = CodexHomeStore(root: root.appending(path: "waxwane"), keychain: FakeCodexKeychain())
        let home = try await store.createPendingHome()
        let extra = try #require(await store.directory(for: home))
        func auth(_ id: String) throws -> Data {
            let claim = try JSONEncoder().encode(["email": "\(id)@example.com"]).base64EncodedString()
            return try JSONEncoder().encode(["tokens": ["account_id": id, "refresh_token": id, "id_token": "x.\(claim).x"]])
        }
        let a = try auth("a"), b = try auth("b")
        try a.write(to: main.appending(path: "auth.json"))
        try b.write(to: extra.appending(path: "auth.json"))
        await store.rememberMainEmail("a@example.com")
        try await store.commit(home, displayName: "B", email: "b@example.com")
        try await store.switchAccount(id: home.id, mainDirectory: main, deferCommit: true)
        #expect(await store.hasPendingSwitch())
        let reopened = CodexHomeStore(root: root.appending(path: "waxwane"), keychain: FakeCodexKeychain())
        try await reopened.recoverPendingSwitches(mainDirectory: main)
        #expect(try Data(contentsOf: main.appending(path: "auth.json")) == a)
        #expect(try Data(contentsOf: extra.appending(path: "auth.json")) == b)
        #expect(await reopened.homes()[0].email == "a@example.com")
        #expect(!(await reopened.hasPendingSwitch()))
    }

    @Test func staleRemovalConfirmationCannotRemoveChangedAccount() async throws {
        let root = try temporary.make()
        let store = CodexHomeStore(root: root, keychain: FakeCodexKeychain())
        let home = try await store.createPendingHome()
        try await store.commit(home, displayName: "Old", email: "old@example.com")
        let old = try #require(await store.homes().last)
        try await store.rename(id: home.id, to: "Changed")
        await #expect(throws: WaxwaneError.self) { try await store.remove(id: home.id, expected: old) }
        #expect(await store.homes().count == 2)
    }

    @Test func refusesToDeleteKeychainForSymlinkedHome() async throws {
        let root = try temporary.make()
        let keychain = FakeCodexKeychain()
        let store = CodexHomeStore(root: root, keychain: keychain)
        let home = try await store.createPendingHome()
        let directory = try #require(await store.directory(for: home))
        let other = root.appending(path: "other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let key = CodexKeychainAddress.account(for: other)
        try keychain.add(service: CodexKeychainAddress.service, account: key, data: Data("credential".utf8))
        try await store.commit(home, displayName: nil, email: "a@example.com")
        try FileManager.default.removeItem(at: directory)
        try FileManager.default.createSymbolicLink(at: directory, withDestinationURL: other)
        await #expect(throws: WaxwaneError.self) { try await store.remove(id: home.id) }
        #expect(try keychain.read(service: CodexKeychainAddress.service, account: key) == Data("credential".utf8))
        #expect(await store.homes().contains { $0.id == home.id })
    }

    @Test func rejectsConflictingAuthLocks() throws {
        let home = try temporary.make()
        let first = try CodexAuthLocks(homes: [home])
        #expect(throws: WaxwaneError.self) { _ = try CodexAuthLocks(homes: [home]) }
        withExtendedLifetime(first) {}
    }
}
