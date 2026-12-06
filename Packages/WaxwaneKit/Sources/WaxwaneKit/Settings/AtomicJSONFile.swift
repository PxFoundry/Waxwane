import Foundation

/// Atomic JSON persistence shared by the settings store and snapshot cache.
enum AtomicJSONFile {
    static func read<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    /// Writes to a temp file in the same directory, then replaces the target.
    /// The previous file stays intact if any step fails.
    ///
    /// - Parameter writeData: Writes the encoded data to the temp file; tests inject failures here.
    static func write<T: Encodable>(
        _ value: T, to url: URL,
        writeData: (Data, URL) throws -> Void = { try $0.write(to: $1) }
    ) throws {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(value)
        let temp = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)\(tempSuffix)")
        do {
            try writeData(data, temp)
            _ = try fm.replaceItemAt(url, withItemAt: temp)
        } catch {
            try? fm.removeItem(at: temp)
            throw error
        }
    }

    private static let tempSuffix = ".tmp"

    /// How long a temp file goes unmodified before it counts as left behind. A write takes far less, so
    /// a younger one may be another process's write in progress, such as a second Waxwane's.
    static let leftoverAge: TimeInterval = 30

    /// Removes the temp files `write` leaves behind when it's interrupted before replacing `url`, as by
    /// a crash: those last modified at least `leftoverAge` ago. Only call it while this process isn't
    /// writing `url`.
    static func removeLeftoverTempFiles(for url: URL) {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        let prefix = ".\(url.lastPathComponent)."
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path(percentEncoded: false)) else { return }
        for name in names where name.hasPrefix(prefix) && name.hasSuffix(tempSuffix) {
            let id = name.dropFirst(prefix.count).dropLast(tempSuffix.count)
            guard UUID(uuidString: String(id)) != nil else { continue }
            let file = dir.appendingPathComponent(name)
            guard let modified = try? fm.attributesOfItem(atPath: file.path(percentEncoded: false))[.modificationDate]
                    as? Date,
                Date().timeIntervalSince(modified) >= leftoverAge
            else { continue }
            try? fm.removeItem(at: file)
        }
    }
}
