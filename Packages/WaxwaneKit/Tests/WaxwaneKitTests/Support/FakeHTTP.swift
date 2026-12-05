import Foundation
import Synchronization
@testable import WaxwaneKit

final class FakeHTTP: HTTPFetching {
    private let body: Data
    private let requested = Mutex<[URL]>([])

    init(_ body: String) { self.body = Data(body.utf8) }

    var urls: [URL] { requested.withLock { $0 } }

    func data(from url: URL) async throws -> Data {
        requested.withLock { $0.append(url) }
        return body
    }
}
