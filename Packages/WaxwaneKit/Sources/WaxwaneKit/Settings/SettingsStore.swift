import Foundation

public actor SettingsStore {
    private let url: URL
    private let writeData: @Sendable (Data, URL) throws -> Void

    public init(url: URL) {
        self.init(url: url, writeData: { try $0.write(to: $1) })
    }

    /// - Parameter writeData: Writes each save's data to its temp file; tests inject failures here.
    init(url: URL, writeData: @escaping @Sendable (Data, URL) throws -> Void) {
        self.url = url
        self.writeData = writeData
    }

    /// Also removes temp files an interrupted save left behind (see
    /// `AtomicJSONFile.removeLeftoverTempFiles`); on the actor, none of this store's saves is in progress.
    public func load() -> WaxwaneSettings {
        AtomicJSONFile.removeLeftoverTempFiles(for: url)
        return AtomicJSONFile.read(WaxwaneSettings.self, from: url) ?? WaxwaneSettings()
    }

    /// The same as `load()`, for callers that can't wait, such as the app building its object graph at
    /// launch. Safe outside the actor because saves replace the file atomically. It leaves temp files
    /// alone, since a save may be in progress; the next `load()` removes leftovers.
    public nonisolated func loadSynchronously() -> WaxwaneSettings {
        AtomicJSONFile.read(WaxwaneSettings.self, from: url) ?? WaxwaneSettings()
    }

    public func save(_ settings: WaxwaneSettings) throws {
        try AtomicJSONFile.write(settings, to: url, writeData: writeData)
    }

    /// Loads, changes and saves the settings within one actor call, so it can't interleave with another
    /// writer. Returns the saved value.
    @discardableResult
    public func update(_ mutate: @Sendable (inout WaxwaneSettings) -> Void) throws -> WaxwaneSettings {
        var settings = load()
        mutate(&settings)
        try save(settings)
        return settings
    }
}
