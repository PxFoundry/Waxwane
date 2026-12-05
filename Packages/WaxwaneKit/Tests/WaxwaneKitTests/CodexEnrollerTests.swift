import Foundation
import Testing
@testable import WaxwaneKit

@Suite struct CodexEnrollerTests {
    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "waxwane-enroll-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private static func accountJSON(_ email: String) -> String {
        #"{"account":{"email":"\#(email)","planType":"plus","type":"chatgpt","workspaceName":null}}"#
    }

    private func makeEnroller(
        root: URL,
        exitCode: Int32 = 0,
        locator: FakeLocator = FakeLocator(),
        rpc: FakeCodexRPC
    ) -> (CodexEnroller, CodexHomeStore, FakeRunner) {
        let store = CodexHomeStore(root: root)
        let runner = FakeRunner { _ in ProcessResult(exitCode: exitCode, stdout: Data(), stderr: Data()) }
        let enroller = CodexEnroller(store: store, runner: runner, locator: locator, connector: { _ in rpc })
        return (enroller, store, runner)
    }

    private func pendingDirectories(_ root: URL) -> [String] {
        let directory = root.appending(path: "codex-homes")
        return (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
    }

    @Test func enrollsNewAccount() async throws {
        let rpc = FakeCodexRPC(account: Self.accountJSON("new@example.com"))
        let (enroller, store, _) = makeEnroller(root: try makeRoot(), rpc: rpc)
        let account = try await enroller.enroll(displayName: "Work", knownEmails: ["main@example.com"])
        #expect(account.email == "new@example.com")
        #expect(await store.homes().count == 2)
        #expect(await store.homes().last?.displayName == "Work")
        #expect(rpc.closeCount == 1)
    }

    @Test func duplicateOfMainIsRejected() async throws {
        let root = try makeRoot()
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
        let root = try makeRoot()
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
        let root = try makeRoot()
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

    @Test func missingCodexFailsBeforeCreatingHome() async throws {
        let root = try makeRoot()
        let rpc = FakeCodexRPC()
        let (enroller, _, runner) = makeEnroller(root: root, locator: FakeLocator(found: false), rpc: rpc)
        await #expect(throws: WaxwaneError.executableNotFound("codex")) {
            try await enroller.enroll(displayName: nil, knownEmails: [])
        }
        #expect(pendingDirectories(root).isEmpty)
        #expect(runner.commands.isEmpty)
    }

    @Test func readFailureCleansUpAndRethrows() async throws {
        let root = try makeRoot()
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
        let root = try makeRoot()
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
}
