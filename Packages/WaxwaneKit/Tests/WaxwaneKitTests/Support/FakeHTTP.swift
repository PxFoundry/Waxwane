import Foundation
import Synchronization
@testable import WaxwaneKit

final class FakeHTTP: HTTPFetching {
    private let body: Data
    private let gate: FetchGate?
    private let requested = Mutex<[URL]>([])

    /// - Parameter gate: Holds each fetch until it opens, like a slow or hung network.
    init(_ body: String, gate: FetchGate? = nil) {
        self.body = Data(body.utf8)
        self.gate = gate
    }

    var urls: [URL] { requested.withLock { $0 } }

    func data(from url: URL) async throws -> Data {
        requested.withLock { $0.append(url) }
        await gate?.pass()
        return body
    }
}
