import Foundation

/// Reads the newest rate-limit record Codex wrote into its session logs (`~/.codex/sessions`).
///
/// Used when `codex app-server` can't be reached. The record carries percentages and reset times only.
public struct CodexRolloutReader: Sendable {
    private static let maxFiles = 20

    private let sessionsDirectory: URL
    private let chunkSize: Int

    public init(sessionsDirectory: URL) {
        self.init(sessionsDirectory: sessionsDirectory, chunkSize: 64 * 1024)
    }

    init(sessionsDirectory: URL, chunkSize: Int) {
        self.sessionsDirectory = sessionsDirectory
        self.chunkSize = chunkSize
    }

    /// The most recent limits and the modification date of the file they came from, or nil if none are found.
    ///
    /// A file that can't be read is skipped, as is a line that doesn't decode; older ones are tried next.
    public func latest() throws -> (CodexRateLimitsRead, Date)? {
        for file in try recentRollouts() {
            if let limits = try? lastLimits(in: file.url) { return (limits, file.modified) }
        }
        return nil
    }

    // MARK: Private

    private static let newline = UInt8(ascii: "\n")
    private static let marker = Data(#""rate_limits""#.utf8)

    /// The last limits record in the file. The file is read backwards in chunks, so a long log isn't
    /// read whole when its newest record is near the end, which is where Codex appends them.
    private func lastLimits(in url: URL) throws -> CodexRateLimitsRead? {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var offset = try handle.seekToEnd()
        // The end of a line whose start hasn't been read yet, as pieces in reverse file order.
        var tail: [Data] = []
        while offset > 0 {
            let size = min(UInt64(chunkSize), offset)
            offset -= size
            try handle.seek(toOffset: offset)
            let chunk = try handle.read(upToCount: Int(size)) ?? Data()
            var pieces = chunk.split(separator: Self.newline, omittingEmptySubsequences: false)
            guard pieces.count > 1 else {
                tail.append(chunk)
                continue
            }
            // The last piece starts after a newline, so with the tail it is a whole line.
            tail.append(pieces.removeLast())
            if let limits = Self.limits(inLine: tail.reversed()) { return limits }
            // The first piece's line may start in an earlier chunk.
            tail = [pieces.removeFirst()]
            for line in pieces.reversed() {
                if let limits = Self.limits(inLine: [line]) { return limits }
            }
        }
        // The file's first line.
        return Self.limits(inLine: tail.reversed())
    }

    /// The limits in a line given as pieces in file order, or nil if it has none that decode.
    private static func limits(inLine pieces: [Data]) -> CodexRateLimitsRead? {
        let line = pieces.count == 1 ? pieces[0] : pieces.reduce(into: Data()) { $0.append($1) }
        guard line.range(of: marker) != nil else { return nil }
        return decode(line)
    }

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

    private static func decode(_ line: Data) -> CodexRateLimitsRead? {
        guard
            let record = try? JSONDecoder().decode(Record.self, from: line),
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
