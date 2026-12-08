import Foundation
import Synchronization
@testable import WaxwaneKit

final class FakeCodexKeychain: CodexKeychain {
    private let values = Mutex<[String: Data]>([:])
    private let blocked = Mutex(false)
    private let deletesBlocked = Mutex(false)
    func blockUpdates(_ value: Bool) { blocked.withLock { $0 = value } }
    func blockDeletes(_ value: Bool) { deletesBlocked.withLock { $0 = value } }
    private func key(_ service: String, _ account: String) -> String { service + "|" + account }
    func read(service: String, account: String) throws -> Data? {
        values.withLock { $0[key(service, account)] }
    }
    func add(service: String, account: String, data: Data) throws {
        values.withLock { $0[key(service, account)] = data }
    }
    func update(service: String, account: String, data: Data) throws {
        if blocked.withLock({ $0 }) { throw Failure.blocked }
        try values.withLock {
            guard $0[key(service, account)] != nil else { throw Failure.missing }
            $0[key(service, account)] = data
        }
    }
    func delete(service: String, account: String) throws {
        if deletesBlocked.withLock({ $0 }) { throw Failure.blocked }
        _ = values.withLock { $0.removeValue(forKey: key(service, account)) }
    }
    enum Failure: Error { case missing, blocked }
}
