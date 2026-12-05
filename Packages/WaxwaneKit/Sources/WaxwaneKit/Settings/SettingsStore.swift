import Foundation

public actor SettingsStore {
    private let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func load() -> WaxwaneSettings {
        AtomicJSONFile.read(WaxwaneSettings.self, from: url) ?? WaxwaneSettings()
    }

    public func save(_ settings: WaxwaneSettings) throws {
        try AtomicJSONFile.write(settings, to: url)
    }
}
