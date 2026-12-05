public enum WaxwaneError: Error, Equatable, Sendable {
    case executableNotFound(String)
    case commandFailed(command: String, message: String)
    case unsupportedSchema(Int)
    case decoding(String)
    case rpc(code: Int, message: String)
    case timeout
    case duplicateCodexAccount(email: String)
    case loginCancelled
    /// The main Codex account couldn't be read, so a new account can't be checked against it.
    case codexMainUnverified
}
