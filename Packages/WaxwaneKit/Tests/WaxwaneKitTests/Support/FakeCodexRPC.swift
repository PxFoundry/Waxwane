import Foundation
import Synchronization
@testable import WaxwaneKit

/// A `CodexRPC` that answers from canned JSON and records what it was asked.
final class FakeCodexRPC: CodexRPC {
    struct State {
        var methods: [String] = []
        var limitsParams: [CodexRateLimitsParams] = []
        var closeCount = 0
    }

    static let accountJSON =
        #"{"account":{"email":"main@example.com","planType":"plus","type":"chatgpt","workspaceName":null}}"#
    static let limitsJSON = #"""
        {"rateLimits":{"primary":{"usedPercent":2,"windowDurationMins":300,"resetsAt":1796508050},"secondary":{"usedPercent":3,"windowDurationMins":10080,"resetsAt":1796889073},"planType":"plus"},"rateLimitResetCredits":{"availableCount":1,"credits":[{"id":"c1","title":"Rate limit reset","expiresAt":1797000000}]}}
        """#

    private let account: String
    private let limits: String
    private let failing: Set<String>
    private let state = Mutex(State())

    /// - Parameter failing: Methods that throw `WaxwaneError.timeout` instead of answering.
    init(account: String = accountJSON, limits: String = limitsJSON, failing: Set<String> = []) {
        self.account = account
        self.limits = limits
        self.failing = failing
    }

    var methods: [String] { state.withLock { $0.methods } }
    var limitsParams: [CodexRateLimitsParams] { state.withLock { $0.limitsParams } }
    var closeCount: Int { state.withLock { $0.closeCount } }

    func call<P: Encodable & Sendable, R: Decodable & Sendable>(_ method: String, params: P) async throws -> R {
        state.withLock {
            $0.methods.append(method)
            if let params = params as? CodexRateLimitsParams { $0.limitsParams.append(params) }
        }
        if failing.contains(method) { throw WaxwaneError.timeout }
        let json = method == "account/read" ? account : limits
        return try JSONDecoder().decode(R.self, from: Data(json.utf8))
    }

    func close() async {
        state.withLock { $0.closeCount += 1 }
    }
}

/// A `CodexRPC` whose calls are cancelled, as when the refresh that started them is.
final class CancellingCodexRPC: CodexRPC {
    private let closes = Mutex(0)

    var closeCount: Int { closes.withLock { $0 } }

    func call<P: Encodable & Sendable, R: Decodable & Sendable>(_ method: String, params: P) async throws -> R {
        throw CancellationError()
    }

    func close() async {
        closes.withLock { $0 += 1 }
    }
}
