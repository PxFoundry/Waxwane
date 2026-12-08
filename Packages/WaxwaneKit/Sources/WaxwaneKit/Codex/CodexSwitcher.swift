import Foundation

/// Coordinates account changes with Waxwane's Codex reads.
public struct CodexSwitcher: Sendable {
    private let store: CodexHomeStore
    private let gate: CodexAccessGate
    private let connector: CodexConnector
    private let mainDirectory: URL
    /// Restarts Codex's background daemon if it's running, so the sessions it serves use the new account.
    private let restartDaemon: @Sendable () async throws -> Void
    /// Codex servers other apps run, which keep the old sign-in and which Waxwane can't restart.
    private let otherCodexServers: @Sendable () -> [CodexServerScanner.Server]

    public init(store: CodexHomeStore, gate: CodexAccessGate, connector: @escaping CodexConnector, mainDirectory: URL,
                restartDaemon: @escaping @Sendable () async throws -> Void = {},
                otherCodexServers: @escaping @Sendable () -> [CodexServerScanner.Server] = { [] }) {
        self.store = store
        self.gate = gate
        self.connector = connector
        self.mainDirectory = mainDirectory
        self.restartDaemon = restartDaemon
        self.otherCodexServers = otherCodexServers
    }

    /// Refuses while another app runs a Codex server: it would keep using the previous account.
    static func refusal(for servers: [CodexServerScanner.Server]) -> WaxwaneError? {
        guard !servers.isEmpty else { return nil }
        let owners = Array(Set(servers.compactMap(\.owner))).sorted()
        let message: String
        if owners.isEmpty {
            let pids = servers.map { String($0.pid) }.joined(separator: ", ")
            message = "Another Codex process is running (pid \(pids)) and would keep using the current account. Close it, then switch."
        } else {
            let names = owners.joined(separator: " and ")
            message = "Codex is running in \(names) and would keep using the current account. Close its Codex threads, then switch."
        }
        return .commandFailed(command: "Codex", message: message)
    }

    /// The switch itself succeeded, but Codex's background daemon still has the old account.
    public struct DaemonRestartFailed: LocalizedError {
        public let underlying: String
        public var errorDescription: String? {
            "Switched accounts, but Codex's background server couldn't restart (\(underlying)), so sessions it "
                + "serves still use the previous account. Run “codex app-server daemon restart” in Terminal."
        }
    }

    public func switchTo(id: String) async throws {
        try await gate.acquire()
        do {
            try Task.checkCancellation()
            try await store.requireNoPendingSwitch()
            if let refusal = Self.refusal(for: otherCodexServers()) { throw refusal }
            let homes = await store.homes()
            guard let main = homes.first, let selected = homes.first(where: { $0.id == id && !$0.isMain }),
                  let expectedMain = main.email, let expectedSelected = selected.email else {
                throw WaxwaneError.commandFailed(command: "Codex", message: "Refresh both accounts before switching.")
            }
            let selectedDirectory = await store.directory(for: selected)
            let activeEmail = try await email(home: nil)
            let selectedEmail = try await email(home: selectedDirectory)
            guard activeEmail?.lowercased() == expectedMain.lowercased(),
                  selectedEmail?.lowercased() == expectedSelected.lowercased() else {
                throw WaxwaneError.commandFailed(command: "Codex", message: "Account sign-ins changed. Refresh before switching.")
            }
            try await store.switchAccount(id: id, mainDirectory: mainDirectory, deferCommit: true)
            // Codex can choose another credential backend despite files or direct Keychain items
            // existing. Confirm what fresh Codex processes actually read before reporting success.
            do {
                let newActive = try await email(home: nil)
                let newSaved = try await email(home: selectedDirectory)
                guard newActive?.lowercased() == expectedSelected.lowercased(),
                      newSaved?.lowercased() == expectedMain.lowercased() else {
                    throw WaxwaneError.commandFailed(command: "Codex", message: "Codex used a different credential store.")
                }
            } catch {
                do {
                    try await store.recoverPendingSwitches(mainDirectory: mainDirectory)
                } catch {
                    throw WaxwaneError.commandFailed(command: "Codex", message: "Couldn't verify or restore the switch. Check both Codex accounts before using them.")
                }
                throw WaxwaneError.commandFailed(command: "Codex", message: "Codex couldn't verify the switched accounts; the previous credentials were restored.")
            }
            do {
                try await store.finishSwitch(id: id, mainDirectory: mainDirectory)
            } catch {
                // The switch was verified, so it's kept: never offer to undo it over a cleanup failure.
                do {
                    try await store.discardPendingSwitches(mainDirectory: mainDirectory)
                } catch {
                    throw WaxwaneError.commandFailed(command: "Codex",
                        message: "The accounts were switched, but Waxwane couldn't clear its recovery data. Choose Discard recovery data in Settings.")
                }
            }
            await gate.release()
        } catch {
            await gate.release()
            throw error
        }
        // The daemon keeps the sign-in it started with; restart it so new sessions use the new account.
        do {
            try await restartDaemon()
        } catch {
            throw DaemonRestartFailed(underlying: userMessage(for: error))
        }
    }

    public func recover() async throws {
        try await gate.acquire()
        do {
            try await store.recoverPendingSwitches(mainDirectory: mainDirectory)
            await gate.release()
        } catch {
            await gate.release()
            throw error
        }
    }

    /// Drops interrupted-switch recovery data, keeping the Codex credentials as they are now.
    public func discardRecovery() async throws {
        try await gate.acquire()
        do {
            try await store.discardPendingSwitches(mainDirectory: mainDirectory)
            await gate.release()
        } catch {
            await gate.release()
            throw error
        }
    }

    public func remove(id: String, expected: CodexHome?) async throws {
        try await gate.acquire()
        do {
            try Task.checkCancellation()
            try await store.remove(id: id, expected: expected)
            await gate.release()
        } catch {
            await gate.release()
            throw error
        }
    }

    public func rename(id: String, to name: String?, expected: CodexHome?) async throws {
        try await gate.acquire()
        do {
            try Task.checkCancellation()
            try await store.rename(id: id, to: name, expected: expected)
            await gate.release()
        } catch {
            await gate.release()
            throw error
        }
    }

    private func email(home: URL?) async throws -> String? {
        let client = try await connector(home)
        do {
            let result: CodexAccountRead = try await client.call("account/read", params: EmptyParams())
            await client.close()
            return result.account?.email
        } catch {
            await client.close()
            throw error
        }
    }
}
