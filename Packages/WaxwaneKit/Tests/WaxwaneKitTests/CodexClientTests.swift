import Foundation
import Synchronization
import Testing
@testable import WaxwaneKit

@Suite(.timeLimit(.minutes(1))) struct CodexClientTests {
    private static let codex = URL(filePath: "/fake/codex")
    private static let environment = ["PATH": "/fake/bin", "HOME": "/fake"]
    private static let accountJSON =
        #"{"account":{"email":"main@example.com","planType":"plus","type":"chatgpt","workspaceName":null}}"#
    private static let rateLimitsJSON = #"""
        {"rateLimits":{"primary":{"usedPercent":2,"windowDurationMins":300,"resetsAt":1796508050},"secondary":{"usedPercent":3,"windowDurationMins":10080,"resetsAt":1796889073},"planType":"plus"},"rateLimitResetCredits":{"availableCount":1,"credits":[{"id":"c1","title":"Rate limit reset","expiresAt":1797000000,"grantedAt":1796000000,"resetType":"codexRateLimits","status":"available"}]},"rateLimitsByLimitId":{"codex":{}}}
        """#

    private func connect(
        _ process: ScriptedProcess,
        codexHome: URL? = nil,
        timeout: Duration = .seconds(5)
    ) async throws -> (CodexAppServerClient, FakeSpawner) {
        let spawner = FakeSpawner(process)
        let client = try await CodexAppServerClient.connect(
            spawner: spawner, codex: Self.codex, codexHome: codexHome,
            environment: Self.environment, clientVersion: "1.2.3", timeout: timeout)
        return (client, spawner)
    }

    /// Polls `condition` for up to five seconds.
    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    @Test func handshakeThenCall() async throws {
        let process = ScriptedProcess { method, id in
            method == "account/read" ? [ScriptedProcess.result(id: id, Self.accountJSON)] : []
        }
        let (client, spawner) = try await connect(process)
        let read: CodexAccountRead = try await client.call("account/read", params: EmptyParams())
        await client.close()

        #expect(read.account?.email == "main@example.com")
        #expect(read.account?.planType == "plus")

        let messages = process.writtenMessages
        try #require(messages.count == 3)
        #expect(messages[0]["jsonrpc"] as? String == "2.0")
        #expect(messages[0]["id"] as? Int == 1)
        #expect(messages[0]["method"] as? String == "initialize")
        let clientInfo = (messages[0]["params"] as? [String: Any])?["clientInfo"] as? [String: Any]
        #expect(clientInfo?["name"] as? String == "waxwane")
        #expect(clientInfo?["version"] as? String == "1.2.3")
        #expect(messages[1]["method"] as? String == "initialized")
        #expect(messages[1]["jsonrpc"] as? String == "2.0")
        #expect(messages[1]["id"] == nil)
        #expect(messages[2]["method"] as? String == "account/read")
        #expect((messages[2]["id"] as? Int ?? 0) > 1)

        let command = try #require(spawner.commands.first)
        #expect(command.executable == Self.codex)
        #expect(command.arguments == ["app-server"])
    }

    @Test func closeWaitsForProcessExit() async throws {
        let process = ScriptedProcess(finishOnTerminate: false)
        let (client, _) = try await connect(process)
        let finished = Mutex(false)
        let task = Task {
            await client.close()
            finished.withLock { $0 = true }
        }
        #expect(await waitUntil { process.terminated })
        #expect(!finished.withLock { $0 })
        process.simulateExit()
        await task.value
        #expect(finished.withLock { $0 })
    }

    @Test func setsCodexHomeOnlyWhenGiven() async throws {
        let mainProcess = ScriptedProcess()
        let (mainClient, mainSpawner) = try await connect(mainProcess, codexHome: nil)
        await mainClient.close()
        let mainCommand = try #require(mainSpawner.commands.first)
        #expect(mainCommand.environment["CODEX_HOME"] == nil)
        #expect(mainCommand.environment == Self.environment)

        let home = URL(filePath: "/fake/support/codex-homes/abc")
        let extraProcess = ScriptedProcess()
        let (extraClient, extraSpawner) = try await connect(extraProcess, codexHome: home)
        await extraClient.close()
        let extraCommand = try #require(extraSpawner.commands.first)
        #expect(extraCommand.environment["CODEX_HOME"] == home.path(percentEncoded: false))
        #expect(extraCommand.environment["PATH"] == "/fake/bin")
    }

    @Test func ignoresNotificationsWhileWaiting() async throws {
        let process = ScriptedProcess { method, id in
            [
                #"{"jsonrpc":"2.0","method":"account/rateLimits/updated","params":{"rateLimits":{}}}"#,
                ScriptedProcess.result(id: id, Self.accountJSON),
            ]
        }
        let (client, _) = try await connect(process)
        let read: CodexAccountRead = try await client.call("account/read", params: EmptyParams())
        await client.close()
        #expect(read.account?.email == "main@example.com")
    }

    @Test func rpcErrorSurfaces() async throws {
        let process = ScriptedProcess { _, id in
            [#"{"jsonrpc":"2.0","id":\#(id),"error":{"code":-32601,"message":"nope"}}"#]
        }
        let (client, _) = try await connect(process)
        await #expect(throws: WaxwaneError.rpc(code: -32601, message: "nope")) {
            let _: CodexAccountRead = try await client.call("account/read", params: EmptyParams())
        }
        await client.close()
    }

    /// A timed-out call fails alone: other calls keep waiting, and the caller's `close()` stops the child.
    @Test func timeoutFailsOnlyTheTimedOutCall() async throws {
        let process = ScriptedProcess()
        // The later call starts two seconds after the slow one, two seconds before the slow one times
        // out, so it is still waiting, with two seconds left, when it does.
        let (client, _) = try await connect(process, timeout: .seconds(4))
        let slow = Task {
            let _: CodexAccountRead = try await client.call("slow/read", params: EmptyParams())
        }
        try await Task.sleep(for: .seconds(2))
        let later = Task {
            let read: CodexAccountRead = try await client.call("account/read", params: EmptyParams())
            return read
        }
        await #expect(throws: WaxwaneError.timeout) { try await slow.value }
        #expect(!process.terminated)

        let laterID = try #require(process.writtenMessages.last?["id"] as? Int)
        process.emit(ScriptedProcess.result(id: laterID, Self.accountJSON))
        #expect(try await later.value.account?.email == "main@example.com")
        await client.close()
        #expect(process.terminated)
    }

    @Test func handshakeTimeoutTerminates() async throws {
        let process = ScriptedProcess(answersInitialize: false)
        await #expect(throws: WaxwaneError.timeout) {
            _ = try await connect(process, timeout: .milliseconds(200))
        }
        #expect(process.terminated)
    }

    @Test func handshakeErrorTerminates() async throws {
        let process = ScriptedProcess(answersInitialize: false) { _, id in
            [#"{"jsonrpc":"2.0","id":\#(id),"error":{"code":-32600,"message":"bad init"}}"#]
        }
        await #expect(throws: WaxwaneError.rpc(code: -32600, message: "bad init")) {
            _ = try await connect(process)
        }
        #expect(process.terminated)
    }

    @Test func exitWhilePendingFailsCall() async throws {
        let process = ScriptedProcess()
        let (client, _) = try await connect(process)
        let call = Task {
            let _: CodexAccountRead = try await client.call("account/read", params: EmptyParams())
        }
        // Let the request go out before the peer exits.
        try await Task.sleep(for: .milliseconds(50))
        process.simulateExit()
        await #expect(throws: WaxwaneError.rpc(code: -1, message: "codex app-server exited")) {
            try await call.value
        }
        await client.close()
    }

    @Test func callAfterExitFailsImmediately() async throws {
        let process = ScriptedProcess()
        let (client, _) = try await connect(process)
        process.simulateExit()
        // The client terminates the child once it sees the end of its output.
        try #require(await waitUntil { process.terminated })
        let written = process.writtenLines.count

        let start = ContinuousClock.now
        await #expect(throws: WaxwaneError.rpc(code: -1, message: "codex app-server exited")) {
            let _: CodexAccountRead = try await client.call("account/read", params: EmptyParams())
        }
        #expect(ContinuousClock.now - start < .seconds(1))
        #expect(process.writtenLines.count == written)
    }

    /// A failed write is reported as a `WaxwaneError`, and the connection is shut down.
    @Test func writeFailureShutsDown() async throws {
        let process = ScriptedProcess()
        let (client, _) = try await connect(process)
        process.failWrites(with: NSError(domain: NSPOSIXErrorDomain, code: Int(EPIPE)))

        await #expect(throws: WaxwaneError.self) {
            let _: CodexAccountRead = try await client.call("account/read", params: EmptyParams())
        }
        #expect(process.terminated)
        await #expect(throws: WaxwaneError.self) {
            let _: CodexAccountRead = try await client.call("account/read", params: EmptyParams())
        }
        await client.close()
    }

    @Test func handshakeWriteFailureIsAWaxwaneError() async throws {
        let process = ScriptedProcess()
        process.failWrites(with: NSError(domain: NSPOSIXErrorDomain, code: Int(EPIPE)))
        await #expect(throws: WaxwaneError.self) { _ = try await connect(process) }
        #expect(process.terminated)
    }

    @Test func decodingErrorKeepsItsDetail() async throws {
        let process = ScriptedProcess { _, id in [ScriptedProcess.result(id: id, #"{"account":{"email":5}}"#)] }
        let (client, _) = try await connect(process)
        let error = await #expect(throws: WaxwaneError.self) {
            let _: CodexAccountRead = try await client.call("account/read", params: EmptyParams())
        }
        await client.close()
        guard case .decoding(let detail)? = error else {
            Issue.record("Expected a decoding error, got \(String(describing: error))")
            return
        }
        #expect(detail.hasPrefix("codex account/read: "))
        #expect(detail.contains("email"))
    }

    /// An error the server can't tie to a request carries `"id": null`; it fails the calls waiting.
    @Test func errorWithNullIDFailsPendingCalls() async throws {
        let process = ScriptedProcess { _, _ in
            [#"{"jsonrpc":"2.0","id":null,"error":{"code":-32700,"message":"Parse error"}}"#]
        }
        let (client, _) = try await connect(process, timeout: .seconds(2))
        await #expect(throws: WaxwaneError.rpc(code: -32700, message: "Parse error")) {
            let _: CodexAccountRead = try await client.call("account/read", params: EmptyParams())
        }
        await client.close()
    }

    /// Cancelling the task making a call fails that call at once; the connection stays usable.
    @Test func cancellingACallFailsIt() async throws {
        let process = ScriptedProcess { method, id in
            method == "account/read" ? [ScriptedProcess.result(id: id, Self.accountJSON)] : []
        }
        let (client, _) = try await connect(process)
        let written = process.writtenLines.count
        let call = Task {
            let _: CodexAccountRead = try await client.call("slow/read", params: EmptyParams())
        }
        try #require(await waitUntil { process.writtenLines.count > written })

        let start = ContinuousClock.now
        call.cancel()
        await #expect(throws: CancellationError.self) { try await call.value }
        #expect(ContinuousClock.now - start < .seconds(1))

        let read: CodexAccountRead = try await client.call("account/read", params: EmptyParams())
        #expect(read.account?.email == "main@example.com")
        await client.close()
    }

    @Test func callInACancelledTaskFailsWithoutWaiting() async throws {
        let process = ScriptedProcess()
        let (client, _) = try await connect(process)
        let call = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            let _: CodexAccountRead = try await client.call("slow/read", params: EmptyParams())
        }
        await #expect(throws: CancellationError.self) { try await call.value }
        await client.close()
    }

    /// A finished call's timer is cancelled, so nothing holds the client until the timeout would have passed.
    @Test func successfulCallCancelsItsTimer() async throws {
        let process = ScriptedProcess { _, id in [ScriptedProcess.result(id: id, Self.accountJSON)] }
        var client: CodexAppServerClient? = try await connect(process, timeout: .seconds(60)).0
        let _: CodexAccountRead = try #require(try await client?.call("account/read", params: EmptyParams()))
        await client?.close()
        weak let released = client
        client = nil

        let deadline = ContinuousClock.now + .seconds(2)
        while released != nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        #expect(released == nil)
    }

    @Test func closeTerminates() async throws {
        let process = ScriptedProcess()
        let (client, _) = try await connect(process)
        #expect(!process.terminated)
        await client.close()
        #expect(process.terminated)
    }

    @Test func requestIDsIncrease() async throws {
        let process = ScriptedProcess { _, id in [ScriptedProcess.result(id: id, Self.accountJSON)] }
        let (client, _) = try await connect(process)
        let _: CodexAccountRead = try await client.call("account/read", params: EmptyParams())
        let _: CodexAccountRead = try await client.call("account/read", params: EmptyParams())
        await client.close()
        let ids = process.writtenMessages.compactMap { $0["id"] as? Int }
        #expect(ids == [1, 2, 3])
    }

    @Test func sendsRateLimitsParams() async throws {
        let process = ScriptedProcess { _, id in [ScriptedProcess.result(id: id, Self.rateLimitsJSON)] }
        let (client, _) = try await connect(process)
        let _: CodexRateLimitsRead = try await client.call(
            "account/rateLimits/read", params: CodexRateLimitsParams(excludeResetCreditDetails: true))
        await client.close()
        let request = try #require(process.writtenMessages.last)
        #expect(request["method"] as? String == "account/rateLimits/read")
        let params = request["params"] as? [String: Any]
        #expect(params?["excludeResetCreditDetails"] as? Bool == true)
    }

    @Test func decodesRateLimits() throws {
        let read = try JSONDecoder().decode(CodexRateLimitsRead.self, from: Data(Self.rateLimitsJSON.utf8))
        #expect(read.rateLimits.primary?.usedPercent == 2)
        #expect(read.rateLimits.primary?.windowDurationMins == 300)
        #expect(read.rateLimits.primary?.resetsAt == 1796508050)
        #expect(read.rateLimits.secondary?.usedPercent == 3)
        #expect(read.rateLimits.secondary?.windowDurationMins == 10080)
        #expect(read.rateLimits.planType == "plus")
        let credits = try #require(read.rateLimitResetCredits)
        #expect(credits.availableCount == 1)
        let credit = try #require(credits.credits?.first)
        #expect(credit.id == "c1")
        #expect(credit.title == "Rate limit reset")
        #expect(credit.expiresAt == 1797000000)
    }

    @Test func decodesSignedOutAccount() throws {
        let read = try JSONDecoder().decode(CodexAccountRead.self, from: Data(#"{"account":null}"#.utf8))
        #expect(read.account == nil)
    }
}
