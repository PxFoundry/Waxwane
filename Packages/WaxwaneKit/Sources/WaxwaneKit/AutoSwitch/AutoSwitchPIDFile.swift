import Foundation

/// Records the pid of the running `cswap auto` child, so a launch after Waxwane was killed or crashed
/// can stop the orphan before starting its own (spec §4: never two auto-switch engines).
public struct AutoSwitchPIDFile: Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    /// The recorded pid, or nil if there is none or the file can't be read as one.
    public func read() -> Int32? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        guard let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 1 else { return nil }
        return pid
    }

    func record(_ pid: Int32) {
        try? Data("\(pid)\n".utf8).write(to: url, options: .atomic)
    }

    /// Removes the record if it still names `pid`.
    func clear(_ pid: Int32) {
        guard read() == pid else { return }
        remove()
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}
