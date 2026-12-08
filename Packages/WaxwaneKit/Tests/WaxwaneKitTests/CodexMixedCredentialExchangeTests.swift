import Foundation
import Testing
@testable import WaxwaneKit

@Suite struct CodexMixedCredentialExchangeTests {
    private let temporary = TemporaryDirectories("waxwane-mixed")

    @Test func derivesCodexKeychainAccountFromCanonicalPath() {
        #expect(CodexKeychainAddress.account(for: URL(filePath: "/")) == "cli|8a5edab282632443")
    }

    @Test func removingAnAccountRemovesItsKeychainEntry() async throws {
        let root = try temporary.make()
        let keychain = FakeCodexKeychain()
        let store = CodexHomeStore(root: root, keychain: keychain)
        let home = try await store.createPendingHome()
        let directory = try #require(await store.directory(for: home))
        let key = CodexKeychainAddress.account(for: directory)
        try keychain.add(service: CodexKeychainAddress.service, account: key, data: try auth("first"))
        try await store.commit(home, displayName: nil, email: "first@example.com")
        try await store.remove(id: home.id)
        #expect(try keychain.read(service: CodexKeychainAddress.service, account: key) == nil)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    private func auth(_ id: String) throws -> Data {
        let claims = try JSONEncoder().encode(["email": "\(id)@example.com"]).base64EncodedString()
        return try JSONEncoder().encode(["tokens": ["account_id": id, "refresh_token": id, "id_token": "x.\(claims).x"]])
    }

    @Test(arguments: [false, true]) func exchangesKeychainAndFile(keychainOnBoth: Bool) throws {
        let root = try temporary.make()
        let a = root.appending(path: "a"), b = root.appending(path: "b")
        try FileManager.default.createDirectory(at: a, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: b, withIntermediateDirectories: true)
        let active = a.appending(path: "auth.json"), saved = b.appending(path: "auth.json")
        let metadata = root.appending(path: "accounts"), journal = b.appending(path: "journal")
        let first = try auth("first"), second = try auth("second")
        let keychain = FakeCodexKeychain()
        let activeKey = CodexKeychainAddress.account(for: a), savedKey = CodexKeychainAddress.account(for: b)
        try keychain.add(service: CodexKeychainAddress.service, account: activeKey, data: first)
        if keychainOnBoth {
            try keychain.add(service: CodexKeychainAddress.service, account: savedKey, data: second)
        } else { try second.write(to: saved) }
        try Data("before".utf8).write(to: metadata)
        let files = CodexCredentialExchange(active: active, saved: saved, journal: journal, metadata: metadata)
        let exchange = CodexMixedCredentialExchange(files: files, keychain: keychain)
        if !keychainOnBoth {
            #expect(throws: CodexMixedCredentialExchange.MixedError.self) {
                try exchange.exchange(updatedMetadata: Data("after".utf8), expectedActiveEmail: "first@example.com",
                                      expectedSavedEmail: "second@example.com")
            }
            #expect(try Data(contentsOf: saved) == second)
            #expect(try keychain.read(service: CodexKeychainAddress.service, account: activeKey) == first)
            return
        }
        try exchange.exchange(updatedMetadata: Data("after".utf8), expectedActiveEmail: "first@example.com",
                              expectedSavedEmail: "second@example.com")
        #expect(try keychain.read(service: CodexKeychainAddress.service, account: activeKey) == second)
        if keychainOnBoth {
            #expect(try keychain.read(service: CodexKeychainAddress.service, account: savedKey) == first)
        } else { #expect(try Data(contentsOf: saved) == first) }
        #expect(!FileManager.default.fileExists(atPath: active.path))
        #expect(!FileManager.default.fileExists(atPath: journal.path))
        #expect(try Data(contentsOf: metadata) == Data("after".utf8))
    }

