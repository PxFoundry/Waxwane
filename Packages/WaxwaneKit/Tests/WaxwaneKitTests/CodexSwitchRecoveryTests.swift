import Foundation
import Testing
@testable import WaxwaneKit

@Suite struct CodexSwitchRecoveryTests {
    private let temporary = TemporaryDirectories("waxwane-switch-recovery")

    private func auth(_ email: String, refresh: String) throws -> Data {
        let claims = try JSONEncoder().encode(["email": email]).base64EncodedString()
        // Sorted keys, so two calls for the same credential give the same bytes.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(["tokens": ["refresh_token": refresh, "id_token": "x.\(claims).x"]])
    }

    private struct Homes {
        let root: URL, a: URL, b: URL
        var active: URL { a.appending(path: "auth.json") }
        var saved: URL { b.appending(path: "auth.json") }
        var metadata: URL { root.appending(path: "accounts") }
        var journal: URL { b.appending(path: "journal") }
    }

    private func homes() throws -> Homes {
        let root = try temporary.make()
        let homes = Homes(root: root, a: root.appending(path: "a"), b: root.appending(path: "b"))
        try FileManager.default.createDirectory(at: homes.a, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: homes.b, withIntermediateDirectories: true)
        try Data("before".utf8).write(to: homes.metadata)
        return homes
    }

    // MARK: File-backed recovery

    @Test func fileRecoveryRestoresCopiesRefreshedAfterTheSwap() throws {
        let homes = try homes()
        let first = try auth("first@example.com", refresh: "first-1")
        let second = try auth("second@example.com", refresh: "second-1")
        try first.write(to: homes.active)
        try second.write(to: homes.saved)
        let files = CodexCredentialExchange(active: homes.active, saved: homes.saved, journal: homes.journal,
                                            metadata: homes.metadata)
        try files.exchange(updatedMetadata: Data("after".utf8), deferCommit: true)
        // Verification started Codex in both homes, which refreshed both swapped sign-ins.
        let refreshedSecond = try auth("second@example.com", refresh: "second-2")
        let refreshedFirst = try auth("first@example.com", refresh: "first-2")
        try refreshedSecond.write(to: homes.active)
        try refreshedFirst.write(to: homes.saved)
        try files.recover()
        #expect(try Data(contentsOf: homes.active) == refreshedFirst)
        #expect(try Data(contentsOf: homes.saved) == refreshedSecond)
        #expect(try Data(contentsOf: homes.metadata) == Data("before".utf8))
        #expect(!FileManager.default.fileExists(atPath: homes.journal.path))
    }

    @Test func fileRecoveryRefusesAnotherAccount() throws {
        let homes = try homes()
        try auth("first@example.com", refresh: "first-1").write(to: homes.active)
        try auth("second@example.com", refresh: "second-1").write(to: homes.saved)
        let files = CodexCredentialExchange(active: homes.active, saved: homes.saved, journal: homes.journal,
                                            metadata: homes.metadata)
        try files.exchange(updatedMetadata: Data("after".utf8), deferCommit: true)
        let other = try auth("third@example.com", refresh: "third-1")
        try other.write(to: homes.active)
        #expect(throws: CodexCredentialExchange.ExchangeError.credentialsChanged) { try files.recover() }
        #expect(try Data(contentsOf: homes.active) == other)
        #expect(FileManager.default.fileExists(atPath: homes.journal.path))
    }

