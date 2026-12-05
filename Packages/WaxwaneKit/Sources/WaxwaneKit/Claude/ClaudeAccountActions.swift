import Foundation

public enum SwitchStrategy: Sendable {
    case next, best, nextAvailable
}

/// Mutating Claude Code account operations, performed by shelling out to `cswap`.
public protocol ClaudeAccountActions: Sendable {
    func switchTo(number: Int) async throws
    func rotate(_ s: SwitchStrategy) async throws
    func addCurrentLogin() async throws
    func addSetupToken(_ token: String, email: String?) async throws
    func remove(number: Int) async throws
    func setAlias(number: Int, alias: String?) async throws
    func setDisabled(number: Int, _ disabled: Bool) async throws
    func autoSwitchThreshold() async throws -> Int
    func setAutoSwitchThreshold(_ pct: Int) async throws
}

extension ClaudeSwapCLI: ClaudeAccountActions {
    public func switchTo(number: Int) async throws {
        _ = try await runCswap(["switch", String(number), "--json"])
    }

    public func rotate(_ s: SwitchStrategy) async throws {
        let strategy: [String] =
            switch s {
            case .next: []
            case .best: ["--strategy", "best"]
            case .nextAvailable: ["--strategy", "next-available"]
            }
        _ = try await runCswap(["switch"] + strategy + ["--json"])
    }

    public func addCurrentLogin() async throws {
        _ = try await runCswap(["add"])
    }

    /// The token goes to cswap on stdin, never as an argument.
    public func addSetupToken(_ token: String, email: String?) async throws {
        let email = email.map { ["--email", $0] } ?? []
        _ = try await runCswap(["add-token", "-"] + email, stdin: Data((token + "\n").utf8))
    }

    /// claude-swap 1.2.0 asks `[y/N]` via `input()`, so confirm on stdin.
    public func remove(number: Int) async throws {
        _ = try await runCswap(["remove", String(number)], stdin: Data("y\n".utf8))
    }

    public func setAlias(number: Int, alias: String?) async throws {
        _ = try await runCswap(["alias", String(number), alias ?? "--unset"])
    }

    public func setDisabled(number: Int, _ disabled: Bool) async throws {
        _ = try await runCswap([disabled ? "disable" : "enable", String(number)])
    }

    public func autoSwitchThreshold() async throws -> Int {
        let result = try await runCswap(["config", "get", "autoswitch.threshold", "--json"])
        struct Value: Decodable { var value: Double }
        do {
            return Int(try JSONDecoder().decode(Value.self, from: result.stdout).value.rounded())
        } catch {
            throw WaxwaneError.decoding("cswap config get autoswitch.threshold: \(error.localizedDescription)")
        }
    }

    public func setAutoSwitchThreshold(_ pct: Int) async throws {
        _ = try await runCswap(["config", "set", "autoswitch.threshold", String(pct)])
    }
}