    @Test func interruptionKeepsSecretsInKeychainAndCanRecover() throws {
        let root = try temporary.make()
        let a = root.appending(path: "a"), b = root.appending(path: "b")
        try FileManager.default.createDirectory(at: a, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: b, withIntermediateDirectories: true)
        let active = a.appending(path: "auth.json"), saved = b.appending(path: "auth.json")
        let metadata = root.appending(path: "accounts"), journal = b.appending(path: "journal")
        let first = try auth("first"), second = try auth("second")
        let keychain = FakeCodexKeychain()
        let activeKey = CodexKeychainAddress.account(for: a)
        let savedKey = CodexKeychainAddress.account(for: b)
        try keychain.add(service: CodexKeychainAddress.service, account: activeKey, data: first)
        try keychain.add(service: CodexKeychainAddress.service, account: savedKey, data: second)
        try Data("before".utf8).write(to: metadata)
        let exchange = CodexMixedCredentialExchange(
            files: CodexCredentialExchange(active: active, saved: saved, journal: journal, metadata: metadata),
            keychain: keychain)
        keychain.blockUpdates(true)
        #expect(throws: (any Error).self) {
            try exchange.exchange(updatedMetadata: Data("after".utf8), expectedActiveEmail: "first@example.com",
                                  expectedSavedEmail: "second@example.com")
        }
        let marker = try Data(contentsOf: journal)
        #expect(marker.count < 128)
        #expect(!String(decoding: marker, as: UTF8.self).contains("refresh_token"))
        #expect(try keychain.read(service: CodexKeychainAddress.service, account: savedKey) == second)
        keychain.blockUpdates(false)
        try exchange.recover()
        #expect(try keychain.read(service: CodexKeychainAddress.service, account: savedKey) == second)
        #expect(try keychain.read(service: CodexKeychainAddress.service, account: activeKey) == first)
        #expect(try Data(contentsOf: metadata) == Data("before".utf8))
        #expect(!FileManager.default.fileExists(atPath: journal.path))
    }

    @Test func conflictingFileAndKeychainCopiesAreRefused() throws {
        let root = try temporary.make()
        let a = root.appending(path: "a"), b = root.appending(path: "b")
        try FileManager.default.createDirectory(at: a, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: b, withIntermediateDirectories: true)
        let active = a.appending(path: "auth.json"), saved = b.appending(path: "auth.json")
        let metadata = root.appending(path: "accounts"), journal = b.appending(path: "journal")
        let first = try auth("first"), second = try auth("second")
        try second.write(to: active)
        try second.write(to: saved)
        try Data("before".utf8).write(to: metadata)
        let keychain = FakeCodexKeychain()
        try keychain.add(service: CodexKeychainAddress.service, account: CodexKeychainAddress.account(for: a), data: first)
        let exchange = CodexMixedCredentialExchange(
            files: CodexCredentialExchange(active: active, saved: saved, journal: journal, metadata: metadata),
            keychain: keychain)
        #expect(throws: CodexMixedCredentialExchange.MixedError.self) {
            try exchange.exchange(updatedMetadata: Data("after".utf8), expectedActiveEmail: "first@example.com",
                                  expectedSavedEmail: "second@example.com")
        }
        #expect(try Data(contentsOf: active) == second)
        #expect(!FileManager.default.fileExists(atPath: journal.path))
    }

    @Test func failedJournalCleanupCanResumeWithoutUndoingVerifiedSwitch() throws {
        let root = try temporary.make()
        let a = root.appending(path: "a"), b = root.appending(path: "b")
        try FileManager.default.createDirectory(at: a, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: b, withIntermediateDirectories: true)
        let active = a.appending(path: "auth.json"), saved = b.appending(path: "auth.json")
        let metadata = root.appending(path: "accounts"), journal = b.appending(path: "journal")
        let first = try auth("first"), second = try auth("second")
        let keychain = FakeCodexKeychain()
        let activeKey = CodexKeychainAddress.account(for: a), savedKey = CodexKeychainAddress.account(for: b)
        try keychain.add(service: CodexKeychainAddress.service, account: activeKey, data: first)
        try keychain.add(service: CodexKeychainAddress.service, account: savedKey, data: second)
        try Data("before".utf8).write(to: metadata)
        let exchange = CodexMixedCredentialExchange(
            files: CodexCredentialExchange(active: active, saved: saved, journal: journal, metadata: metadata),
            keychain: keychain)
        try exchange.exchange(updatedMetadata: Data("after".utf8), expectedActiveEmail: "first@example.com",
                              expectedSavedEmail: "second@example.com", deferCommit: true)
        keychain.blockDeletes(true)
        #expect(throws: (any Error).self) { try exchange.finish() }
        #expect(FileManager.default.fileExists(atPath: journal.path))
        keychain.blockDeletes(false)
        try exchange.recover()
        #expect(try keychain.read(service: CodexKeychainAddress.service, account: activeKey) == second)
        #expect(try keychain.read(service: CodexKeychainAddress.service, account: savedKey) == first)
        #expect(try Data(contentsOf: metadata) == Data("after".utf8))
        #expect(!FileManager.default.fileExists(atPath: journal.path))
    }

    @Test func interruptedJournalPreparationCleansUpKeychainBackup() throws {
        let root = try temporary.make()
        let journal = root.appending(path: "journal")
        let journalID = UUID().uuidString
        let keychain = FakeCodexKeychain()
        try keychain.add(service: CodexKeychainAddress.journalService, account: journalID, data: Data("secret".utf8))
        try JSONEncoder().encode(["keychainJournal": journalID, "phase": "preparing"]).write(to: journal)
        let exchange = CodexMixedCredentialExchange(files: CodexCredentialExchange(
            active: root.appending(path: "active"), saved: root.appending(path: "saved"),
            journal: journal, metadata: root.appending(path: "accounts")), keychain: keychain)
        try exchange.recover()
        #expect(try keychain.read(service: CodexKeychainAddress.journalService, account: journalID) == nil)
        #expect(!FileManager.default.fileExists(atPath: journal.path))
    }
}
