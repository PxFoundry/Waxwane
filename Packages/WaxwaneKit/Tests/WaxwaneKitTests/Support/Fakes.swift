import Foundation
import Synchronization
@testable import WaxwaneKit

final class FakeRunner: ProcessRunning {
    private let handler: @Sendable (Command) -> ProcessResult
    private let recorded = Mutex<[Command]>([])

    init(_ handler: @escaping @Sendable (Command) -> ProcessResult) {
        self.handler = handler
    }

    var commands: [Command] { recorded.withLock { $0 } }

    func run(_ command: Command) async throws -> ProcessResult {
        recorded.withLock { $0.append(command) }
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
