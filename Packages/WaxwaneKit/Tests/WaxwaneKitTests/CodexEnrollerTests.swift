import Foundation
import Testing
@testable import WaxwaneKit

/// A class, so each test's temporary root is removed when the test ends.
@Suite final class CodexEnrollerTests {
    private let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "waxwane-enroll-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    private static func accountJSON(_ email: String) -> String {
        #"{"account":{"email":"\#(email)","planType":"plus","type":"chatgpt","workspaceName":null}}"#
    }

    /// `rpc` answers for the new home and `main` for Codex's default home (a nil `CODEX_HOME`).
    private func makeEnroller(
        root: URL,
        exitCode: Int32 = 0,
        locator: FakeLocator = FakeLocator(),
        rpc: FakeCodexRPC,
        main: FakeCodexRPC = FakeCodexRPC(account: CodexEnrollerTests.accountJSON("main@example.com"))
    ) -> (CodexEnroller, CodexHomeStore, FakeRunner) {
        let store = CodexHomeStore(root: root, keychain: FakeCodexKeychain())
        let runner = FakeRunner { _ in ProcessResult(exitCode: exitCode, stdout: Data(), stderr: Data()) }
        let enroller = CodexEnroller(
            store: store, runner: runner, locator: locator, connector: { home in home == nil ? main : rpc })
        return (enroller, store, runner)
    }

    private func pendingDirectories(_ root: URL) -> [String] {
        let directory = root.appending(path: "codex-homes")
        return (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
    }

    @Test func enrollsNewAccount() async throws {
        let rpc = FakeCodexRPC(account: Self.accountJSON("new@example.com"))
        let (enroller, store, _) = makeEnroller(root: root, rpc: rpc)
        let account = try await enroller.enroll(displayName: "Work", knownEmails: ["main@example.com"])
        #expect(account.email == "new@example.com")
        #expect(await store.homes().count == 2)
        #expect(await store.homes().last?.displayName == "Work")
        #expect(rpc.closeCount == 1)
    }

    @Test func duplicateOfMainIsRejected() async throws {
        let rpc = FakeCodexRPC(account: Self.accountJSON("MAIN@example.com"))
        let (enroller, store, _) = makeEnroller(root: root, rpc: rpc)
        await #expect(throws: WaxwaneError.duplicateCodexAccount(email: "MAIN@example.com")) {
            try await enroller.enroll(displayName: nil, knownEmails: ["main@example.com"])
        }
        #expect(await store.homes().count == 1)
        #expect(pendingDirectories(root).isEmpty)
        #expect(rpc.closeCount == 1)
    }

    @Test func loginFailureCleansUp() async throws {
        let rpc = FakeCodexRPC(account: Self.accountJSON("new@example.com"))
        let (enroller, store, _) = makeEnroller(root: root, exitCode: 1, rpc: rpc)
        await #expect(throws: WaxwaneError.loginCancelled) {
            try await enroller.enroll(displayName: nil, knownEmails: [])
        }
        #expect(pendingDirectories(root).isEmpty)
        #expect(await store.homes().count == 1)
        #expect(rpc.methods.isEmpty)
    }

    @Test func loginUsesPrivateHome() async throws {
        let rpc = FakeCodexRPC(account: Self.accountJSON("new@example.com"))
        let (enroller, store, runner) = makeEnroller(root: root, rpc: rpc)
        _ = try await enroller.enroll(displayName: nil, knownEmails: [])
        let command = try #require(runner.commands.first)
        let home = try #require(await store.homes().last)
        let directory = try #require(await store.directory(for: home))
        #expect(command.arguments == ["login"])
        #expect(command.environment["CODEX_HOME"] == directory.path(percentEncoded: false))
        #expect(command.environment["PATH"] == "/fake/bin")
        #expect(command.timeout == .seconds(600))
    }

    @Test func newAccountUsesKeychainWhenMainUsesKeychain() async throws {
        let mainDirectory = root.appending(path: ".codex")
        try FileManager.default.createDirectory(at: mainDirectory, withIntermediateDirectories: true)
        let keychain = FakeCodexKeychain()
        try keychain.add(service: CodexKeychainAddress.service,
                         account: CodexKeychainAddress.account(for: mainDirectory), data: Data("login".utf8))
        let store = CodexHomeStore(root: root.appending(path: "waxwane"), keychain: keychain)
        let runner = FakeRunner { _ in ProcessResult(exitCode: 0, stdout: Data(), stderr: Data()) }
        let locator = FakeLocator(childEnvironment: ["PATH": "/fake/bin", "HOME": root.path])
        let main = FakeCodexRPC(account: Self.accountJSON("main@example.com"))
        let extra = FakeCodexRPC(account: Self.accountJSON("other@example.com"))
        let enroller = CodexEnroller(store: store, runner: runner, locator: locator,
                                     connector: { $0 == nil ? main : extra }, gate: CodexAccessGate())
        _ = try await enroller.enroll(displayName: nil, knownEmails: [])
        let home = try #require(await store.homes().last)
        let directory = try #require(await store.directory(for: home))
        let configuration = try String(contentsOf: directory.appending(path: "config.toml"), encoding: .utf8)
        #expect(configuration == "cli_auth_credentials_store = \"keyring\"\n")
    }

    @Test func missingCodexFailsBeforeCreatingHome() async throws {
        let rpc = FakeCodexRPC()
        let (enroller, _, runner) = makeEnroller(root: root, locator: FakeLocator(found: false), rpc: rpc)
        await #expect(throws: WaxwaneError.executableNotFound("codex")) {
            try await enroller.enroll(displayName: nil, knownEmails: [])
        }
        #expect(pendingDirectories(root).isEmpty)
        #expect(runner.commands.isEmpty)
    }

    @Test func readFailureCleansUpAndRethrows() async throws {
        let rpc = FakeCodexRPC(failing: ["account/read"])
        let (enroller, store, _) = makeEnroller(root: root, rpc: rpc)
        await #expect(throws: WaxwaneError.timeout) {
            try await enroller.enroll(displayName: nil, knownEmails: [])
        }
        #expect(pendingDirectories(root).isEmpty)
        #expect(await store.homes().count == 1)
        #expect(rpc.closeCount == 1)
    }

    @Test func missingEmailIsAFailedEnrolment() async throws {
        let rpc = FakeCodexRPC(account: #"{"account":null}"#)
        let (enroller, _, _) = makeEnroller(root: root, rpc: rpc)
        await #expect(
            throws: WaxwaneError.commandFailed(command: "codex login", message: "Codex did not report an account email")
        ) {
            try await enroller.enroll(displayName: nil, knownEmails: [])
        }
        #expect(pendingDirectories(root).isEmpty)
        #expect(rpc.closeCount == 1)
    }

    // MARK: Duplicate guard against the live main account and stored extras

    /// The snapshot can lack main's email (its read fell back to the session log, or failed), so
    /// main is read live at enrolment.
    @Test func duplicateOfLiveMainIsRejectedWithoutSnapshot() async throws {
        let main = FakeCodexRPC(account: Self.accountJSON("main@example.com"))
        let rpc = FakeCodexRPC(account: Self.accountJSON("Main@Example.com"))
        let (enroller, store, _) = makeEnroller(root: root, rpc: rpc, main: main)
        await #expect(throws: WaxwaneError.duplicateCodexAccount(email: "Main@Example.com")) {
            try await enroller.enroll(displayName: nil, knownEmails: [])
        }
        #expect(await store.homes().count == 1)
        #expect(pendingDirectories(root).isEmpty)
        #expect(main.methods == ["account/read"])
        #expect(main.closeCount == 1)
        #expect(rpc.closeCount == 1)
    }

    @Test func unreadableMainRefusesEnrolment() async throws {
        let main = FakeCodexRPC(failing: ["account/read"])
        let rpc = FakeCodexRPC(account: Self.accountJSON("new@example.com"))
        let (enroller, store, _) = makeEnroller(root: root, rpc: rpc, main: main)
        await #expect(throws: WaxwaneError.codexMainUnverified) {
            try await enroller.enroll(displayName: nil, knownEmails: [])
        }
        #expect(userMessage(for: WaxwaneError.codexMainUnverified)
            == "Couldn't verify your main Codex account; try again.")
        #expect(await store.homes().count == 1)
        #expect(pendingDirectories(root).isEmpty)
        #expect(main.closeCount == 1)
    }

    /// A main home that isn't signed in has no email to clash with.
    @Test func signedOutMainAllowsEnrolment() async throws {
        let main = FakeCodexRPC(account: #"{"account":null}"#)
        let rpc = FakeCodexRPC(account: Self.accountJSON("new@example.com"))
        let (enroller, store, _) = makeEnroller(root: root, rpc: rpc, main: main)
        _ = try await enroller.enroll(displayName: nil, knownEmails: [])
        #expect(await store.homes().count == 2)
    }

    @Test func duplicateOfStoredExtraIsRejected() async throws {
        let rpc = FakeCodexRPC(account: Self.accountJSON("side@example.com"))
        let (enroller, store, _) = makeEnroller(root: root, rpc: rpc)
        let existing = try await store.createPendingHome()
        try await store.commit(existing, displayName: "Side", email: "SIDE@example.com")

        await #expect(throws: WaxwaneError.duplicateCodexAccount(email: "side@example.com")) {
            try await enroller.enroll(displayName: nil, knownEmails: [])
        }
        #expect(await store.homes().map(\.id) == ["main", existing.id])
        #expect(pendingDirectories(root) == [existing.id])
    }

    @Test func enrolmentStoresTheEmail() async throws {
        let rpc = FakeCodexRPC(account: Self.accountJSON("new@example.com"))
        let (enroller, _, _) = makeEnroller(root: root, rpc: rpc)
        _ = try await enroller.enroll(displayName: nil, knownEmails: [])
        #expect(await CodexHomeStore(root: root, keychain: FakeCodexKeychain()).extraEmails() == ["new@example.com"])
    }

    /// With no name given, the spec §8.4 default applies: workspace name, else the email name.
    @Test func blankNameUsesTheSpecDefault() async throws {
        let rpc = FakeCodexRPC(account: Self.accountJSON("new@example.com"))
        let (enroller, store, _) = makeEnroller(root: root, rpc: rpc)
        let account = try await enroller.enroll(displayName: nil, knownEmails: [])
        #expect(account.displayName == "new")
        #expect(await store.homes().last?.displayName == nil)
    }

    // MARK: Follow-up A8

    /// A connection to the new home that can't be opened fails the enrolment and removes the home.
    @Test func connectorFailureCleansUp() async throws {
        let store = CodexHomeStore(root: root, keychain: FakeCodexKeychain())
        let runner = FakeRunner { _ in ProcessResult(exitCode: 0, stdout: Data(), stderr: Data()) }
        let enroller = CodexEnroller(
            store: store, runner: runner, locator: FakeLocator(),
            connector: { _ in throw WaxwaneError.commandFailed(command: "codex app-server", message: "spawn failed") })
        await #expect(throws: WaxwaneError.commandFailed(command: "codex app-server", message: "spawn failed")) {
            try await enroller.enroll(displayName: nil, knownEmails: [])
        }
        #expect(pendingDirectories(root).isEmpty)
        #expect(await store.homes().count == 1)
    }

    /// If the list can't be saved, the account isn't added and its home is removed.
    @Test func commitFailureCleansUp() async throws {
        let rpc = FakeCodexRPC(account: Self.accountJSON("new@example.com"))
        let (enroller, store, _) = makeEnroller(root: root, rpc: rpc)
        // A non-empty directory where the list goes makes the save fail, whoever runs the test.
        try FileManager.default.createDirectory(
            at: root.appending(path: "codex-accounts.json/blocker"), withIntermediateDirectories: true)

        await #expect(throws: (any Error).self) {
            try await enroller.enroll(displayName: nil, knownEmails: [])
        }
        #expect(pendingDirectories(root).isEmpty)
        #expect(await store.homes().count == 1)
        #expect(rpc.closeCount == 1)
    }
}