    @Test func fileRecoveryStoppedPartwayKeepsBothRefreshedSignIns() throws {
        let homes = try homes()
        try auth("first@example.com", refresh: "first-1").write(to: homes.active)
        try auth("second@example.com", refresh: "second-1").write(to: homes.saved)
        let files = CodexCredentialExchange(active: homes.active, saved: homes.saved, journal: homes.journal,
                                            metadata: homes.metadata)
        try files.exchange(updatedMetadata: Data("after".utf8), deferCommit: true)
        let refreshedSecond = try auth("second@example.com", refresh: "second-2")
        let refreshedFirst = try auth("first@example.com", refresh: "first-2")
        try refreshedSecond.write(to: homes.active)
        try refreshedFirst.write(to: homes.saved)
        // The saved home can't be written: recovery stops after restoring the active slot. The journal
        // lives in the saved home too, so it moves next to the active one for this test.
        let journal = homes.a.appending(path: "journal")
        try FileManager.default.moveItem(at: homes.journal, to: journal)
        let partway = CodexCredentialExchange(active: homes.active, saved: homes.saved, journal: journal,
                                              metadata: homes.metadata)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: homes.b.path)
        #expect(throws: (any Error).self) { try partway.recover() }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: homes.b.path)
        #expect(try Data(contentsOf: homes.active) == refreshedFirst)
        // Only the journal still has the refreshed second sign-in; the next recovery restores it.
        try partway.recover()
        #expect(try Data(contentsOf: homes.active) == refreshedFirst)
        #expect(try Data(contentsOf: homes.saved) == refreshedSecond)
        #expect(!FileManager.default.fileExists(atPath: journal.path))
    }

    // MARK: Keychain-backed recovery and discard

    private func keychainExchange(_ homes: Homes, keychain: FakeCodexKeychain) throws -> CodexMixedCredentialExchange {
        let activeKey = CodexKeychainAddress.account(for: homes.a)
        let savedKey = CodexKeychainAddress.account(for: homes.b)
        try keychain.add(service: CodexKeychainAddress.service, account: activeKey,
                         data: auth("first@example.com", refresh: "first-1"))
        try keychain.add(service: CodexKeychainAddress.service, account: savedKey,
                         data: auth("second@example.com", refresh: "second-1"))
        let files = CodexCredentialExchange(active: homes.active, saved: homes.saved, journal: homes.journal,
                                            metadata: homes.metadata)
        let exchange = CodexMixedCredentialExchange(files: files, keychain: keychain)
        try exchange.exchange(updatedMetadata: Data("after".utf8), expectedActiveEmail: "first@example.com",
                              expectedSavedEmail: "second@example.com", deferCommit: true)
        return exchange
    }

    @Test func keychainRecoveryRestoresCopiesRefreshedAfterTheSwap() throws {
        let homes = try homes()
        let keychain = FakeCodexKeychain()
        let exchange = try keychainExchange(homes, keychain: keychain)
        let activeKey = CodexKeychainAddress.account(for: homes.a)
        let savedKey = CodexKeychainAddress.account(for: homes.b)
        let refreshedSecond = try auth("second@example.com", refresh: "second-2")
        try keychain.update(service: CodexKeychainAddress.service, account: activeKey, data: refreshedSecond)
        try exchange.recover()
        #expect(try keychain.read(service: CodexKeychainAddress.service, account: activeKey)
            == auth("first@example.com", refresh: "first-1"))
        #expect(try keychain.read(service: CodexKeychainAddress.service, account: savedKey) == refreshedSecond)
        #expect(!FileManager.default.fileExists(atPath: homes.journal.path))
    }

    @Test func keychainRecoveryStoppedPartwayKeepsBothRefreshedSignIns() throws {
        let homes = try homes()
        let keychain = FakeCodexKeychain()
        let exchange = try keychainExchange(homes, keychain: keychain)
        let activeKey = CodexKeychainAddress.account(for: homes.a)
        let savedKey = CodexKeychainAddress.account(for: homes.b)
        let refreshedSecond = try auth("second@example.com", refresh: "second-2")
        let refreshedFirst = try auth("first@example.com", refresh: "first-2")
        try keychain.update(service: CodexKeychainAddress.service, account: activeKey, data: refreshedSecond)
        try keychain.update(service: CodexKeychainAddress.service, account: savedKey, data: refreshedFirst)
        keychain.blockUpdates(account: savedKey, true)
        #expect(throws: (any Error).self) { try exchange.recover() }
        keychain.blockUpdates(account: savedKey, false)
        #expect(try keychain.read(service: CodexKeychainAddress.service, account: activeKey) == refreshedFirst)
        try exchange.recover()
        #expect(try keychain.read(service: CodexKeychainAddress.service, account: activeKey) == refreshedFirst)
        #expect(try keychain.read(service: CodexKeychainAddress.service, account: savedKey) == refreshedSecond)
        #expect(!FileManager.default.fileExists(atPath: homes.journal.path))
    }

    @Test func discardKeepsCredentialsAndDeletesRecoveryRecord() throws {
        let homes = try homes()
        let keychain = FakeCodexKeychain()
        let exchange = try keychainExchange(homes, keychain: keychain)
        let activeKey = CodexKeychainAddress.account(for: homes.a)
        let other = try auth("third@example.com", refresh: "third-1")
        try keychain.update(service: CodexKeychainAddress.service, account: activeKey, data: other)
        #expect(throws: CodexCredentialExchange.ExchangeError.credentialsChanged) { try exchange.recover() }
        let marker = try JSONSerialization.jsonObject(with: Data(contentsOf: homes.journal)) as? [String: Any]
        let recordID = try #require(marker?["keychainJournal"] as? String)
        try exchange.discard { _, _, _ in nil }
        #expect(!FileManager.default.fileExists(atPath: homes.journal.path))
        #expect(try keychain.read(service: CodexKeychainAddress.journalService, account: recordID) == nil)
        #expect(try keychain.read(service: CodexKeychainAddress.service, account: activeKey) == other)
    }

    @Test func storeDiscardUnblocksCodex() async throws {
        let root = try temporary.make()
        let main = root.appending(path: "main")
        try FileManager.default.createDirectory(at: main, withIntermediateDirectories: true)
        let store = CodexHomeStore(root: root.appending(path: "waxwane"), keychain: FakeCodexKeychain())
        let home = try await store.createPendingHome()
        let directory = try #require(await store.directory(for: home))
        try await store.commit(home, displayName: nil, email: "second@example.com")
        try Data("{}".utf8).write(to: directory.appending(path: "switch-journal.json"))
        await #expect(throws: WaxwaneError.self) { try await store.requireNoPendingSwitch() }
        try await store.discardPendingSwitches(mainDirectory: main)
        try await store.requireNoPendingSwitch()
        #expect(await store.homes().count == 2)
    }

    /// Sets up a switch from one@ (main) to two@ (extra "Two") that was interrupted before its
    /// journal was cleared, so the credentials and labels are swapped.
    private func interruptedSwitch() async throws -> (store: CodexHomeStore, main: URL, extra: URL, root: URL) {
        let root = try temporary.make()
        let main = root.appending(path: "main")
        try FileManager.default.createDirectory(at: main, withIntermediateDirectories: true)
        let store = CodexHomeStore(root: root.appending(path: "waxwane"), keychain: FakeCodexKeychain())
        let home = try await store.createPendingHome()
        let extra = try #require(await store.directory(for: home))
        try auth("one@example.com", refresh: "one-1").write(to: main.appending(path: "auth.json"))
        try auth("two@example.com", refresh: "two-1").write(to: extra.appending(path: "auth.json"))
        await store.rememberMainEmail("one@example.com")
        try await store.commit(home, displayName: "Two", email: "two@example.com")
        try await store.switchAccount(id: home.id, mainDirectory: main, deferCommit: true)
        return (store, main, extra, root)
    }

    @Test func discardKeepsLabelsMatchingSwappedCredentials() async throws {
        let (store, main, _, root) = try await interruptedSwitch()
        try await store.discardPendingSwitches(mainDirectory: main)
        let homes = await store.homes()
        #expect(homes[0].email == "two@example.com")
        #expect(homes[0].displayName == "Two")
        #expect(homes[1].email == "one@example.com")
        let relaunched = await CodexHomeStore(root: root.appending(path: "waxwane"), keychain: FakeCodexKeychain()).homes()
        #expect(relaunched == homes)
    }

    @Test func discardRestoresLabelsWhenCredentialsWentBack() async throws {
        let (store, main, extra, _) = try await interruptedSwitch()
        // The credentials are back as before the switch (refreshed), but the labels aren't.
        try auth("one@example.com", refresh: "one-2").write(to: main.appending(path: "auth.json"))
        try auth("two@example.com", refresh: "two-2").write(to: extra.appending(path: "auth.json"))
        try await store.discardPendingSwitches(mainDirectory: main)
        let homes = await store.homes()
        #expect(homes[0].email == "one@example.com")
        #expect(homes[0].displayName == nil)
        #expect(homes[1].email == "two@example.com")
        #expect(homes[1].displayName == "Two")
    }

    @Test func discardKeepsLabelsWhenAnotherAccountSignedIn() async throws {
        let (store, main, _, _) = try await interruptedSwitch()
        let before = await store.homes()
        try auth("three@example.com", refresh: "three-1").write(to: main.appending(path: "auth.json"))
        try await store.discardPendingSwitches(mainDirectory: main)
        #expect(await store.homes() == before)
        try await store.requireNoPendingSwitch()
    }

    @Test func switchingWorksOnceAnUnreadableListIsReplaced() async throws {
        let root = try temporary.make()
        let main = root.appending(path: "main")
        let waxwane = root.appending(path: "waxwane")
        try FileManager.default.createDirectory(at: main, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: waxwane, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: waxwane.appending(path: "codex-accounts.json"))
        let store = CodexHomeStore(root: waxwane, keychain: FakeCodexKeychain())
        let home = try await store.createPendingHome()
        let extra = try #require(await store.directory(for: home))
        try auth("one@example.com", refresh: "one-1").write(to: main.appending(path: "auth.json"))
        try auth("two@example.com", refresh: "two-1").write(to: extra.appending(path: "auth.json"))
        await store.rememberMainEmail("one@example.com")
        // Adding the account sets the unreadable list aside and saves a new one.
        try await store.commit(home, displayName: "Two", email: "two@example.com")
        try await store.switchAccount(id: home.id, mainDirectory: main)
        #expect(await store.homes()[0].email == "two@example.com")
    }

    // MARK: Sweep

    @Test func sweepKeepsGoingWhenKeychainDeletesFail() async throws {
        let root = try temporary.make()
        let keychain = FakeCodexKeychain()
        let first = CodexHomeStore(root: root, keychain: keychain)
        let kept = try await first.createPendingHome()
        let gone = try await first.createPendingHome()
        let goneDirectory = try #require(await first.directory(for: gone))
        try FileManager.default.removeItem(at: goneDirectory)
        keychain.blockDeletes(true)
        let relaunched = CodexHomeStore(root: root, keychain: keychain)
        #expect(try await relaunched.sweepUncommittedHomes().isEmpty)
        let keptDirectory = try #require(await relaunched.directory(for: kept))
        #expect(FileManager.default.fileExists(atPath: keptDirectory.path))
        keychain.blockDeletes(false)
        // The id whose directory was already gone was pruned; the failed one is retried.
        #expect(try await relaunched.sweepUncommittedHomes() == [kept.id])
        #expect(!FileManager.default.fileExists(atPath: keptDirectory.path))
    }

    // MARK: Stored extra emails

    @Test func extraWithoutStoredEmailIsNotSwitchableUntilRead() async throws {
        let root = try temporary.make()
        let store = CodexHomeStore(root: root, keychain: FakeCodexKeychain())
        let home = try await store.createPendingHome()
        try await store.commit(home, displayName: "Two")
        let legacy = try #require(await store.homes().last)
        let account = CodexAccountRead.Account(email: "two@example.com", planType: nil, type: nil, workspaceName: nil)
        #expect(!CodexProvider.makeAccount(home: legacy, account: account, limits: nil, mainEmail: nil,
                                           fetchedAt: Date()).canSwitch)
        await store.rememberExtraEmail(id: home.id, email: "two@example.com")
        let read = try #require(await store.homes().last)
        #expect(read.email == "two@example.com")
        #expect(CodexProvider.makeAccount(home: read, account: account, limits: nil, mainEmail: nil,
                                          fetchedAt: Date()).canSwitch)
        // Saved, so it survives a relaunch.
        #expect(await CodexHomeStore(root: root, keychain: FakeCodexKeychain()).homes().last?.email == "two@example.com")
    }

    // MARK: Locks

    @Test func lockOpenFailureIsNotReportedAsInUse() throws {
        let missing = try temporary.make().appending(path: "missing")
        do {
            _ = try CodexAuthLocks(homes: [missing])
            Issue.record("Expected the lock to fail")
        } catch let WaxwaneError.commandFailed(_, message) {
            #expect(!message.contains("in use"))
            #expect(message.contains("No such file"))
        }
    }
}

@Suite struct CodexPrivateDirectoryTests {
    private let temporary = TemporaryDirectories("waxwane-private-directory")

    /// A root with no symlinks in its path, like Application Support. The temporary directory sits
    /// behind /var -> /private/var, which hid a trailing-slash mismatch in the check.
    @Test func homeUnderASymlinkFreeRootIsPrivate() async throws {
        // Built like the app's root: Application Support has no symlinks and is marked a directory.
        let resolved = try temporary.make().resolvingSymlinksInPath()
        let root = URL(filePath: resolved.path(percentEncoded: false), directoryHint: .isDirectory)
        let store = CodexHomeStore(root: root, keychain: FakeCodexKeychain())
        let home = try await store.createPendingHome()
        try await store.commit(home, displayName: nil, email: "two@example.com")
        let directory = try #require(await store.directory(for: home))
        try await store.remove(id: home.id)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }
}
