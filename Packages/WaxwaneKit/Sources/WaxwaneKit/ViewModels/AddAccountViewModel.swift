import Foundation
import Observation

/// The Add Account window: which agent, then the steps to add it.
@MainActor @Observable
public final class AddAccountViewModel {
    public enum Step: Equatable {
        case chooseAgent, claudeInstructions, claudeToken, codexSignIn
        case working(String)
        case done(String)
        case failed(String)
    }

    public var step: Step = .chooseAgent
    public var tokenText = ""
    /// Optional; passed to claude-swap only when not blank.
    public var tokenEmail = ""
    public var codexName = ""

    private let actions: (any ClaudeAccountActions)?
    private let enroller: CodexEnroller
    private let coordinator: UsageCoordinator
    /// The Codex sign-in in progress; cancelling it stops `codex login` and discards the new home.
    private var codexSignIn: Task<Void, Never>?

    public init(actions: (any ClaudeAccountActions)?, enroller: CodexEnroller, coordinator: UsageCoordinator) {
        self.actions = actions
        self.enroller = enroller
        self.coordinator = coordinator
    }

    /// Starts over with empty fields at `agent`'s first step, or at choosing an agent when nil, as when
    /// the window opens again. An action in progress is left alone, since it sets the step itself when
    /// it finishes.
    public func reset(adding agent: Agent? = nil) {
        if case .working = step { return }
        step = switch agent {
        case .claudeCode: .claudeInstructions
        case .codex: .codexSignIn
        case nil: .chooseAgent
        }
        tokenText = ""
        tokenEmail = ""
        codexName = ""
    }

    /// A setup token looks like `sk-ant-oat01-…`: the prefix, then more than a dozen characters.
    public var canSubmitToken: Bool {
        let token = tokenText.trimmingCharacters(in: .whitespacesAndNewlines)
        return token.hasPrefix("sk-ant-") && token.count > 20
    }

    public func addClaudeCurrentLogin() async {
        await addClaude { try await $0.addCurrentLogin() }
    }

    public func addClaudeToken() async {
        guard canSubmitToken else { return }
        let token = tokenText.trimmingCharacters(in: .whitespacesAndNewlines)
        let email = tokenEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        await addClaude { try await $0.addSetupToken(token, email: email.isEmpty ? nil : email) }
        if step == .done("Added") { tokenText = "" }
    }

    /// Whether a Codex sign-in is in progress and can be cancelled.
    public var canCancelSignIn: Bool { codexSignIn != nil }

    /// Cancels a Codex sign-in in progress, which ends at `.failed("Sign-in was cancelled.")`. Called
    /// from the Cancel button, when the Add Account window closes and when Waxwane quits.
    public func cancelSignIn() {
        codexSignIn?.cancel()
    }

    /// Signs in to a new Codex account, returning when the sign-in finishes or is cancelled.
    public func signInCodex() async {
        guard codexSignIn == nil else { return }
        let task = Task { await performCodexSignIn() }
        codexSignIn = task
        await task.value
        codexSignIn = nil
    }

    private func performCodexSignIn() async {
        let trimmed = codexName.trimmingCharacters(in: .whitespacesAndNewlines)
        // A blank name lets the enroller apply the spec §8.4 default.
        let name = trimmed.isEmpty ? nil : trimmed
        let known = Set(
            coordinator.snapshot.accounts.filter { $0.agent == .codex }.compactMap { $0.email?.lowercased() })
        step = .working("Waiting for browser sign-in…")
        let added: Account
        do {
            added = try await enroller.enroll(displayName: name, knownEmails: known)
        } catch WaxwaneError.duplicateCodexAccount(let email) {
            step = .failed(
                "That account is already in Waxwane (\(email)). Each Codex account can only live in one place, or one of them gets signed out.")
            return
        } catch WaxwaneError.loginCancelled {
            step = .failed("Sign-in was cancelled.")
            return
        } catch {
            step = .failed(Task.isCancelled ? "Sign-in was cancelled." : userMessage(for: error))
            return
        }
        await coordinator.refresh(detail: .full, afterChange: true)
        step = .done("Added \(added.displayName)")
    }

    private func addClaude(_ action: (any ClaudeAccountActions) async throws -> Void) async {
        guard let actions else {
            step = .failed("claude-swap isn't set up")
            return
        }
        step = .working("Adding…")
        do {
            try await action(actions)
        } catch {
            step = .failed(userMessage(for: error))
            return
        }
        await coordinator.refresh(detail: .full, afterChange: true)
        step = .done("Added")
    }
}
