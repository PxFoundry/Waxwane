import Foundation

/// A user-readable description of an error from an action, shared by the view models.
func userMessage(for error: any Error) -> String {
    guard let error = error as? WaxwaneError else { return error.localizedDescription }
    switch error {
    case .executableNotFound(let name):
        return "\(name) wasn't found"
    case .commandFailed(let command, let message):
        return message.isEmpty ? "\(command) failed" : message
    case .unsupportedSchema:
        return "claude-swap version not supported"
    case .decoding(let detail):
        return "Unexpected response: \(detail)"
    case .rpc(let code, let message):
        return message.isEmpty ? "The request failed (code \(code))" : message
    case .timeout:
        return "Timed out"
    case .duplicateCodexAccount(let email):
        return "\(email) is already added"
    case .loginCancelled:
        return "Login cancelled"
    case .codexMainUnverified:
        return "Couldn't verify your main Codex account; try again."
    }
}
