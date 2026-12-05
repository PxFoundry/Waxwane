import Foundation
import Testing
@testable import WaxwaneKit

@Suite struct ClaudeSwapActionTests {
    private static let token = "sk-ant-oat01-secret"

    /// One row of the argument-vector contract.
    struct Case: Sendable, CustomTestStringConvertible {
        var name: String
        var arguments: [String]
        var stdin: String?
        var perform: @Sendable (ClaudeSwapCLI) async throws -> Void
        var testDescription: String { name }
    }

    static let cases: [Case] = [
        Case(name: "switchTo", arguments: ["switch", "3", "--json"], stdin: nil) { try await $0.switchTo(number: 3) },
        Case(name: "rotate next", arguments: ["switch", "--json"], stdin: nil) { try await $0.rotate(.next) },
        Case(name: "rotate best", arguments: ["switch", "--strategy", "best", "--json"], stdin: nil) {
            try await $0.rotate(.best)
        },
        Case(name: "rotate nextAvailable", arguments: ["switch", "--strategy", "next-available", "--json"], stdin: nil) {
            try await $0.rotate(.nextAvailable)
        },
        Case(name: "addCurrentLogin", arguments: ["add"], stdin: nil) { try await $0.addCurrentLogin() },
        Case(
            name: "addSetupToken with email", arguments: ["add-token", "-", "--email", "x@y.z"],
            stdin: token + "\n"
        ) { try await $0.addSetupToken(token, email: "x@y.z") },
        Case(name: "addSetupToken without email", arguments: ["add-token", "-"], stdin: token + "\n") {
            try await $0.addSetupToken(token, email: nil)
        },
        Case(name: "remove", arguments: ["remove", "2"], stdin: "y\n") { try await $0.remove(number: 2) },
        Case(name: "setAlias", arguments: ["alias", "2", "Work"], stdin: nil) {
            try await $0.setAlias(number: 2, alias: "Work")
        },
        Case(name: "unset alias", arguments: ["alias", "2", "--unset"], stdin: nil) {
            try await $0.setAlias(number: 2, alias: nil)
        },
        Case(name: "disable", arguments: ["disable", "2"], stdin: nil) { try await $0.setDisabled(number: 2, true) },
        Case(name: "enable", arguments: ["enable", "2"], stdin: nil) { try await $0.setDisabled(number: 2, false) },
        Case(
            name: "get threshold", arguments: ["config", "get", "autoswitch.threshold", "--json"], stdin: nil
        ) { _ = try await $0.autoSwitchThreshold() },
        Case(name: "set threshold", arguments: ["config", "set", "autoswitch.threshold", "95"], stdin: nil) {
            try await $0.setAutoSwitchThreshold(95)
        },
    ]

    private func cli(exitCode: Int32 = 0, stdout: String = "{\"value\":90.0}", stderr: String = "")
        -> (ClaudeSwapCLI, FakeRunner)
    {
        let runner = FakeRunner { _ in
            ProcessResult(exitCode: exitCode, stdout: Data(stdout.utf8), stderr: Data(stderr.utf8))
        }
        return (ClaudeSwapCLI(runner: runner, locator: FakeLocator()), runner)
    }

    @Test(arguments: cases) func argumentVectors(_ c: Case) async throws {
        let (cli, runner) = cli()
        try await c.perform(cli)
        let command = try #require(runner.commands.first)
        #expect(runner.commands.count == 1)
        #expect(command.arguments == c.arguments)
        #expect(command.stdin == c.stdin.map { Data($0.utf8) })
        #expect(command.executable == URL(filePath: "/fake/cswap"))
    }

    @Test func tokenNeverInArguments() async throws {
        let (cli, runner) = cli()
        try await cli.addSetupToken(Self.token, email: "x@y.z")
        let command = try #require(runner.commands.first)
        #expect(!command.arguments.contains { $0.hasPrefix("sk-ant-") })
        #expect(command.stdin == Data((Self.token + "\n").utf8))
    }

    @Test func readsThreshold() async throws {
        let (cli, _) = cli(
            stdout: #"{"schemaVersion":1,"key":"autoswitch.threshold","value":90.0,"isSet":true}"#)
        #expect(try await cli.autoSwitchThreshold() == 90)
    }

    @Test func actionErrorSurfaces() async throws {
        let (cli, _) = cli(
            exitCode: 1, stdout: #"{"error":{"type":"not_found","message":"No account 9"}}"#)
        await #expect(throws: WaxwaneError.commandFailed(command: "cswap switch 9 --json", message: "No account 9")) {
            try await cli.switchTo(number: 9)
        }
    }
}
