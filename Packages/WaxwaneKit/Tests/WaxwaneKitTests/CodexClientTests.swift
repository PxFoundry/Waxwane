import Foundation
import Testing
@testable import WaxwaneKit

@Suite struct CodexClientTests {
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

    @Test func callTimesOutAndTerminates() async throws {
        let process = ScriptedProcess()
        let (client, _) = try await connect(process, timeout: .milliseconds(200))
        await #expect(throws: WaxwaneError.timeout) {
            let _: CodexAccountRead = try await client.call("account/read", params: EmptyParams())
        }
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
        // Give the reader a moment to observe the end of output.
        try await Task.sleep(for: .milliseconds(50))
        await #expect(throws: WaxwaneError.rpc(code: -1, message: "codex app-server exited")) {
            let _: CodexAccountRead = try await client.call("account/read", params: EmptyParams())
        }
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
