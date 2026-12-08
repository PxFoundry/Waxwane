import Foundation

/// Adds a Codex account by signing in to a new private home (spec §7.3).
public actor CodexEnroller {
    private let store: CodexHomeStore
    private let runner: any ProcessRunning
    private let locator: any ExecutableLocating
    private let connector: CodexConnector
    private let gate: CodexAccessGate?

    public init(
        store: CodexHomeStore,
        runner: any ProcessRunning,
        locator: any ExecutableLocating,
        connector: @escaping CodexConnector,
        gate: CodexAccessGate? = nil
    ) {
        self.store = store
        self.runner = runner
        self.locator = locator
        self.connector = connector
        self.gate = gate
    }

    /// Runs `codex login` in a new private home and lists the home once it's confirmed to be a new account.
    ///
    /// The duplicate guard compares the new account's email with the main account's, read live from
    /// `~/.codex`, with the emails stored for the extra homes, and with `knownEmails`.
    ///
    /// - Parameters:
    ///   - displayName: A name set in Waxwane, or nil for the spec §8.4 default (workspace name, else
    ///     the email name).
    ///   - knownEmails: Further lowercased emails to refuse, such as the Codex accounts on show.
    /// - Throws: `.duplicateCodexAccount` if the account is already known, `.codexMainUnverified` if the
    ///   main account can't be read, `.loginCancelled` if login exits non-zero, and `CancellationError`
    ///   if the task is cancelled, which also stops `codex login`. Any failure removes the new home.
    public func enroll(displayName: String?, knownEmails: Set<String>) async throws -> Account {
        try await store.requireNoPendingSwitch()
        return try await enrollUnlocked(displayName: displayName, knownEmails: knownEmails)
    }

    private func enrollUnlocked(displayName: String?, knownEmails: Set<String>) async throws -> Account {
        guard let codex = await locator.locate(.codex) else {
            throw WaxwaneError.executableNotFound("codex")
        }
        let home = try await store.createPendingHome()
        do {
            if let userHome = locator.childEnvironment["HOME"] {
                try await gate?.acquire()
                let usesKeychain: Bool
                do {
                    try Task.checkCancellation()
                    try await store.requireNoPendingSwitch()
                    usesKeychain = try await store.mainUsesKeychainOnly(
                        directory: URL(filePath: userHome).appending(path: ".codex"))
                    await gate?.release()
                } catch {
                    await gate?.release()
                    throw error
                }
                if usesKeychain {
                    let directory = await store.directory(ofExtra: home)
                    try Data("cli_auth_credentials_store = \"keyring\"\n".utf8)
                        .write(to: directory.appending(path: "config.toml"), options: .atomic)
                }
            }
            return try await signIn(home, codex: codex, displayName: displayName, knownEmails: knownEmails)
        } catch {
            try? await store.discardPending(home)
            throw error
        }
    }

    private func signIn(
        _ home: CodexHome, codex: URL, displayName: String?, knownEmails: Set<String>
    ) async throws -> Account {
        let directory = await store.directory(ofExtra: home)
        var environment = locator.childEnvironment
        environment["CODEX_HOME"] = directory.path(percentEncoded: false)
        let login = try await runner.run(
            Command(executable: codex, arguments: ["login"], environment: environment, timeout: .seconds(600)))
        guard login.exitCode == 0 else { throw WaxwaneError.loginCancelled }

        let read = try await readAccount(home: directory)
        guard let email = read.account?.email else {
            throw WaxwaneError.commandFailed(command: "codex login", message: "Codex did not report an account email")
        }

        try await gate?.acquire()
        do {
            try Task.checkCancellation()
            try await store.requireNoPendingSwitch()
            var taken = knownEmails.union(await store.extraEmails())
            if let mainEmail = try await mainEmail() { taken.insert(mainEmail.lowercased()) }
            if taken.contains(email.lowercased()) { throw WaxwaneError.duplicateCodexAccount(email: email) }
            try await store.commit(home, displayName: displayName, email: email)
            await gate?.release()
        } catch {
            await gate?.release()
            throw error
        }
        var committed = home
        committed.displayName = displayName
        committed.email = email
        return CodexProvider.makeAccount(
            home: committed, account: read.account, limits: nil, mainEmail: nil, fetchedAt: Date())
    }

    /// The main account's email, read live from Codex's default home; nil when it isn't signed in.
    private func mainEmail() async throws -> String? {
        do {
            return try await readAccount(home: nil).account?.email
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw WaxwaneError.codexMainUnverified
        }
    }

    /// Reads `account/read` for a home, closing the connection on every path.
    private func readAccount(home: URL?) async throws -> CodexAccountRead {
        let client = try await connector(home)
        do {
            let read: CodexAccountRead = try await client.call("account/read", params: EmptyParams())
            await client.close()
            return read
        } catch {
            await client.close()
            throw error
        }
    }
}
