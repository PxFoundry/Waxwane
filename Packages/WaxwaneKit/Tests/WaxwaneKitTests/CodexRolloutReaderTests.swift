import Foundation
import Testing
@testable import WaxwaneKit

@Suite struct CodexRolloutReaderTests {
    private static let base = Date(timeIntervalSince1970: 1_796_000_000)

    private func makeSessions() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "waxwane-rollout-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private static func record(used: Double) -> String {
        #"{"type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":\#(used),"window_minutes":300,"resets_at":1796508050},"secondary":null}}}"#
    }

    private static let noLimits = #"{"type":"event_msg","payload":{"type":"agent_message","message":"hi"}}"#

    /// Writes a rollout file in a dated subdirectory with the given modification date.
    @discardableResult
    private func write(_ contents: Data, named name: String, in sessions: URL, modified: Date) throws -> URL {
        let directory = sessions.appending(path: "2026/12/05")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "rollout-\(name).jsonl")
        try contents.write(to: file)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path(percentEncoded: false))
        return file
    }

    @discardableResult
    private func write(lines: [String], named name: String, in sessions: URL, modified: Date) throws -> URL {
        try write(Data((lines.joined(separator: "\n") + "\n").utf8), named: name, in: sessions, modified: modified)
    }

    private func used(_ result: (CodexRateLimitsRead, Date)?) -> Int? {
        result?.0.rateLimits.primary?.usedPercent
    }

    /// The most recently modified file wins, whatever the names say.
    @Test func newestFileWins() throws {
        let sessions = try makeSessions()
        let newer = Self.base.addingTimeInterval(60)
        try write(lines: [Self.record(used: 7)], named: "a", in: sessions, modified: newer)
        try write(lines: [Self.record(used: 40)], named: "z", in: sessions, modified: Self.base)

        let result = try CodexRolloutReader(sessionsDirectory: sessions).latest()
        #expect(used(result) == 7)
        #expect(result?.1 == newer)
    }

    /// Within a file, the last record wins.
    @Test func lastRecordInAFileWins() throws {
        let sessions = try makeSessions()
        try write(
            lines: [Self.record(used: 1), Self.noLimits, Self.record(used: 2), Self.noLimits],
            named: "a", in: sessions, modified: Self.base)
        #expect(used(try CodexRolloutReader(sessionsDirectory: sessions).latest()) == 2)
    }

    /// Only the 20 newest files are read.
    @Test func readsAtMostTwentyFiles() throws {
        let sessions = try makeSessions()
        try write(lines: [Self.record(used: 9)], named: "oldest", in: sessions, modified: Self.base)
        for index in 1...19 {
            try write(
                lines: [Self.noLimits], named: "newer-\(index)", in: sessions,
                modified: Self.base.addingTimeInterval(TimeInterval(index)))
        }
        // Twenty files: the oldest is still read.
        #expect(used(try CodexRolloutReader(sessionsDirectory: sessions).latest()) == 9)

        try write(lines: [Self.noLimits], named: "newer-20", in: sessions, modified: Self.base.addingTimeInterval(20))
        // Twenty-one: it is past the cap.
        #expect(try CodexRolloutReader(sessionsDirectory: sessions).latest() == nil)
    }

    /// A line that mentions rate_limits but doesn't decode is skipped, not the end of the search.
    @Test func badRateLimitsLineIsSkipped() throws {
        let sessions = try makeSessions()
        try write(
            lines: [
                Self.record(used: 11),
                #"{"type":"event_msg","payload":{"rate_limits":{"primary":{"used_percent":"lots"}}}}"#,
                #"{"type":"event_msg","payload":{"rate_limits":null}}"#,
                #"{"rate_limits": truncated"#,
            ],
            named: "a", in: sessions, modified: Self.base)
        #expect(used(try CodexRolloutReader(sessionsDirectory: sessions).latest()) == 11)
    }

    /// A newer file that isn't valid UTF-8 doesn't stop the older files being read.
    @Test func undecodableFileIsSkipped() throws {
        let sessions = try makeSessions()
        try write(lines: [Self.record(used: 12)], named: "older", in: sessions, modified: Self.base)
        var garbage = Data(Self.noLimits.utf8)
        garbage.append(contentsOf: [0xFF, 0xFE, 0x0A])
        try write(garbage, named: "newer", in: sessions, modified: Self.base.addingTimeInterval(60))

        #expect(used(try CodexRolloutReader(sessionsDirectory: sessions).latest()) == 12)
    }

    /// A newer file that can't be opened doesn't stop the older files being read.
    @Test func unreadableFileIsSkipped() throws {
        let sessions = try makeSessions()
        try write(lines: [Self.record(used: 13)], named: "older", in: sessions, modified: Self.base)
        let locked = try write(
            lines: [Self.noLimits], named: "newer", in: sessions, modified: Self.base.addingTimeInterval(60))
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path(percentEncoded: false))
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600], ofItemAtPath: locked.path(percentEncoded: false))
        }
        // The precondition: the file really can't be read (it can be when run as root).
        try #require(!FileManager.default.isReadableFile(atPath: locked.path(percentEncoded: false)))

        #expect(used(try CodexRolloutReader(sessionsDirectory: sessions).latest()) == 13)
    }

    /// The file is read backwards in chunks; lines that span chunks, and a last line with no newline,
    /// are put back together.
    @Test(arguments: [1, 7, 64, 4096])
    func readsLinesAcrossChunks(chunkSize: Int) throws {
        let sessions = try makeSessions()
        let contents = [Self.record(used: 21), Self.noLimits, Self.record(used: 22), Self.noLimits]
            .joined(separator: "\n")
        try write(Data(contents.utf8), named: "a", in: sessions, modified: Self.base)

        let reader = CodexRolloutReader(sessionsDirectory: sessions, chunkSize: chunkSize)
        #expect(used(try reader.latest()) == 22)
    }

    /// A record on the first line, with no newline before it, is found.
    @Test(arguments: [1, 5, 4096])
    func readsTheFirstLine(chunkSize: Int) throws {
        let sessions = try makeSessions()
        try write(lines: [Self.record(used: 23), Self.noLimits], named: "a", in: sessions, modified: Self.base)
        let reader = CodexRolloutReader(sessionsDirectory: sessions, chunkSize: chunkSize)
        #expect(used(try reader.latest()) == 23)
    }

    /// A record with multi-byte UTF-8 characters is put back together byte by byte.
    @Test func multiByteRecordSplitAtEveryByte() throws {
        let sessions = try makeSessions()
        let record = #"{"type":"event_msg","payload":{"type":"token_count","note":"café ✓ 限度 🌖","rate_limits":{"limit_name":"Plüs ✓","primary":{"used_percent":31,"window_minutes":300,"resets_at":1796508050}}}}"#
        try write(lines: [Self.noLimits, record, Self.noLimits], named: "a", in: sessions, modified: Self.base)
        let reader = CodexRolloutReader(sessionsDirectory: sessions, chunkSize: 1)
        #expect(used(try reader.latest()) == 31)
    }

    /// An empty log has no record; an older log is read instead.
    @Test func emptyFileIsSkipped() throws {
        let sessions = try makeSessions()
        try write(Data(), named: "newer", in: sessions, modified: Self.base.addingTimeInterval(60))
        #expect(try CodexRolloutReader(sessionsDirectory: sessions).latest() == nil)

        try write(lines: [Self.record(used: 32)], named: "older", in: sessions, modified: Self.base)
        #expect(used(try CodexRolloutReader(sessionsDirectory: sessions).latest()) == 32)
    }

    /// The record itself can be the last line, with no newline after it.
    @Test(arguments: [1, 7, 4096])
    func recordAsUnterminatedLastLine(chunkSize: Int) throws {
        let sessions = try makeSessions()
        let contents = [Self.record(used: 33), Self.noLimits, Self.record(used: 34)].joined(separator: "\n")
        try write(Data(contents.utf8), named: "a", in: sessions, modified: Self.base)
        let reader = CodexRolloutReader(sessionsDirectory: sessions, chunkSize: chunkSize)
        #expect(used(try reader.latest()) == 34)
    }
}
