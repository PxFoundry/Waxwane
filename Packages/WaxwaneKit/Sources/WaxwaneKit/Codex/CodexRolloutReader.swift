import Foundation

/// Reads the newest rate-limit record Codex wrote into its session logs (`~/.codex/sessions`).
///
/// Used when `codex app-server` can't be reached. The record carries percentages and reset times only.
public struct CodexRolloutReader: Sendable {
    private static let maxFiles = 20

    private let sessionsDirectory: URL

    public init(sessionsDirectory: URL) {
        self.sessionsDirectory = sessionsDirectory
    }

    /// The most recent limits and the modification date of the file they came from, or nil if none are found.
    public func latest() throws -> (CodexRateLimitsRead, Date)? {
        for file in try recentRollouts() {
            let contents = try String(contentsOf: file.url, encoding: .utf8)
            for line in contents.split(separator: "\n").reversed() where line.contains("\"rate_limits\"") {
                if let limits = Self.decode(line) { return (limits, file.modified) }
            }
        }
        return nil
    }

    // MARK: Private

    private func recentRollouts() throws -> [(url: URL, modified: Date)] {
        guard
            let enumerator = FileManager.default.enumerator(
                at: sessionsDirectory, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey])
        else { return [] }
        var files: [(url: URL, modified: Date)] = []
        for case let url as URL in enumerator {
            guard url.lastPathComponent.hasPrefix("rollout-"), url.pathExtension == "jsonl" else { continue }
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            guard values?.isRegularFile == true else { continue }
            files.append((url, values?.contentModificationDate ?? .distantPast))
        }
        return Array(files.sorted { $0.modified > $1.modified }.prefix(Self.maxFiles))
    }

    private static func decode(_ line: Substring) -> CodexRateLimitsRead? {
        guard
            let record = try? JSONDecoder().decode(Record.self, from: Data(line.utf8)),
            let limits = record.payload?.rateLimits,
            limits.primary != nil || limits.secondary != nil
        else { return nil }
        return CodexRateLimitsRead(
            rateLimits: .init(primary: limits.primary?.window, secondary: limits.secondary?.window, planType: nil),
            rateLimitResetCredits: nil)
    }

    private struct Record: Decodable {
        var payload: Payload?
    }

    private struct Payload: Decodable {
        var rateLimits: Limits?

        enum CodingKeys: String, CodingKey { case rateLimits = "rate_limits" }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            rateLimits = try? container.decodeIfPresent(Limits.self, forKey: .rateLimits)
        }
    }

    private struct Limits: Decodable {
        var primary: Entry?
        var secondary: Entry?
    }

    private struct Entry: Decodable {
        var usedPercent: Double
        var windowMinutes: Int?
        var resetsAt: Int?

        enum CodingKeys: String, CodingKey {
            case usedPercent = "used_percent"
            case windowMinutes = "window_minutes"
            case resetsAt = "resets_at"
        }

        var window: CodexRateLimitsRead.Window {
            .init(usedPercent: Int(usedPercent.rounded()), windowDurationMins: windowMinutes, resetsAt: resetsAt)
        }
    }
}
