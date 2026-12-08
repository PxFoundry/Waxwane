import Foundation
import Testing
@testable import WaxwaneKit

@Suite struct CodexAccessGateTests {
    @Test func cancelledWaiterReturnsWithoutWaitingForOwner() async throws {
        let gate = CodexAccessGate()
        try await gate.acquire()
        let waiter = Task { try await gate.acquire() }
        await Task.yield()
        waiter.cancel()
        await #expect(throws: CancellationError.self) { try await waiter.value }
        await gate.release()
        try await gate.acquire()
        await gate.release()
    }
}
