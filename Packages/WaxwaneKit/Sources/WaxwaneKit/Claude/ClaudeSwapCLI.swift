import Foundation

/// Reads Claude Code accounts and usage from `cswap list --json` (spec §7.2).
public struct ClaudeSwapCLI: UsageProvider {
    public var agent: Agent { .claudeCode }

    private let runner: any ProcessRunning
    private let locator: any ExecutableLocating

    public init(runner: any ProcessRunning, locator: any ExecutableLocating) {
        self.runner = runner
        self.locator = locator
    }

    public func accounts(detail: FetchDetail) async throws -> [Account] {
        let result = try await runCswap(["list", "--json"])
        // An error envelope can arrive with exit code 0; it has no accounts, so don't read it as an empty list.
        if let envelope = (try? JSONDecoder().decode(CswapErrorDTO.self, from: result.stdout))?.error {
            throw WaxwaneError.commandFailed(
                command: "cswap list --json", message: envelope.message ?? "claude-swap reported an error")
        }
        let list: CswapListDTO
        do {
            list = try JSONDecoder().decode(CswapListDTO.self, from: result.stdout)
        } catch {
            throw WaxwaneError.decoding("cswap list --json: \(error.localizedDescription)")
        }
        guard list.schemaVersion == 1 else { throw WaxwaneError.unsupportedSchema(list.schemaVersion) }
        return (list.accounts ?? []).map(Self.map)
    }

    func runCswap(_ args: [String], stdin: Data? = nil) async throws -> ProcessResult {
        guard let executable = await locator.locate(.cswap) else {
            throw WaxwaneError.executableNotFound("cswap")
        }
        let result = try await runner.run(
            Command(executable: executable, arguments: args, environment: locator.childEnvironment, stdin: stdin))
        guard result.exitCode == 0 else {
            let envelope = try? JSONDecoder().decode(CswapErrorDTO.self, from: result.stdout)
            let stderr = String(decoding: result.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let message = envelope?.error?.message ?? (stderr.isEmpty ? "exit code \(result.exitCode)" : stderr)
            throw WaxwaneError.commandFailed(command: (["cswap"] + args).joined(separator: " "), message: message)
        }
        return result
    }

    // MARK: Mapping

    static func map(_ dto: CswapAccountDTO) -> Account {
        let usage = dto.usage ?? dto.lastGoodUsage
        let fetched = dto.usageFetchedAt ?? dto.lastGoodFetchedAt

        var windows: [UsageWindow] = []
        if let w = usage?.fiveHour {
            windows.append(UsageWindow(kind: .fiveHour, usedPercent: w.pct, resetsAt: parseDate(w.resetsAt)))
        }
        if let w = usage?.sevenDay {
            windows.append(UsageWindow(kind: .weekly, usedPercent: w.pct, resetsAt: parseDate(w.resetsAt)))
        }
        for w in usage?.scoped ?? [] {
            windows.append(UsageWindow(kind: .scoped(name: w.name), usedPercent: w.pct, resetsAt: parseDate(w.resetsAt)))
        }

        var extra: ExtraUsage?
        if let spend = usage?.spend, spend.used != nil || spend.pct != nil {
            // A limit alone says nothing about usage. Fill whichever of the amount and the percentage is
            // missing from the other and the limit.
            let limit = spend.limit.flatMap { $0 > 0 ? $0 : nil }
            let used = spend.used ?? spend.pct.flatMap { pct in limit.map { $0 * pct / 100 } } ?? 0
            let pct = spend.pct ?? limit.map { used / $0 * 100 } ?? 0
            extra = ExtraUsage(
                usedPercent: pct, used: used, limit: spend.limit,
                currency: spend.currency ?? "USD", resetsAt: parseDate(spend.resetsAt))
        }

        let name = dto.alias ?? String(dto.email.split(separator: "@", omittingEmptySubsequences: false).first ?? "")
        return Account(
            id: .claude(number: dto.number, email: dto.email),
            agent: .claudeCode,
            displayName: name,
            alias: dto.alias,
            email: dto.email,
            claudeNumber: dto.number,
            isActive: dto.active,
            isDisabled: dto.disabled ?? false,
            canSwitch: true,
            status: status(dto.usageStatus, error: dto.usageError),
            windows: windows,
            resetCredits: nil,
            extraUsage: extra,
            planLabel: dto.plan?.label,
            fetchedAt: parseDate(fetched))
    }

    static func status(_ raw: String, error: String?) -> AccountStatus {
        switch raw {
        case "ok": .ok
        case "token_expired": .tokenExpired
        case "api_key": .apiKey
        case "keychain_unavailable": .keychainUnavailable
        case "relogin_required": .reloginRequired
        case "foreign_credential": .foreignCredential
        case "no_credentials": .noCredentials
        default: .unavailable(message: raw == "unavailable" ? error : nil)
        }
    }

    /// Accepts ISO-8601 with or without fractional seconds, with `Z` or a numeric offset.
    static func parseDate(_ string: String?) -> Date? {
        guard let string else { return nil }
        if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(string) { return date }
        return try? Date.ISO8601FormatStyle().parse(string)
    }
}
