import Foundation

/// Adds a Codex account by signing in to a new private home (spec §7.3).
public actor CodexEnroller {
    private let store: CodexHomeStore
    private let runner: any ProcessRunning
    private let locator: any ExecutableLocating
    private let connector: CodexConnector

    public init(
        store: CodexHomeStore,
        runner: any ProcessRunning,
        locator: any ExecutableLocating,
        connector: @escaping CodexConnector
    ) {
        self.store = store
        self.runner = runner
        self.locator = locator
        self.connector = connector
    }

    /// Runs `codex login` in a new private home and lists the home once it's confirmed to be a new account.
    ///
    /// - Parameter knownEmails: The lowercased emails of the Codex accounts already shown, main included.
    /// - Throws: `.duplicateCodexAccount` if the account is already known, `.loginCancelled` if login
    ///   exits non-zero. Any failure removes the new home.
    public func enroll(displayName: String?, knownEmails: Set<String>) async throws -> Account {
        guard let codex = await locator.locate(.codex) else {
            throw WaxwaneError.executableNotFound("codex")
        }
        let home = try await store.createPendingHome()
        do {
            return try await signIn(home, codex: codex, displayName: displayName, knownEmails: knownEmails)
        } catch {
            try? await store.remove(id: home.id)
            throw error
        }
    }

    private func signIn(
        _ home: CodexHome, codex: URL, displayName: String?, knownEmails: Set<String>
    ) async throws -> Account {
        guard let directory = await store.directory(for: home) else { throw WaxwaneError.loginCancelled }
        var environment = await locator.childEnvironment
        environment["CODEX_HOME"] = directory.path(percentEncoded: false)
        let login = try await runner.run(
            Command(executable: codex, arguments: ["login"], environment: environment, timeout: .seconds(600)))
        guard login.exitCode == 0 else { throw WaxwaneError.loginCancelled }

        let client = try await connector(directory)
        let read: CodexAccountRead
        do {
            read = try await client.call("account/read", params: EmptyParams())
        } catch {
            await client.close()
            throw error
        }
        await client.close()

        guard let email = read.account?.email else {
            throw WaxwaneError.commandFailed(command: "codex login", message: "Codex did not report an account email")
        }
        if knownEmails.contains(email.lowercased()) {
            throw WaxwaneError.duplicateCodexAccount(email: email)
        }
        try await store.commit(home, displayName: displayName)
        var committed = home
        committed.displayName = displayName
        return CodexProvider.makeAccount(
            home: committed, account: read.account, limits: nil, mainEmail: nil, fetchedAt: Date())
    }
}
