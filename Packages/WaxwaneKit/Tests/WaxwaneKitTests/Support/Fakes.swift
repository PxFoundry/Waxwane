import Foundation
import Synchronization
@testable import WaxwaneKit

final class FakeRunner: ProcessRunning {
    private let handler: @Sendable (Command) -> ProcessResult
    private let failure: @Sendable (Command) -> (any Error)?
    private let recorded = Mutex<[Command]>([])

    /// - Parameter failure: An error to throw instead of running `command`, or nil to run it.
    init(
        failure: @escaping @Sendable (Command) -> (any Error)? = { _ in nil },
        _ handler: @escaping @Sendable (Command) -> ProcessResult
    ) {
        self.failure = failure
        self.handler = handler
    }

    var commands: [Command] { recorded.withLock { $0 } }

    func run(_ command: Command) async throws -> ProcessResult {
        recorded.withLock { $0.append(command) }
        if let error = failure(command) { throw error }
        return handler(command)
    }
}

/// Resolves every tool to `/fake/<tool>`, or nothing when `found` is false.
struct FakeLocator: ExecutableLocating {
    var found = true
    /// Tools that resolve to nothing even when `found` is true.
    var missing: Set<Tool> = []
    var childEnvironment: [String: String] = ["PATH": "/fake/bin", "HOME": "/fake"]

    func locate(_ tool: Tool) async -> URL? {
        found && !missing.contains(tool) ? URL(filePath: "/fake/\(tool.rawValue)") : nil
    }

    func invalidate() async {}
}

/// Reports claude-swap's menu bar status from a closure, so tests can change it or hold it.
struct FakeLegacyProbe: LegacyMenuBarProbing {
    private let read: @Sendable () async -> LegacyMenuBarStatus

    init(_ status: LegacyMenuBarStatus = .notInstalled) {
        read = { status }
    }

    init(read: @escaping @Sendable () async -> LegacyMenuBarStatus) {
        self.read = read
    }

    func status() async -> LegacyMenuBarStatus { await read() }
}
