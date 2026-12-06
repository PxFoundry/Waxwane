import Foundation
import Testing
@testable import WaxwaneKit

@Suite struct SettingsTests {
    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("waxwane-settings-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func defaultsMatchSpec() {
        let s = WaxwaneSettings()
        #expect(s.menuBarMode == .activeClaude)
        #expect(s.menuBarNumbers == .both)
        #expect(s.displayMode == .used)
        #expect(s.refreshInterval == .sixty)
        #expect(s.autoSwitchEnabled == false)
        #expect(s.notificationsEnabled == true)
        #expect(s.startAtLogin == true)
        #expect(s.executableOverrides.isEmpty)
        #expect(s.lastUpdateCheck == nil)
        #expect(s.latestClaudeSwapVersion == nil)
        #expect(s.legacyHandoverDismissed == false)
        #expect(s.hasCompletedFirstLaunch == false)
    }

    @Test func decodesPartialFile() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("settings.json")
        try Data(#"{"displayMode":"remaining"}"#.utf8).write(to: url)
        let loaded = await SettingsStore(url: url).load()
        var expected = WaxwaneSettings()
        expected.displayMode = .remaining
        #expect(loaded == expected)
    }

    @Test func corruptFileYieldsDefaults() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("settings.json")
        try Data("not json {".utf8).write(to: url)
        #expect(await SettingsStore(url: url).load() == WaxwaneSettings())
        let missing = dir.appendingPathComponent("nope.json")
        #expect(await SettingsStore(url: missing).load() == WaxwaneSettings())
    }

    /// One bad value costs only that setting, not every setting in the file.
    @Test func invalidValueFallsBackForThatKeyOnly() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("settings.json")
        let json = #"""
            {"displayMode":"remaining","menuBarMode":"sideways","refreshInterval":45,"autoSwitchEnabled":"yes",
             "startAtLogin":false,"executableOverrides":{"cswap":7},"lastUpdateCheck":"soon",
             "latestClaudeSwapVersion":"1.3.0","hasCompletedFirstLaunch":true}
            """#
        try Data(json.utf8).write(to: url)
        let loaded = await SettingsStore(url: url).load()
        var expected = WaxwaneSettings()
        expected.displayMode = .remaining
        expected.startAtLogin = false
        expected.latestClaudeSwapVersion = "1.3.0"
        expected.hasCompletedFirstLaunch = true
        #expect(loaded == expected)
    }

    /// Writes a temp file named as `AtomicJSONFile.write` names them, last modified `age` seconds ago.
    private func tempFile(for name: String, in dir: URL, age: TimeInterval) throws -> URL {
        let file = dir.appendingPathComponent(".\(name).\(UUID().uuidString).tmp")
        try Data("{".utf8).write(to: file)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: file.path)
        return file
    }

    /// A temp file left by a save that crashed before replacing the settings is removed on load once
    /// it's old enough. A recent one may be another Waxwane's save in progress, as when a debug build and
    /// an installed one share the directory, so it stays. Other files are left alone.
    @Test func loadRemovesOnlyOldTempFilesLeftByAnInterruptedSave() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("settings.json")
        let store = SettingsStore(url: url)
        try await store.save(WaxwaneSettings(displayMode: .remaining))
        _ = try tempFile(for: "settings.json", in: dir, age: 60)
        let inProgress = try tempFile(for: "settings.json", in: dir, age: 1)
        let unrelated = [".snapshot.json.\(UUID().uuidString).tmp", "settings.json.tmp", "notes.txt"]
            .map { dir.appendingPathComponent($0) }
        for file in unrelated { try Data().write(to: file) }

        #expect(await store.load().displayMode == .remaining)
        let names = Set(try FileManager.default.contentsOfDirectory(atPath: dir.path))
        #expect(names == Set(["settings.json", inProgress.lastPathComponent] + unrelated.map(\.lastPathComponent)))
    }

    /// The snapshot cache follows the same rule.
    @Test func snapshotCacheLoadRemovesOnlyOldTempFiles() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = SnapshotCache(url: dir.appendingPathComponent("snapshot.json"))
        await cache.save(Snapshot(accounts: [], takenAt: Date(timeIntervalSince1970: 100)))
        _ = try tempFile(for: "snapshot.json", in: dir, age: 60)
        let inProgress = try tempFile(for: "snapshot.json", in: dir, age: 1)

        #expect(await cache.load() != nil)
        let names = Set(try FileManager.default.contentsOfDirectory(atPath: dir.path))
        #expect(names == ["snapshot.json", inProgress.lastPathComponent])
    }

    /// A write that fails part-way leaves the previous file in place and no temp file behind. The
    /// failure is injected, so the test holds even when run as root.
    @Test func failedWriteKeepsPreviousFileAndRemovesTheTempFile() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("snapshot.json")
        let first = Snapshot(accounts: [], takenAt: Date(timeIntervalSince1970: 100))
        try AtomicJSONFile.write(first, to: url)
        struct DiskFull: Error {}
        #expect(throws: DiskFull.self) {
            try AtomicJSONFile.write(Snapshot(accounts: [], takenAt: Date(timeIntervalSince1970: 200)), to: url) { data, temp in
                try data.prefix(3).write(to: temp)
                throw DiskFull()
            }
        }
        #expect(AtomicJSONFile.read(Snapshot.self, from: url) == first)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["snapshot.json"])
    }

    @Test func settingsRoundTripCreatingParentDirectory() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("sub/settings.json")
        let store = SettingsStore(url: url)
        var s = WaxwaneSettings()
        s.menuBarMode = .perAgent
        s.refreshInterval = .fiveMinutes
        s.executableOverrides = ["cswap": "/opt/cswap"]
        s.lastUpdateCheck = Date(timeIntervalSince1970: 1_700_000_000.25)
        try await store.save(s)
        #expect(await store.load() == s)
    }

    @Test func carryOverMapsValues() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("menubar_settings.json")
        try Data(#"{"show_account_name":true,"title_pct":"7d","title_scoped":false,"refresh_interval":30,"auto_switch_enabled":true}"#.utf8).write(to: url)
        var s = WaxwaneSettings()
        LegacyCarryOver.apply(fileAt: url, to: &s)
        #expect(s.menuBarNumbers == .weekly)
        #expect(s.refreshInterval == .thirty)
        #expect(s.autoSwitchEnabled == true)
    }

    @Test func carryOverMapsTitlePctVariants() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("m.json")
        for (raw, expected) in [("5h", MenuBarNumbers.fiveHour), ("both", .both), ("off", .both)] {
            try Data(#"{"title_pct":"\#(raw)"}"#.utf8).write(to: url)
            var s = WaxwaneSettings()
            s.menuBarNumbers = .weekly
            LegacyCarryOver.apply(fileAt: url, to: &s)
            #expect(s.menuBarNumbers == expected)
        }
    }

    /// A value of the wrong type costs only that preference.
    @Test func carryOverAppliesEachValidKeyOnItsOwn() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("m.json")
        try Data(#"{"refresh_interval":"30","title_pct":"7d","auto_switch_enabled":true}"#.utf8).write(to: url)
        var s = WaxwaneSettings()
        LegacyCarryOver.apply(fileAt: url, to: &s)
        #expect(s.menuBarNumbers == .weekly)
        #expect(s.autoSwitchEnabled == true)
        #expect(s.refreshInterval == .sixty)

        try Data(#"{"refresh_interval":30,"title_pct":5,"auto_switch_enabled":"on"}"#.utf8).write(to: url)
        var t = WaxwaneSettings()
        LegacyCarryOver.apply(fileAt: url, to: &t)
        #expect(t == WaxwaneSettings(refreshInterval: .thirty))
    }

    @Test func carryOverIgnoresOddInterval() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("m.json")
        try Data(#"{"refresh_interval":45}"#.utf8).write(to: url)
        var s = WaxwaneSettings()
        LegacyCarryOver.apply(fileAt: url, to: &s)
        #expect(s.refreshInterval == .sixty)
    }

    @Test func carryOverMissingOrCorruptFileIsNoOp() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        var s = WaxwaneSettings()
        LegacyCarryOver.apply(fileAt: dir.appendingPathComponent("missing.json"), to: &s)
        #expect(s == WaxwaneSettings())
        let bad = dir.appendingPathComponent("bad.json")
        try Data("garbage".utf8).write(to: bad)
        LegacyCarryOver.apply(fileAt: bad, to: &s)
        #expect(s == WaxwaneSettings())
    }

    @Test func snapshotCacheRoundTrips() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("cache/snapshot.json")
        let cache = SnapshotCache(url: url)
        #expect(await cache.load() == nil)
        let account = Account(
            id: .codexMain, agent: .codex, displayName: "Main",
            windows: [UsageWindow(kind: .fiveHour, usedPercent: 12.5,
                                  resetsAt: Date(timeIntervalSince1970: 1_700_000_123.456))],
            fetchedAt: Date(timeIntervalSince1970: 1_700_000_001.789))
        let snap = Snapshot(accounts: [account], takenAt: Date(timeIntervalSince1970: 1_700_000_000.123456))
        await cache.save(snap)
        #expect(await cache.load() == snap)
    }

    @Test func snapshotCacheCorruptFileYieldsNil() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("snapshot.json")
        try Data("{oops".utf8).write(to: url)
        #expect(await SnapshotCache(url: url).load() == nil)
    }
}
